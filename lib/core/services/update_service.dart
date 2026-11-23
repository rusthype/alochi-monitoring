// lib/core/services/update_service.dart
// Checks a static release-asset manifest (latest-windows.json /
// latest-macos.json) for a newer app version at startup and exposes it as
// UpdateInfo — the login screen renders a persistent top-right badge when
// an update is available. Tapping it downloads and silently installs the
// update (Windows: elevated via PowerShell Start-Process -Verb RunAs,
// since installer.iss requires admin; macOS: DMG swap). Dart-side error
// paths no longer auto-open the browser on failure — only the macOS
// detached post-exit install script (which runs after this process has
// already called exit(0) and can't show any other UI) still opens the
// release page as a last resort on its own internal failure.
//
// The manifest is uploaded as a GitHub Release *asset* on the 'latest' tag
// by .github/workflows/build-windows.yml / build-macos.yml on every push to
// main, and is fetched via the static release-asset download URL
// (github.com/OWNER/REPO/releases/download/latest/FILENAME), which is
// served through GitHub's CDN redirect — NOT the api.github.com REST API.
// This means it is never subject to GitHub's unauthenticated 60
// requests/hour PER-IP rate limit, which previously caused update checks to
// silently fail for schools sharing one public IP (the old approach polled
// api.github.com/repos/.../releases/tags/latest directly). Because the rate
// limit no longer applies, no client-side throttle/cache is needed either.
// See docs/superpowers/specs/2026-07-11-monitoring-flutter-update-mechanism-design.md
// and docs/superpowers/specs/2026-07-16-monitoring-flutter-update-badge-design.md
// (in the alochi monorepo) for the original link-out-only design — superseded
// by the auto-install behavior below (commit 3f37a0b), which predates a spec.
//
// Production bug (fixed here): computer labs with slow/unreliable internet
// would silently never learn an update existed — a single manifest-fetch
// timeout with no retry, and an unbounded/unretried download stream, meant
// some machines in the same lab stayed on old app versions indefinitely
// while others on better wifi succeeded. Fix: generous timeouts + retry
// with backoff on both the manifest fetch and the download stream (which
// also now detects mid-transfer stalls, not just a slow initial connect),
// a periodic re-check while idle at the login screen so a failed startup
// check gets more chances without a full relaunch, and a visible in-app
// failure signal (SnackBar with a retry action) instead of only a
// silently-opened browser tab.

import '../diagnostics/error_log.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:path_provider/path_provider.dart';

/// Timeout for the manifest HTTP GET itself. 20s (not the previous 5s)
/// gives slow lab wifi a real chance to complete a tiny JSON fetch.
const Duration _manifestTimeout = Duration(seconds: 20);

/// Timeout applied between individual byte-stream events while downloading
/// the installer/DMG — this is what catches a stalled/dropped connection
/// mid-transfer, which a connect-only timeout would never see.
const Duration _downloadChunkTimeout = Duration(seconds: 30);

/// Total attempts (initial + retries) for both the manifest fetch and the
/// download transfer.
const int _maxAttempts = 3;

/// Runs [action] up to [attempts] times with linear backoff (3s, 6s, ...)
/// between attempts, returning the first successful result. Rethrows the
/// last error if every attempt fails. A single slow/dropped response on
/// unreliable lab wifi must not be treated as "no update available" or
/// "download impossible" on the first try — it usually just needs another
/// attempt a few seconds later.
Future<T> _withRetry<T>(
  Future<T> Function() action, {
  int attempts = _maxAttempts,
}) async {
  Object? lastError;
  for (var attempt = 1; attempt <= attempts; attempt++) {
    try {
      return await action();
    } catch (e) {
      lastError = e;
      if (attempt < attempts) {
        await Future.delayed(Duration(seconds: 3 * attempt));
      }
    }
  }
  throw lastError!;
}

/// Downloads [url] to [savePath], retrying the whole transfer from scratch
/// up to [_maxAttempts] times if the connection stalls or drops mid-stream.
/// There is no partial-download resume — a fresh retry of a few-MB
/// installer is cheap enough that resume isn't worth the added complexity.
/// Any partial file from a failed attempt is deleted before the next try so
/// a later successful attempt can't append to/mix with stale bytes.
/// Arguments of the macOS last-resort `curl` download. https only, also for
/// every redirect hop (GitHub redirects release assets to its CDN): a
/// downgrade to http or another scheme is refused by curl itself.
@visibleForTesting
List<String> curlFallbackArgs(String url, String savePath) => [
      '--proto',
      '=https',
      '--proto-redir',
      '=https',
      '-L',
      '-f',
      '--connect-timeout',
      '25',
      '-o',
      savePath,
      url,
    ];

Future<void> _downloadWithRetry(
  String url,
  String savePath, {
  Function(double)? onProgress,
}) async {
  try {
    await _withRetry(() => _downloadOnce(url, savePath, onProgress));
  } catch (e) {
    // Last-resort fallback: only on macOS, only after all http-based
    // retries are exhausted. curl uses the system's own TLS/network stack
    // (CFNetwork), which is a genuinely different code path from
    // package:http's dart:io HttpClient — if the http path fails for a
    // reason specific to that stack, curl may still succeed. Progress is
    // NOT parsed from curl's output (fragile stderr scraping for no clear
    // benefit here) — the bar just resets to 0% for this final attempt.
    if (!Platform.isMacOS) rethrow;
    final hasCurl = await Process.run('which', ['curl'])
        .then((r) => r.exitCode == 0)
        .catchError((_) => false);
    if (!hasCurl) rethrow;
    onProgress?.call(0.0);
    final result = await Process.run('curl', curlFallbackArgs(url, savePath));
    if (result.exitCode != 0) {
      try {
        final partial = File(savePath);
        if (await partial.exists()) await partial.delete();
      } catch (_) {}
      throw HttpException(
        'HTTP download failed ($e); curl fallback also failed '
        '(exit ${result.exitCode}): ${result.stderr}',
      );
    }
    onProgress?.call(1.0);
  }
}

/// One download attempt without retries or the curl fallback (tests only).
@visibleForTesting
Future<void> downloadOnceForTest(String url, String savePath,
        {Function(double)? onProgress}) =>
    _downloadOnce(url, savePath, onProgress);

Future<void> _downloadOnce(
  String url,
  String savePath,
  Function(double)? onProgress,
) async {
  final file = File(savePath);
  if (await file.exists()) {
    try {
      await file.delete();
    } catch (_) {}
  }

  final client = http.Client();
  try {
    // Fast path: 4 byte ranges at once. Any probe problem (no range support,
    // odd redirect, tiny file) quietly falls through to the single stream.
    _RangeProbe? probe;
    try {
      probe = await _probeRange(client, url);
    } catch (_) {}
    if (probe != null && probe.total >= _parallelMinBytes) {
      await _downloadParallel(client, probe, savePath, onProgress);
      return;
    }

    final request = http.Request('GET', Uri.parse(url))
      ..followRedirects = true
      ..maxRedirects = 10;
    final response =
        await client.send(request).timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw HttpException(
        'Update download failed with status ${response.statusCode}',
      );
    }

    final contentLength = response.contentLength;
    var downloaded = 0;
    // Throttled: raw network chunks can arrive far more than once per
    // frame, and each onProgress call triggers a setState in the caller —
    // forwarding every chunk was flooding the UI thread with rebuilds
    // (the actual cause of the reported interface lag, not download
    // speed). Emit at most 10x/sec, plus always the final 100%.
    var lastEmit = 0.0;
    var lastEmitTime = DateTime.fromMillisecondsSinceEpoch(0);
    final sink = file.openWrite();
    try {
      await for (final chunk
          in response.stream.timeout(_downloadChunkTimeout)) {
        sink.add(chunk);
        downloaded += chunk.length;
        if (contentLength != null && onProgress != null) {
          final progress = downloaded / contentLength;
          final now = DateTime.now();
          if (progress - lastEmit >= 0.01 ||
              now.difference(lastEmitTime).inMilliseconds >= 100 ||
              progress >= 1.0) {
            lastEmit = progress;
            lastEmitTime = now;
            onProgress(progress);
          }
        }
      }
    } finally {
      await sink.close();
    }
  } finally {
    client.close();
  }
}

/// Number of byte ranges fetched at once, and the size under which a single
/// stream is used. The mirror caps each connection at 5 MB/s, so 4 pieces ~20 MB/s.
const int _parallelPieces = 4;
const int _parallelMinBytes = 4 * 1024 * 1024;
const int _parallelMaxBytes = 500 * 1024 * 1024;

/// Inclusive [start, end] byte ranges that cover [total] bytes in at most
/// [pieces] near-equal parts.
@visibleForTesting
List<List<int>> splitRanges(int total, int pieces) {
  if (total <= 0) return const [];
  final n = pieces < 1 ? 1 : (pieces > total ? total : pieces);
  final base = total ~/ n;
  final extra = total % n;
  final out = <List<int>>[];
  var start = 0;
  for (var i = 0; i < n; i++) {
    final len = base + (i < extra ? 1 : 0);
    out.add([start, start + len - 1]);
    start += len;
  }
  return out;
}

class _RangeProbe {
  final Uri url;
  final int total;
  const _RangeProbe(this.url, this.total);
}

/// Follows redirects by hand (https only, 6 hops) with a `Range: bytes=0-0`
/// request to find the final URL and the file size. Null = ranges not usable.
Future<_RangeProbe?> _probeRange(http.Client client, String url) async {
  var uri = Uri.parse(url);
  for (var hop = 0; hop < 6; hop++) {
    final req = http.Request('GET', uri)
      ..followRedirects = false
      ..headers['Range'] = 'bytes=0-0';
    final res = await client.send(req).timeout(const Duration(seconds: 20));
    await res.stream.drain<void>();
    if (res.isRedirect) {
      final loc = res.headers['location'];
      if (loc == null) return null;
      uri = uri.resolve(loc);
      if (uri.scheme != 'https') return null;
      continue;
    }
    if (res.statusCode != 206) return null;
    final m = RegExp(r'^bytes 0-0/(\d+)$')
        .firstMatch(res.headers['content-range'] ?? '');
    if (m == null) return null;
    final total = int.parse(m.group(1)!);
    if (total <= 0 || total > _parallelMaxBytes) return null;
    return _RangeProbe(uri, total);
  }
  return null;
}

/// Fetches [probe.total] bytes as [_parallelPieces] concurrent ranges into
/// [savePath]. A piece retries (resuming where it stopped) up to 3 times, which
/// also covers the mirror answering 503/429 when its per-IP limit is hit.
/// ponytail: no resume across app restarts; add if 20 MB updates still fail on bad links.
Future<void> _downloadParallel(http.Client client, _RangeProbe probe,
    String savePath, Function(double)? onProgress) async {
  final raf = await File(savePath).open(mode: FileMode.write);
  var aborted = false; // set when one piece gave up: the others stop retrying
  try {
    await raf.truncate(probe.total);
    // All pieces share one file handle: serialize seek+write.
    var tail = Future<void>.value();
    Future<void> writeAt(int offset, List<int> data) {
      final next = tail.then((_) async {
        await raf.setPosition(offset);
        await raf.writeFrom(data);
      });
      tail = next.catchError((_) {});
      return next;
    }

    var received = 0;
    var lastEmit = 0.0;
    var lastEmitTime = DateTime.fromMillisecondsSinceEpoch(0);
    void progress() {
      if (onProgress == null) return;
      final p = received / probe.total;
      final now = DateTime.now();
      if (p - lastEmit >= 0.01 ||
          now.difference(lastEmitTime).inMilliseconds >= 100 ||
          p >= 1.0) {
        lastEmit = p;
        lastEmitTime = now;
        onProgress(p);
      }
    }

    Future<void> piece(int start, int end) async {
      var pos = start;
      for (var attempt = 1;; attempt++) {
        try {
          final req = http.Request('GET', probe.url)
            ..followRedirects = false
            ..headers['Range'] = 'bytes=$pos-$end';
          final res =
              await client.send(req).timeout(const Duration(seconds: 20));
          if (res.statusCode != 206) {
            await res.stream.drain<void>();
            throw HttpException('range request failed: ${res.statusCode}');
          }
          await for (final chunk
              in res.stream.timeout(_downloadChunkTimeout)) {
            if (pos + chunk.length > end + 1) {
              throw const HttpException('range response too long');
            }
            await writeAt(pos, chunk);
            pos += chunk.length;
            received += chunk.length;
            progress();
          }
          if (pos != end + 1) throw const HttpException('range cut short');
          return;
        } catch (_) {
          if (aborted || attempt >= 3) rethrow;
          await Future.delayed(Duration(seconds: attempt));
        }
      }
    }

    await Future.wait([
      for (final r in splitRanges(probe.total, _parallelPieces))
        piece(r[0], r[1]),
    ]);
  } finally {
    aborted = true;
    await raf.close();
  }
}

/// The only version shape accepted from a manifest: 3-4 dot-separated
/// numbers plus an optional `+build`. The value is later embedded in an
/// installer file name, so nothing else (spaces, `$`, `(`, `\`, `..`) may pass.
final RegExp _versionShape = RegExp(r'^\d{1,9}(\.\d{1,9}){2,3}(\+\d{1,9})?$');

/// True if [remote] is strictly newer than [local] ("X.Y.Z[.W][+build]").
/// Numeric comparison of every segment, not string comparison - "1.0.9" vs
/// "1.0.10" must compare correctly; the `+build` part is ignored. Returns
/// false (not an error) for malformed input, since this only gates whether to
/// show the update badge.
bool isNewerVersion(String remote, String local) {
  final r = _parseVersionParts(remote);
  final l = _parseVersionParts(local);
  if (r == null || l == null) return false;
  for (var i = 0; i < 4; i++) {
    final a = i < r.length ? r[i] : 0;
    final b = i < l.length ? l[i] : 0;
    if (a != b) return a > b;
  }
  return false;
}

List<int>? _parseVersionParts(String version) {
  if (!_versionShape.hasMatch(version)) return null;
  return version.split('+').first.split('.').map(int.parse).toList();
}

/// A PowerShell single-quoted literal: nothing inside is expanded (`$(...)`,
/// backticks), a quote is doubled.
String _psQuote(String s) => "'${s.replaceAll("'", "''")}'";

/// Encodes [s] as UTF-16LE bytes, the format PowerShell's -EncodedCommand
/// expects to be base64'd. Used to pass the installer launch script without
/// any string-interpolation quoting/escaping pitfalls around the file path.
Uint8List _utf16LEBytes(String s) {
  final bytes = Uint8List(s.length * 2);
  for (var i = 0; i < s.length; i++) {
    final code = s.codeUnitAt(i);
    bytes[i * 2] = code & 0xFF;
    bytes[i * 2 + 1] = (code >> 8) & 0xFF;
  }
  return bytes;
}

/// Hosts the installer / DMG may be downloaded from. The release workflows
/// (build-windows.yml / build-macos.yml) publish every installer as a GitHub
/// release asset, so `github.com` is the only host the manifest `url` may name
/// (GitHub then redirects to its own CDN). The Alochi backend host is not part
/// of the update flow.
const Set<String> _allowedUpdateHosts = {'github.com'};

/// True for an `https://` URL whose host is exactly one of [_allowedUpdateHosts].
@visibleForTesting
bool isAllowedUpdateUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https') return false;
  return _allowedUpdateHosts.contains(uri.host.toLowerCase());
}

/// The UZ mirror that serves the same release files from inside Uzbekistan
/// (the GitHub CDN is slow from there). Tried first; GitHub stays the fallback.
const String _mirrorHost = 'dl.alochi.org';
final RegExp _fileNameShape = RegExp(r'^[A-Za-z0-9._-]+$');

/// True only for `https://dl.alochi.org/monitoring/<expectedName>` (no query,
/// no fragment, no other path). [expectedName] is the file name of the GitHub
/// `url`, so a manifest cannot point the mirror at some other file; the SHA-256
/// is still checked on whatever the mirror returns.
@visibleForTesting
bool isAllowedMirrorUrl(String url, String expectedName) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https') return false;
  if (uri.host.toLowerCase() != _mirrorHost || uri.hasPort) return false;
  if (uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) return false;
  if (!_fileNameShape.hasMatch(expectedName)) return false;
  final seg = uri.pathSegments;
  return seg.length == 2 && seg[0] == 'monitoring' && seg[1] == expectedName;
}

/// File name (last path segment) of [url], or '' when it has none.
String _urlFileName(String url) {
  final seg = Uri.tryParse(url)?.pathSegments ?? const <String>[];
  return seg.isEmpty ? '' : seg.last;
}

/// The downloaded installer was refused (disallowed URL or hash mismatch).
/// Never shown to the user: the dialog falls back to its generic localized
/// message and the detail goes to the update log.
class UpdateIntegrityException implements Exception {
  final String message;
  const UpdateIntegrityException(this.message);
  @override
  String toString() => 'UpdateIntegrityException: $message';
}

final RegExp _hex64 = RegExp(r'^[0-9a-f]{64}$');
bool _loggedNoHash = false;

/// Normalizes a manifest hash: null when absent/blank, else lowercase hex.
/// A present but malformed value is NOT ignored (that would let a mangled
/// manifest turn the check off): it throws [UpdateIntegrityException].
String? _normalizeSha256(String? raw) {
  var v = raw?.trim().toLowerCase() ?? '';
  if (v.startsWith('sha256:')) v = v.substring('sha256:'.length).trim();
  if (v.isEmpty) return null;
  if (!_hex64.hasMatch(v)) {
    throw const UpdateIntegrityException(
        'manifest sha256 is not 64 hex digits');
  }
  return v;
}

/// Downloads [info] to [savePath] and checks it: the URL must pass
/// [isAllowedUpdateUrl], and when the manifest carried a SHA-256 the file's
/// digest must match (case-insensitive). Without a hash the file is accepted
/// as before (logged once). On ANY failure the file is deleted, so a partial
/// or refused installer never stays on disk.
@visibleForTesting
Future<void> downloadVerified(
  UpdateInfo info,
  String savePath, {
  String? mirrorUrl,
  Function(double)? onProgress,
  Future<void> Function(String url, String savePath,
          {Function(double)? onProgress})
      download = _downloadWithRetry,
}) async {
  if (!isAllowedUpdateUrl(info.downloadUrl)) {
    throw UpdateIntegrityException(
        'download url not allowed: ${Uri.tryParse(info.downloadUrl)?.host}');
  }
  final expected = _normalizeSha256(info.sha256);

  Future<void> fetchAndCheck(String url) async {
    await download(url, savePath, onProgress: onProgress);
    if (expected == null) {
      if (!_loggedNoHash) {
        _loggedNoHash = true;
        debugPrint('UpdateService: manifest has no sha256, installer '
            'integrity is not verified');
      }
      return;
    }
    final actual =
        (await sha256.bind(File(savePath).openRead()).first).toString();
    if (actual != expected) {
      throw UpdateIntegrityException(
          'sha256 mismatch (expected $expected, got $actual)');
    }
  }

  try {
    // Mirror first. Any failure (HTTP, timeout, wrong hash) just means
    // "use GitHub": the bad file is deleted and the original path runs.
    if (mirrorUrl != null &&
        isAllowedMirrorUrl(mirrorUrl, _urlFileName(info.downloadUrl))) {
      try {
        await fetchAndCheck(mirrorUrl);
        return;
      } catch (e) {
        debugPrint('UpdateService: mirror download failed, using GitHub: $e');
        await _deleteQuietly(savePath);
        ErrorLog.record(e, 'update:mirror-fallback');
      }
    }
    await fetchAndCheck(info.downloadUrl);
  } catch (_) {
    await _deleteQuietly(savePath);
    rethrow;
  }
}

Future<void> _deleteQuietly(String path) async {
  try {
    final f = File(path);
    if (await f.exists()) await f.delete();
  } catch (_) {}
}

/// Starts a process and waits at most [timeout] for it to exit. On timeout the
/// child is killed (it used to be left running forever behind the dialog) and
/// -1 is returned. Output is drained so the child can never block on a full
/// pipe.
@visibleForTesting
Future<int> runBounded(
    Future<Process> Function() start, Duration timeout) async {
  final proc = await start();
  unawaited(proc.stdout.drain<void>().catchError((_) {}));
  unawaited(proc.stderr.drain<void>().catchError((_) {}));
  try {
    return await proc.exitCode.timeout(timeout);
  } on TimeoutException {
    proc.kill();
    return -1;
  }
}

/// Turns a decoded manifest into [UpdateInfo], or null when it is malformed,
/// not newer than [currentVersion], or names a disallowed download URL. The
/// optional `sha256` / `installer_sha256` field is carried through verbatim.
@visibleForTesting
UpdateInfo? parseUpdateManifest(Object? decoded, String currentVersion) {
  if (decoded is! Map<String, dynamic>) return null;

  final latestVersion = decoded['version'];
  final downloadUrl = decoded['url'];
  if (latestVersion is! String || downloadUrl is! String) return null;

  // Also the shape gate: a version that is not strictly X.Y.Z[.W][+build]
  // never reaches the installer file name (see [_versionShape]).
  if (!isNewerVersion(latestVersion, currentVersion)) return null;

  // A manifest naming any other host (or plain http) is not an update.
  if (!isAllowedUpdateUrl(downloadUrl)) {
    debugPrint('UpdateService: manifest url host not allowed, ignoring: '
        '${Uri.tryParse(downloadUrl)?.host}');
    return null;
  }
  final hash = decoded['sha256'] ?? decoded['installer_sha256'];

  // Linux only: the .deb the app can install itself (the main `url` stays the
  // tar.gz for older clients). A disallowed or half-specified pair is simply
  // ignored, so such a manifest degrades to "open the release page".
  final debUrl = decoded['deb_url'];
  final debHash = decoded['deb_sha256'];
  final hasDeb = debUrl is String &&
      isAllowedUpdateUrl(debUrl) &&
      debHash is String &&
      debHash.trim().isNotEmpty;

  // Optional UZ-mirror copies of the same files. Dropped unless they name
  // exactly the same file name on the pinned mirror host.
  String? mirrorOf(Object? raw, String githubUrl) =>
      raw is String && isAllowedMirrorUrl(raw, _urlFileName(githubUrl))
          ? raw
          : null;

  // Optional display-only metadata; a missing or malformed value is simply
  // unknown, never a reason to reject the update.
  final pub = decoded['pub_date'];
  final size = decoded['size'];

  return UpdateInfo(
    latestVersion: latestVersion,
    currentVersion: currentVersion,
    downloadUrl: downloadUrl,
    sha256: hash?.toString(),
    debUrl: hasDeb ? debUrl : null,
    debSha256: hasDeb ? debHash : null,
    mirrorUrl: mirrorOf(decoded['mirror_url'], downloadUrl),
    debMirrorUrl:
        hasDeb ? mirrorOf(decoded['deb_mirror_url'], debUrl) : null,
    releasedAt: pub is String ? DateTime.tryParse(pub) : null,
    sizeBytes: size is num && size > 0 ? size.toInt() : null,
  );
}

/// Result of a successful update check: a newer version exists.
class UpdateInfo {
  final String latestVersion;
  final String currentVersion;
  final String downloadUrl;

  /// Hex SHA-256 of the installer, from the manifest's optional `sha256` /
  /// `installer_sha256` field. Null when the manifest has none (old backend /
  /// old CI): the download is then installed exactly as before.
  final String? sha256;

  /// Linux: URL and hex SHA-256 of the .deb (manifest `deb_url` / `deb_sha256`).
  /// Both null on other platforms or when the manifest has no .deb.
  final String? debUrl;
  final String? debSha256;

  /// Optional UZ-mirror URL of the main file / of the .deb (see
  /// [isAllowedMirrorUrl]). Tried before the GitHub URL.
  final String? mirrorUrl;
  final String? debMirrorUrl;

  /// Release date from the manifest's optional `pub_date`; null when absent
  /// or unparseable. Display-only.
  final DateTime? releasedAt;

  /// Installer size from the manifest's optional `size` (bytes); null when
  /// absent — see [UpdateService.fetchInstallerSize] for the lazy fallback.
  final int? sizeBytes;

  const UpdateInfo({
    required this.latestVersion,
    required this.currentVersion,
    required this.downloadUrl,
    this.sha256,
    this.debUrl,
    this.debSha256,
    this.mirrorUrl,
    this.debMirrorUrl,
    this.releasedAt,
    this.sizeBytes,
  });
}

/// Result of an install attempt. On the success path the app has already
/// called `exit(0)` and relaunched itself (Windows) or handed off to a
/// detached script (macOS) — so `UpdateResult.success()` is only ever
/// theoretically reachable there. The one real success is Linux without a
/// self-installable .deb, where the button just opens the release page. [error] is null for every failure the user would only see as
/// raw exception text: the UI then shows its generic localized message and the
/// detail stays in the update log (see [UpdateService._logUpdateFailure]).
class UpdateResult {
  final bool success;
  final String? error;
  const UpdateResult.success()
      : success = true,
        error = null;
  const UpdateResult.failed(this.error) : success = false;
}

/// Whether a Linux install can update itself: a real .deb install (the
/// binary lives under /opt/alochi-monitoring, where the package puts it), the
/// polkit `pkexec` helper present, and a .deb named in the manifest.
@visibleForTesting
bool linuxSelfInstallPossible({
  required bool isLinux,
  required String executable,
  required bool hasPkexec,
  required UpdateInfo info,
}) =>
    isLinux &&
    hasPkexec &&
    executable.startsWith('/opt/alochi-monitoring/') &&
    info.debUrl != null &&
    info.debSha256 != null;

/// `pkexec` arguments that install [debPath] non-interactively. apt-get (not
/// dpkg -i) so a new dependency would be pulled in; `--allow-downgrades`
/// because a pinned older release must also be installable.
@visibleForTesting
List<String> linuxInstallCommand(String debPath) => [
      'env',
      'DEBIAN_FRONTEND=noninteractive',
      'apt-get',
      'install',
      '-y',
      '--allow-downgrades',
      debPath,
    ];

class UpdateService {
  UpdateService._();
  static final UpdateService instance = UpdateService._();

  static const String _manifestUrlWindows =
      'https://github.com/rusthype/alochi-monitoring/releases/download/latest/latest-windows.json';
  static const String _manifestUrlMacOS =
      'https://github.com/rusthype/alochi-monitoring/releases/download/latest/latest-macos.json';
  static const String _manifestUrlLinux =
      'https://github.com/rusthype/alochi-monitoring/releases/download/latest/latest-linux.json';
  static const String _releasePageUrl =
      'https://github.com/rusthype/alochi-monitoring/releases/tag/latest';

  /// Per-OS update manifest (Windows is the default).
  @visibleForTesting
  static String manifestUrlFor({bool isMacOS = false, bool isLinux = false}) =>
      isMacOS
          ? _manifestUrlMacOS
          : isLinux
              ? _manifestUrlLinux
              : _manifestUrlWindows;

  Timer? _recheckTimer;

  /// Checks the static release-asset manifest, retrying up to [_maxAttempts]
  /// times (20s timeout per attempt, linear backoff) before giving up — see
  /// [_withRetry]. Any failure that survives all attempts (offline, non-200,
  /// malformed JSON) is swallowed silently, matching HeartbeatService's
  /// error-handling pattern (lib/core/services/heartbeat_service.dart:62-71)
  /// — never throws, never blocks app startup. Returns null when no update
  /// is available or the check ultimately failed; callers must treat both
  /// cases identically (no badge). Combine with [startPeriodicRecheck] for
  /// callers that stay on-screen long enough to benefit from a later retry
  /// beyond this method's own attempts.
  Future<UpdateInfo?> fetchUpdateInfo() async {
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      final currentVersion = packageInfo.version;

      final manifestUrl =
          manifestUrlFor(isMacOS: Platform.isMacOS, isLinux: Platform.isLinux);
      final resp = await _withRetry(
        () => http.get(Uri.parse(manifestUrl)).timeout(_manifestTimeout),
      );
      if (resp.statusCode != 200) return null;

      return parseUpdateManifest(jsonDecode(resp.body), currentVersion);
    } catch (e) {
      debugPrint(
          'UpdateService.fetchUpdateInfo: check failed after retries: $e');
      return null;
    }
  }

  /// Starts re-checking the manifest every [interval] while the caller
  /// stays idle on-screen (e.g. sitting at the login/catalog screen between
  /// test sessions). A machine whose very first check failed — even after
  /// [fetchUpdateInfo]'s own internal retries — gets another chance without
  /// needing a full app relaunch, which in practice is often the only thing
  /// that would otherwise trigger a re-check. [onUpdateFound] is only
  /// invoked when a newer version is actually found. Safe to call more than
  /// once; each call replaces any previously running timer. Callers must
  /// pair this with [stopPeriodicRecheck] (e.g. in `State.dispose()`).
  void startPeriodicRecheck(
    void Function(UpdateInfo info) onUpdateFound, {
    Duration interval = const Duration(minutes: 30),
  }) {
    _recheckTimer?.cancel();
    _recheckTimer = Timer.periodic(interval, (_) async {
      final info = await fetchUpdateInfo();
      if (info != null) onUpdateFound(info);
    });
  }

  /// Stops any timer started by [startPeriodicRecheck]. No-op if none is
  /// running.
  void stopPeriodicRecheck() {
    _recheckTimer?.cancel();
    _recheckTimer = null;
  }

  /// Downloads the update installer and executes it silently, then exits
  /// the app. Returns [UpdateResult.success] only in the (practically
  /// unreachable, since a successful install calls [exit]) success path;
  /// returns [UpdateResult.failed] with the error when auto-install fails
  /// after retries. Opening the release page is no longer automatic on
  /// failure — it's now a manual "Open in browser" action offered by the
  /// update dialog, which the caller should surface alongside the error.
  Future<UpdateResult> downloadAndInstallUpdate(UpdateInfo info,
      {Function(double)? onProgress}) async {
    String? installerPath;
    try {
      if (Platform.isMacOS) {
        return await _updateMacOS(info, onProgress);
      }

      if (Platform.isLinux) {
        if (canSelfInstallLinux(info)) {
          return await _updateLinux(info, onProgress);
        }
        // tar.gz install, no pkexec, or a manifest without a .deb: the
        // "Download" button opens the release page, which is the whole action
        // — a success (no error state); nothing was installed or exited.
        await (openReleasePageOverride ?? openReleasePage)();
        return const UpdateResult.success();
      }

      if (!Platform.isWindows) {
        // Auto-install is currently only supported on Windows and macOS —
        // no automatic browser open here anymore; the caller (UI) decides
        // whether/when to offer an explicit "open in browser" action.
        return const UpdateResult.failed(null);
      }

      final tempDir = await getTemporaryDirectory();
      final savePath =
          '${tempDir.path}\\AlochiMonitoring-Setup-${info.latestVersion}.exe';
      installerPath = savePath;

      // Retries the whole transfer (up to _maxAttempts times) on a stalled
      // or dropped connection — see _downloadWithRetry. Throws on final
      // failure, caught by the outer catch below which falls back to
      // openReleasePage() and reports failure to the caller.
      // Host-pinned and (when the manifest has a sha256) hash-verified; a
      // refused or partial file is deleted by downloadVerified.
      await downloadVerified(info, savePath,
          mirrorUrl: info.mirrorUrl, onProgress: onProgress);

      // Launch installer with UAC elevation.
      // InnoSetup's installer.iss has PrivilegesRequired=admin, so the
      // compiled Setup.exe requires elevation to run. Process.start() uses
      // CreateProcess under the hood, which does not reliably surface the
      // UAC consent prompt (it either fails with ERROR_ELEVATION_REQUIRED,
      // or silently succeeds only if UAC happens to be disabled). Instead,
      // shell out to PowerShell's Start-Process -Verb RunAs, which is the
      // standard way to get Windows to show the UAC prompt from a
      // non-elevated parent and to wait for the elevated child to finish.
      //
      // InnoSetup supports /SILENT (shows progress) or /VERYSILENT (no UI)
      // /CLOSEAPPLICATIONS will close the current running app so it can overwrite
      final exePath = Platform.resolvedExecutable;
      final psScript = '''
try {
  \$p = Start-Process -FilePath ${_psQuote(savePath)} -ArgumentList "/SILENT","/CLOSEAPPLICATIONS" -Verb RunAs -Wait -PassThru
  if (\$p.ExitCode -eq 0) {
    Start-Sleep -Seconds 1
    Start-Process -FilePath ${_psQuote(exePath)}
  }
  exit \$p.ExitCode
} catch {
  exit 1
}
''';
      final encoded = base64Encode(_utf16LEBytes(psScript));
      // Bounded wait: if the UAC prompt never gets a response (user AFK,
      // minimized, on another virtual desktop), the wait would otherwise never
      // end, leaving the login screen's update badge stuck forever. 3 minutes
      // covers realistic UAC reaction time + the installer's file copy; on
      // timeout the PowerShell child is killed, not left running.
      final exitCode = await runBounded(
        () => Process.start(
          'powershell.exe',
          ['-NoProfile', '-NonInteractive', '-EncodedCommand', encoded],
        ),
        const Duration(minutes: 3),
      );

      if (exitCode != 0) {
        throw Exception(
          'Windows installer failed or was cancelled (exit code $exitCode)',
        );
      }

      await _deleteQuietly(savePath);
      exit(0);
    } catch (e) {
      debugPrint('UpdateService.downloadAndInstallUpdate (Windows) error: $e');
      await _logUpdateFailure('windows-download-or-install', e);
      // The raw exception stays in the log; the dialog shows its generic
      // localized message (error == null).
      return const UpdateResult.failed(null);
    } finally {
      // Never reached on the success path (exit(0) above): a failed, refused
      // or cancelled run leaves no installer behind in the temp folder.
      final left = installerPath;
      if (left != null) await _deleteQuietly(left);
    }
  }

  /// True when this Linux install came from the .deb (binary under
  /// /opt/alochi-monitoring), pkexec exists for the admin prompt, and the
  /// manifest offers a .deb. Anything else (tar.gz, no polkit) keeps the
  /// "open the release page" behaviour.
  bool canSelfInstallLinux(UpdateInfo info) => linuxSelfInstallPossible(
        isLinux: Platform.isLinux,
        executable: Platform.resolvedExecutable,
        hasPkexec: File('/usr/bin/pkexec').existsSync(),
        info: info,
      );

  Future<UpdateResult> _updateLinux(
      UpdateInfo info, Function(double)? onProgress) async {
    String? debPath;
    try {
      final tempDir = await getTemporaryDirectory();
      final path =
          '${tempDir.path}/AlochiMonitoring-Update-${info.latestVersion}.deb';
      debPath = path;
      await downloadVerified(
        UpdateInfo(
          latestVersion: info.latestVersion,
          currentVersion: info.currentVersion,
          downloadUrl: info.debUrl!,
          sha256: info.debSha256,
        ),
        path,
        mirrorUrl: info.debMirrorUrl,
        onProgress: onProgress,
      );

      // pkexec shows the desktop's own admin-password dialog. 5 minutes
      // covers the prompt plus the install; on timeout the child is killed.
      final exitCode = await runBounded(
        () => Process.start('pkexec', linuxInstallCommand(path)),
        const Duration(minutes: 5),
      );
      if (exitCode != 0) {
        throw Exception('apt-get install failed or was cancelled '
            '(pkexec exit code $exitCode)');
      }
      await _deleteQuietly(path);

      // Relaunch from a detached shell AFTER this process has exited: a
      // second instance started now would just hand over to this one
      // (single-instance GApplication).
      await Process.start(
        '/bin/sh',
        ['-c', 'sleep 2; exec "\$0"', Platform.resolvedExecutable],
        mode: ProcessStartMode.detached,
      );
      exit(0);
    } catch (e) {
      debugPrint('UpdateService._updateLinux error: $e');
      if (debPath != null) await _deleteQuietly(debPath);
      await _logUpdateFailure('linux-download-or-install', e);
      return const UpdateResult.failed(null);
    }
  }

  /// macOS install path: download the DMG, mount/copy/unmount via a shell
  /// script, relaunch. Wrapped in its own try/catch (previously missing —
  /// a bare exception here would have propagated up and only been caught by
  /// [downloadAndInstallUpdate]'s outer handler with no macOS-specific
  /// logging) so failures are logged with which step failed and reported
  /// back to the caller as [UpdateResult.failed] — opening the release page
  /// is now a manual action offered by the update dialog, not an automatic
  /// fallback from this method.
  Future<UpdateResult> _updateMacOS(
      UpdateInfo info, Function(double)? onProgress) async {
    try {
      final tempDir = await getTemporaryDirectory();
      final dmgPath = '${tempDir.path}/AlochiMonitoring-Update.dmg';

      // Retries the whole transfer (up to _maxAttempts times) on a stalled
      // or dropped connection — see _downloadWithRetry.
      await downloadVerified(info, dmgPath,
          mirrorUrl: info.mirrorUrl, onProgress: onProgress);

      // Create a shell script to mount, copy, unmount, and relaunch.
      // Every step that can fail is checked explicitly and logged: silently
      // continuing after a failed rm/cp would leave the OLD app in place (a
      // failed `rm -rf` leaves the old .app directory sitting there, which
      // makes the following `cp -R` copy INTO it as a nested subdirectory
      // instead of replacing it — no error, just a wrong result) and then
      // `open -a` would relaunch that stale app while looking like success.
      // On any failure we fall back to openReleasePage(), matching the
      // fallback philosophy used everywhere else in this file. Note this
      // script runs detached AFTER this Dart process has already called
      // exit(0) below, so a failure at this stage (as opposed to the
      // network download above) can only surface via its own browser
      // fallback and log file, not via the in-app retry banner.
      final scriptPath = '${tempDir.path}/update.sh';
      final script = '''#!/bin/bash
LOG="\$HOME/Library/Logs/AlochiMonitoringUpdate.log"
sleep 2
MOUNT_PATH=\$(hdiutil attach "$dmgPath" -nobrowse | grep -o '/Volumes/.*' | tail -1 | xargs)
if [ -z "\$MOUNT_PATH" ]; then
    echo "\$(date): hdiutil attach failed to produce a mount path" >> "\$LOG"
    open "$_releasePageUrl"
    exit 1
fi
if ! rm -rf "/Applications/alochi_monitoring.app"; then
    echo "\$(date): rm -rf of old app failed" >> "\$LOG"
    hdiutil detach "\$MOUNT_PATH" -force
    open "$_releasePageUrl"
    exit 1
fi
if ! ditto "\$MOUNT_PATH/alochi_monitoring.app" "/Applications/alochi_monitoring.app"; then
    echo "\$(date): ditto of new app failed" >> "\$LOG"
    hdiutil detach "\$MOUNT_PATH" -force
    open "$_releasePageUrl"
    exit 1
fi
hdiutil detach "\$MOUNT_PATH" -force
open -a "/Applications/alochi_monitoring.app"
''';
      await File(scriptPath).writeAsString(script);
      await Process.run('chmod', ['+x', scriptPath]);

      await Process.start(scriptPath, [], mode: ProcessStartMode.detached);
      exit(0);
    } catch (e) {
      debugPrint('UpdateService._updateMacOS error: $e');
      await _logUpdateFailure('macos-download-or-install', e);
      return const UpdateResult.failed(null);
    }
  }

  /// Persists the actual exception behind a failed download/install so the
  /// next occurrence is diagnosable — [debugPrint] alone is invisible in a
  /// release build with no attached console, which previously left the
  /// generic "check your internet" SnackBar as the only trace of a failure.
  /// Shares the same log file the macOS post-install script already writes
  /// to ($HOME/Library/Logs/AlochiMonitoringUpdate.log via
  /// getApplicationSupportDirectory, cross-platform). Never throws — a
  /// logging failure must not mask the original error.
  Future<void> _logUpdateFailure(String stage, Object error) async {
    ErrorLog.record(error, 'update:$stage');
    try {
      final dir = await getApplicationSupportDirectory();
      final logFile = File('${dir.path}/AlochiMonitoringUpdate.log');
      await logFile.writeAsString(
        '${DateTime.now().toIso8601String()} [$stage] $error\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {
      // Logging must never throw and mask the original failure.
    }
  }

  final Map<String, int> _sizeCache = {};
  final Map<String, Future<int?>> _sizeInflight = {};

  /// HTTP client factory for the size HEAD; tests inject a fake.
  @visibleForTesting
  http.Client Function() sizeClientFactory = http.Client.new;

  /// Clears the memoized sizes (tests only).
  @visibleForTesting
  void resetSizeCache() {
    _sizeCache.clear();
    _sizeInflight.clear();
  }

  /// Synchronous size for [info]: the manifest value, else a size already
  /// fetched by [prefetchInstallerSize] / [fetchInstallerSize]; null if unknown.
  int? cachedInstallerSize(UpdateInfo info) =>
      info.sizeBytes ?? _sizeCache[info.downloadUrl];

  /// Fire-and-forget warm-up so the popover's size row is instant. Never
  /// throws; a no-op when the size is already known.
  void prefetchInstallerSize(UpdateInfo info) {
    if (cachedInstallerSize(info) != null) return;
    unawaited(fetchInstallerSize(info));
  }

  /// Installer size in bytes: the manifest's [UpdateInfo.sizeBytes] when
  /// present, else a best-effort HEAD (Content-Length, redirects followed) on
  /// the host-pinned download URL, memoized per URL (concurrent callers share
  /// one request; failures are not cached). Never throws; null when unknown.
  Future<int?> fetchInstallerSize(UpdateInfo info) {
    final known = cachedInstallerSize(info);
    if (known != null) return Future.value(known);
    if (!isAllowedUpdateUrl(info.downloadUrl)) return Future.value(null);
    // Block body on purpose: an arrow returning remove()'s value (this very
    // Future) would make whenComplete wait on itself forever.
    return _sizeInflight[info.downloadUrl] ??=
        _headSize(info.downloadUrl).whenComplete(() {
      _sizeInflight.remove(info.downloadUrl);
    });
  }

  Future<int?> _headSize(String url) async {
    final client = sizeClientFactory();
    try {
      final req = http.Request('HEAD', Uri.parse(url))
        ..followRedirects = true
        ..maxRedirects = 5;
      final resp = await client.send(req).timeout(const Duration(seconds: 6));
      await resp.stream.drain<void>();
      final len = resp.contentLength;
      if (resp.statusCode != 200 || len == null || len <= 0) return null;
      return _sizeCache[url] = len;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  /// Versions the user skipped during this app run. Deliberately in-memory:
  /// school PCs must be offered the update again after a restart.
  final Set<String> _skippedThisSession = <String>{};

  /// Hides the update pill for [version] until the app is restarted.
  void skipVersion(String version) => _skippedThisSession.add(version);

  /// True when the user chose "Skip" for exactly [version] during this run.
  bool isVersionSkipped(String version) =>
      _skippedThisSession.contains(version);

  /// Simulates an app restart in tests.
  @visibleForTesting
  void resetSkipped() => _skippedThisSession.clear();

  /// Test seam for the Linux "Download" action (avoids a real browser launch).
  @visibleForTesting
  Future<void> Function()? openReleasePageOverride;

  /// Opens the GitHub release page in the system browser so the user can
  /// download the new installer/DMG themselves.
  Future<void> openReleasePage() async {
    try {
      await launchUrl(
        Uri.parse(_releasePageUrl),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      // Swallowed
    }
  }
}

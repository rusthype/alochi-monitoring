// test/update_service_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:alochi_monitoring/core/services/update_service.dart';

/// HEAD stand-in: MockClient derives contentLength from the (empty) body, so a
/// tiny BaseClient reports the length explicitly.
class FakeHeadClient extends http.BaseClient {
  final Future<int?> Function(http.BaseRequest) onHead;
  FakeHeadClient(this.onHead);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final len = await onHead(request);
    return http.StreamedResponse(const Stream<List<int>>.empty(), 200,
        contentLength: len);
  }
}

void main() {
  group('installer size prefetch cache', () {
    final info = UpdateInfo(
      latestVersion: '1.0.171',
      currentVersion: '1.0.170',
      downloadUrl: 'https://github.com/rusthype/alochi-monitoring/x.exe',
      releasedAt: DateTime(2026, 11, 8),
    );
    final svc = UpdateService.instance;
    setUp(svc.resetSizeCache);
    tearDown(() {
      svc.resetSizeCache();
      svc.sizeClientFactory = http.Client.new;
    });

    test('two concurrent requests make a single HEAD, then cached', () async {
      var heads = 0;
      svc.sizeClientFactory = () => FakeHeadClient((req) async {
            expect(req.method, 'HEAD');
            heads++;
            await Future<void>.delayed(const Duration(milliseconds: 10));
            return 1234;
          });
      final results = await Future.wait(
          [svc.fetchInstallerSize(info), svc.fetchInstallerSize(info)]);
      expect(results, [1234, 1234]);
      expect(heads, 1);
      expect(svc.cachedInstallerSize(info), 1234);
      expect(await svc.fetchInstallerSize(info), 1234);
      expect(heads, 1);
    });

    test('prefetch fills the cache and never throws on failure', () async {
      svc.sizeClientFactory =
          () => FakeHeadClient((_) async => throw Exception('x'));
      svc.prefetchInstallerSize(info);
      await svc.fetchInstallerSize(info);
      expect(svc.cachedInstallerSize(info), isNull);
      // Failure is not cached: a later success is picked up.
      svc.sizeClientFactory = () => FakeHeadClient((_) async => 99);
      expect(await svc.fetchInstallerSize(info), 99);
    });

    test('manifest size short-circuits: no HEAD', () async {
      svc.sizeClientFactory = () => throw StateError('no HTTP expected');
      final withSize = UpdateInfo(
        latestVersion: '1.0.171',
        currentVersion: '1.0.170',
        downloadUrl: info.downloadUrl,
        releasedAt: DateTime(2026, 11, 8),
        sizeBytes: 555,
      );
      svc.prefetchInstallerSize(withSize);
      expect(await svc.fetchInstallerSize(withSize), 555);
      expect(svc.cachedInstallerSize(withSize), 555);
    });
  });

  group('skip is session-only', () {
    final svc = UpdateService.instance;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      svc.resetSkipped();
    });

    test('exact version skipped, newer not, restart clears, prefs untouched',
        () async {
      svc.skipVersion('1.0.171');
      expect(svc.isVersionSkipped('1.0.171'), isTrue);
      expect(svc.isVersionSkipped('1.0.172'), isFalse);
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      svc.resetSkipped();
      expect(svc.isVersionSkipped('1.0.171'), isFalse);
    });
  });

  group('isNewerVersion', () {
    test('numeric comparison, not string comparison', () {
      expect(isNewerVersion('1.0.45', '1.0.44'), true);
      // String comparison would wrongly say "1.0.9" > "1.0.10" is false-negative
      // in the other direction too — this must be numeric.
      expect(isNewerVersion('1.0.9', '1.0.10'), false);
      expect(isNewerVersion('1.0.10', '1.0.9'), true);
    });

    test('equal versions are not "newer"', () {
      expect(isNewerVersion('1.0.44', '1.0.44'), false);
    });

    test('build suffix is ignored and every numeric segment is compared', () {
      expect(isNewerVersion('1.0.168', '1.0.167'), true);
      expect(isNewerVersion('1.0.168+168', '1.0.167'), true);
      expect(isNewerVersion('1.0.167+168', '1.0.167'), false);
      expect(isNewerVersion('1.0.167.1', '1.0.167'), true);
      expect(isNewerVersion('1.0.167', '1.0.167.1'), false);
      expect(isNewerVersion('1.0.167.0', '1.0.167'), false);
    });

    test('malformed version strings return false, never throw', () {
      expect(isNewerVersion('not-a-version', '1.0.44'), false);
      expect(isNewerVersion('1.0.45', 'not-a-version'), false);
      expect(isNewerVersion('', ''), false);
    });
  });

  const goodUrl =
      'https://github.com/rusthype/alochi-monitoring/releases/download/latest/Setup.exe';

  group('isAllowedUpdateUrl (F23 host pin)', () {
    test('only https on github.com', () {
      expect(isAllowedUpdateUrl(goodUrl), isTrue);
      expect(isAllowedUpdateUrl('https://GitHub.com/x/y.exe'), isTrue);
    });
    test('other hosts, lookalikes, http and garbage are refused', () {
      expect(isAllowedUpdateUrl('http://github.com/x.exe'), isFalse);
      expect(isAllowedUpdateUrl('https://evil.example/x.exe'), isFalse);
      expect(
          isAllowedUpdateUrl('https://github.com.evil.example/x.exe'), isFalse);
      expect(
          isAllowedUpdateUrl('https://github.com@evil.example/x.exe'), isFalse);
      expect(isAllowedUpdateUrl('https://api.alochi.org/downloads/x.exe'),
          isFalse);
      expect(isAllowedUpdateUrl('ftp://github.com/x.exe'), isFalse);
      expect(isAllowedUpdateUrl('not a url'), isFalse);
      expect(isAllowedUpdateUrl(''), isFalse);
    });
  });

  test('Linux: downloadAndInstallUpdate opens the release page and succeeds',
      () async {
    var opened = 0;
    UpdateService.instance.openReleasePageOverride = () async => opened++;
    addTearDown(() => UpdateService.instance.openReleasePageOverride = null);
    final r = await UpdateService.instance.downloadAndInstallUpdate(
      const UpdateInfo(
        latestVersion: '9.9.9',
        currentVersion: '1.0.0',
        downloadUrl: 'https://example.invalid/x.tar.gz',
      ),
    );
    expect(r.success, isTrue);
    expect(r.error, isNull);
    expect(opened, 1);
  }, skip: Platform.isLinux ? false : 'Linux-only branch');

  test('manifestUrlFor picks the per-OS manifest', () {
    String name(String u) => u.split('/').last;
    expect(name(UpdateService.manifestUrlFor()), 'latest-windows.json');
    expect(name(UpdateService.manifestUrlFor(isMacOS: true)),
        'latest-macos.json');
    expect(name(UpdateService.manifestUrlFor(isLinux: true)),
        'latest-linux.json');
  });

  group('parseUpdateManifest', () {
    test('pub_date and size are optional display metadata', () {
      final full = parseUpdateManifest({
        'version': '1.0.50',
        'url': goodUrl,
        'pub_date': '2026-11-08T10:30:00Z',
        'size': 39946240,
      }, '1.0.49')!;
      expect(full.releasedAt, DateTime.utc(2026, 11, 8, 10, 30));
      expect(full.sizeBytes, 39946240);

      final bare =
          parseUpdateManifest({'version': '1.0.50', 'url': goodUrl}, '1.0.49')!;
      expect(bare.releasedAt, isNull);
      expect(bare.sizeBytes, isNull);

      final bad = parseUpdateManifest({
        'version': '1.0.50',
        'url': goodUrl,
        'pub_date': 'not a date',
        'size': 'big',
      }, '1.0.49')!;
      expect(bad.releasedAt, isNull);
      expect(bad.sizeBytes, isNull);
    });

    test('old manifest without a hash still parses (sha256 null)', () {
      final info = parseUpdateManifest(
          {'version': '1.0.50', 'pub_date': 'x', 'url': goodUrl}, '1.0.49');
      expect(info, isNotNull);
      expect(info!.sha256, isNull);
      expect(info.downloadUrl, goodUrl);
    });
    test('carries sha256 or installer_sha256 through', () {
      expect(
          parseUpdateManifest(
                  {'version': '1.0.50', 'url': goodUrl, 'sha256': 'AB'},
                  '1.0.49')!
              .sha256,
          'AB');
      expect(
          parseUpdateManifest({
            'version': '1.0.50',
            'url': goodUrl,
            'installer_sha256': 'CD'
          }, '1.0.49')!
              .sha256,
          'CD');
    });
    test('accepted version shapes', () {
      for (final v in ['1.0.168', '1.0.168+168', '1.0.168.2']) {
        expect(parseUpdateManifest({'version': v, 'url': goodUrl}, '1.0.167'),
            isNotNull,
            reason: v);
      }
    });
    test('F6: hostile versions are rejected before any path/script use', () {
      for (final v in [
        r'1.0.1$(calc)',
        r'1.0.200.$(Start-Process calc)',
        r'..\..\x',
        r'1.0.200.\..\..\Startup\x',
        '1.0.168;rm',
        '1.0.168 ',
        '1.0.168\n',
        '1.0.168\n',
        '1.0.168+',
        '1.0.168+a',
        '1.0.168-beta',
        '1.0.168+${'9' * 30}',
        '1.0.${'9' * 40}',
        '1.0.168.1.2.3',
        '',
      ]) {
        expect(parseUpdateManifest({'version': v, 'url': goodUrl}, '1.0.167'),
            isNull,
            reason: v);
      }
    });
    test('disallowed host, not newer or malformed manifests give null', () {
      expect(
          parseUpdateManifest(
              {'version': '1.0.50', 'url': 'https://evil.example/x.exe'},
              '1.0.49'),
          isNull);
      expect(
          parseUpdateManifest({'version': '1.0.49', 'url': goodUrl}, '1.0.49'),
          isNull);
      expect(parseUpdateManifest({'version': 5, 'url': goodUrl}, '1.0.49'),
          isNull);
      expect(parseUpdateManifest([], '1.0.49'), isNull);
    });
  });

  group('downloadVerified (F23 hash + cleanup)', () {
    late Directory tmp;
    late String path;
    var downloads = 0;
    final bytes = utf8.encode('fake installer bytes');
    final goodHex = crypto.sha256.convert(bytes).toString();

    UpdateInfo info({String url = goodUrl, String? sha}) => UpdateInfo(
        latestVersion: '1.0.50',
        currentVersion: '1.0.49',
        downloadUrl: url,
        sha256: sha);

    Future<void> fakeDownload(String url, String savePath,
        {Function(double)? onProgress}) async {
      downloads++;
      await File(savePath).writeAsBytes(bytes);
    }

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('upd_');
      path = '${tmp.path}/Setup.exe';
      downloads = 0;
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('matching hash (upper case) keeps the file', () async {
      await downloadVerified(info(sha: goodHex.toUpperCase()), path,
          download: fakeDownload);
      expect(File(path).existsSync(), isTrue);
    });

    test('sha256: prefix is accepted', () async {
      await downloadVerified(info(sha: 'sha256:$goodHex'), path,
          download: fakeDownload);
      expect(File(path).existsSync(), isTrue);
    });

    test('mismatch deletes the file and refuses', () async {
      await expectLater(
          downloadVerified(info(sha: 'a' * 64), path, download: fakeDownload),
          throwsA(isA<UpdateIntegrityException>()));
      expect(File(path).existsSync(), isFalse);
    });

    test('no hash in the manifest: behaves as before (file kept)', () async {
      await downloadVerified(info(), path, download: fakeDownload);
      expect(File(path).existsSync(), isTrue);
      await downloadVerified(info(sha: '  '), path, download: fakeDownload);
      expect(File(path).existsSync(), isTrue);
    });

    test('malformed hash fails closed before anything is downloaded', () async {
      await expectLater(
          downloadVerified(info(sha: 'zzz'), path, download: fakeDownload),
          throwsA(isA<UpdateIntegrityException>()));
      expect(downloads, 0);
      expect(File(path).existsSync(), isFalse);
    });

    test('disallowed host is refused without downloading', () async {
      await expectLater(
          downloadVerified(info(url: 'https://evil.example/Setup.exe'), path,
              download: fakeDownload),
          throwsA(isA<UpdateIntegrityException>()));
      expect(downloads, 0);
    });

    test('a failed transfer leaves no partial file', () async {
      await expectLater(
          downloadVerified(info(), path,
              download: (url, savePath, {onProgress}) async {
            await File(savePath).writeAsBytes([1, 2, 3]);
            throw const SocketException('dropped');
          }),
          throwsA(isA<SocketException>()));
      expect(File(path).existsSync(), isFalse);
    });
  });

  group('UZ mirror + parallel download', () {
    const name = 'AlochiMonitoring-1.0.174-Update.exe';
    const mirror = 'https://dl.alochi.org/monitoring/$name';

    test('isAllowedMirrorUrl accepts only the exact pinned file', () {
      expect(isAllowedMirrorUrl(mirror, name), isTrue);
      expect(isAllowedMirrorUrl(mirror, 'Other.exe'), isFalse);
      expect(isAllowedMirrorUrl('http://dl.alochi.org/monitoring/$name', name),
          isFalse);
      expect(
          isAllowedMirrorUrl('https://evil.example/monitoring/$name', name),
          isFalse);
      expect(isAllowedMirrorUrl('https://dl.alochi.org/apk/$name', name),
          isFalse);
      expect(
          isAllowedMirrorUrl(
              'https://dl.alochi.org/monitoring/../apk/$name', name),
          isFalse);
      expect(isAllowedMirrorUrl('$mirror?x=1', name), isFalse);
      expect(isAllowedMirrorUrl('https://dl.alochi.org:8443/monitoring/$name',
          name), isFalse);
      expect(isAllowedMirrorUrl('https://a@dl.alochi.org/monitoring/$name',
          name), isFalse);
      expect(isAllowedMirrorUrl(mirror, '../$name'), isFalse);
    });

    test('manifest keeps a valid mirror_url and drops a mismatched one', () {
      Map<String, dynamic> m(String mirrorUrl) => {
            'version': '1.0.174',
            'url':
                'https://github.com/rusthype/alochi-monitoring/releases/download/latest/$name',
            'mirror_url': mirrorUrl,
          };
      expect(parseUpdateManifest(m(mirror), '1.0.173')!.mirrorUrl, mirror);
      expect(
          parseUpdateManifest(
                  m('https://dl.alochi.org/monitoring/Other.exe'), '1.0.173')!
              .mirrorUrl,
          isNull);
      expect(
          parseUpdateManifest({
            'version': '1.0.174',
            'url':
                'https://github.com/rusthype/alochi-monitoring/releases/download/latest/$name',
          }, '1.0.173')!
              .mirrorUrl,
          isNull);
    });

    group('downloadVerified order', () {
      late Directory tmp;
      late String path;
      final bytes = utf8.encode('installer-bytes');
      final hex = crypto.sha256.convert(bytes).toString();
      final urls = <String>[];
      final info = UpdateInfo(
        latestVersion: '1.0.174',
        currentVersion: '1.0.173',
        downloadUrl:
            'https://github.com/rusthype/alochi-monitoring/releases/download/latest/$name',
        sha256: hex,
      );

      setUp(() {
        tmp = Directory.systemTemp.createTempSync('upd_');
        path = '${tmp.path}/Update.exe';
        urls.clear();
      });
      tearDown(() => tmp.deleteSync(recursive: true));

      Future<void> run(Future<void> Function(String url, String savePath) f) =>
          downloadVerified(info, path, mirrorUrl: mirror,
              download: (url, savePath, {onProgress}) {
            urls.add(url);
            return f(url, savePath);
          });

      test('mirror is used first and GitHub is not touched', () async {
        await run((u, p) => File(p).writeAsBytes(bytes));
        expect(urls, [mirror]);
        expect(File(path).existsSync(), isTrue);
      });

      test('mirror error falls back to GitHub', () async {
        await run((u, p) async {
          if (u == mirror) throw const SocketException('down');
          await File(p).writeAsBytes(bytes);
        });
        expect(urls, [mirror, info.downloadUrl]);
        expect(File(path).existsSync(), isTrue);
      });

      test('wrong bytes from the mirror fall back to GitHub', () async {
        await run((u, p) =>
            File(p).writeAsBytes(u == mirror ? [9, 9, 9] : bytes));
        expect(urls, [mirror, info.downloadUrl]);
        expect(File(path).readAsBytesSync(), bytes);
      });

      test('both bad: refused, nothing left on disk', () async {
        await expectLater(run((u, p) => File(p).writeAsBytes([9])),
            throwsA(isA<UpdateIntegrityException>()));
        expect(File(path).existsSync(), isFalse);
      });

      test('a mirror url for another file is ignored', () async {
        await downloadVerified(info, path,
            mirrorUrl: 'https://dl.alochi.org/monitoring/Other.exe',
            download: (url, savePath, {onProgress}) {
          urls.add(url);
          return File(savePath).writeAsBytes(bytes);
        });
        expect(urls, [info.downloadUrl]);
      });
    });

    test('splitRanges covers every byte exactly once', () {
      for (final total in [1, 3, 4, 5, 1000003, 40028848]) {
        final r = splitRanges(total, 4);
        expect(r.length, total < 4 ? total : 4);
        expect(r.first[0], 0);
        expect(r.last[1], total - 1);
        for (var i = 1; i < r.length; i++) {
          expect(r[i][0], r[i - 1][1] + 1);
        }
      }
      expect(splitRanges(0, 4), isEmpty);
    });

    group('4-piece download against a real range server', () {
      late HttpServer server;
      late Directory tmp;
      late Uint8List data;
      var rangeRequests = 0;
      var failFirstPiece = false;

      setUp(() async {
        tmp = Directory.systemTemp.createTempSync('upd_');
        data = Uint8List.fromList(
            List.generate(9 * 1024 * 1024 + 7, (i) => (i * 31 + 7) & 0xff));
        rangeRequests = 0;
        failFirstPiece = false;
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((req) async {
          final h = req.headers.value('range');
          final m = h == null ? null : RegExp(r'bytes=(\d+)-(\d+)').firstMatch(h);
          if (m == null) {
            req.response.add(data);
            await req.response.close();
            return;
          }
          rangeRequests++;
          final a = int.parse(m.group(1)!);
          final b = int.parse(m.group(2)!);
          if (failFirstPiece && a > 0) {
            failFirstPiece = false;
            req.response.statusCode = 503;
            await req.response.close();
            return;
          }
          req.response
            ..statusCode = 206
            ..headers.set('content-range', 'bytes $a-$b/${data.length}')
            ..add(data.sublist(a, b + 1));
          await req.response.close();
        });
      });
      tearDown(() async {
        await server.close(force: true);
        tmp.deleteSync(recursive: true);
      });

      test('file is identical and uses ranges', () async {
        final out = '${tmp.path}/f.bin';
        var last = 0.0;
        await downloadOnceForTest(
            'http://127.0.0.1:${server.port}/f.bin', out,
            onProgress: (p) => last = p);
        expect(File(out).readAsBytesSync(), data);
        expect(rangeRequests, greaterThanOrEqualTo(5)); // probe + 4 pieces
        expect(last, 1.0);
      });

      test('a 503 on one piece is retried and the file still matches',
          () async {
        failFirstPiece = true;
        final out = '${tmp.path}/f.bin';
        await downloadOnceForTest('http://127.0.0.1:${server.port}/f.bin', out);
        expect(File(out).readAsBytesSync(), data);
      });
    });
  });

  test('F5: the macOS curl fallback is https-only, including redirects', () {
    final a = curlFallbackArgs(goodUrl, '/tmp/x.dmg');
    expect(a.sublist(0, 4), ['--proto', '=https', '--proto-redir', '=https']);
    expect(a, containsAll(['-L', '-f', '-o', '/tmp/x.dmg', goodUrl]));
  });

  group('Linux self-update (.deb via pkexec)', () {
    const base =
        'https://github.com/rusthype/alochi-monitoring/releases/download/latest';
    Map<String, dynamic> manifest({Object? debUrl, Object? debHash}) => {
          'version': '1.0.174',
          'url': '$base/alochi-monitoring-linux-x64.tar.gz',
          'sha256': 'a' * 64,
          if (debUrl != null) 'deb_url': debUrl,
          if (debHash != null) 'deb_sha256': debHash,
        };

    test('manifest deb fields are parsed', () {
      final info = parseUpdateManifest(
          manifest(
              debUrl: '$base/alochi-monitoring_1.0.174_amd64.deb',
              debHash: 'b' * 64),
          '1.0.173')!;
      expect(info.debUrl, endsWith('_amd64.deb'));
      expect(info.debSha256, 'b' * 64);
      expect(info.downloadUrl, endsWith('.tar.gz'));
    });

    test('missing, off-host or hash-less deb is ignored (old manifests)', () {
      expect(parseUpdateManifest(manifest(), '1.0.173')!.debUrl, isNull);
      expect(
          parseUpdateManifest(
                  manifest(
                      debUrl: 'https://evil.example/x.deb', debHash: 'b' * 64),
                  '1.0.173')!
              .debUrl,
          isNull);
      expect(
          parseUpdateManifest(manifest(debUrl: '$base/x.deb'), '1.0.173')!
              .debUrl,
          isNull);
    });

    UpdateInfo infoWith({String? deb}) => UpdateInfo(
        latestVersion: '1.0.174',
        currentVersion: '1.0.173',
        downloadUrl: '$base/x.tar.gz',
        debUrl: deb,
        debSha256: deb == null ? null : 'b' * 64);

    test('self-install only for a .deb install with pkexec and a deb', () {
      bool ok({
        bool linux = true,
        String exe = '/opt/alochi-monitoring/alochi_monitoring',
        bool pk = true,
        String? deb = '$base/x.deb',
      }) =>
          linuxSelfInstallPossible(
              isLinux: linux,
              executable: exe,
              hasPkexec: pk,
              info: infoWith(deb: deb));
      expect(ok(), isTrue);
      expect(ok(linux: false), isFalse);
      expect(ok(exe: '/home/u/alochi-monitoring-linux-x64/alochi_monitoring'),
          isFalse);
      expect(ok(pk: false), isFalse);
      expect(ok(deb: null), isFalse);
    });

    test('install command is non-interactive apt-get on the given path', () {
      expect(linuxInstallCommand('/tmp/a.deb'), [
        'env',
        'DEBIAN_FRONTEND=noninteractive',
        'apt-get',
        'install',
        '-y',
        '--allow-downgrades',
        '/tmp/a.deb',
      ]);
    });
  });

  group('runBounded (F23 timeout kills the child)', () {
    test('returns the exit code of a process that finishes', () async {
      final p = _FakeProcess()..finish(0);
      expect(await runBounded(() async => p, const Duration(seconds: 1)), 0);
      expect(p.killed, isFalse);
    });

    test('a process that never exits is killed and reported as -1', () async {
      final p = _FakeProcess();
      final code =
          await runBounded(() async => p, const Duration(milliseconds: 50));
      expect(code, -1);
      expect(p.killed, isTrue);
    });
  });
}

class _FakeProcess implements Process {
  final _exit = Completer<int>();
  bool killed = false;
  void finish(int code) => _exit.complete(code);
  @override
  Future<int> get exitCode => _exit.future;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    return true;
  }

  @override
  int get pid => 1;
  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();
  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();
  @override
  IOSink get stdin => throw UnimplementedError();
}

// lib/core/security/secure_storage_guard.dart
//
// flutter_secure_storage_windows (3.1.x) rewrites its whole DPAPI file on every
// write inside a `while (true)` retry loop that only stops once the write
// succeeds. When the file can never be written (ReadOnly attribute, a denied
// ACL) the Future never completes, the isolate burns ~1.2 CPU-seconds per
// second and prints one debugPrint per loop turn. The UI stays responsive (the
// loop awaits real I/O) but whoever awaits the write waits forever.
//
// This guard keeps that out of the callers:
//  * before a write on Windows the data file is probed for write access and
//    the call is refused up front (the plugin loop is never started);
//  * every call has a deadline; a WRITE that times out switches the plugin off
//    for the rest of the run, so no second spinning loop is ever stacked.
// The thrown [SecureStorageUnavailable] carries a machine reason only - never a
// path, a key or a value - and callers already treat any exception from the
// store as "unavailable" (memory-only proof, file-fallback queue key).
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class SecureStorageUnavailable implements Exception {
  const SecureStorageUnavailable(this.reason);

  /// `read_only` (file/dir refused a write), `timeout`, `disabled` (an earlier
  /// write timed out in this run).
  final String reason;

  @override
  String toString() => 'SecureStorageUnavailable($reason)';
}

class SecureStorageGuard {
  SecureStorageGuard._();

  static const Duration kTimeout = Duration(seconds: 8);

  /// The plugin's data file inside getApplicationSupportDirectory().
  static const String kPluginFileName = 'flutter_secure_storage.dat';

  static bool _disabled = false;

  /// Test seam: how a write is probed. Default = the real Windows probe.
  @visibleForTesting
  static Future<void> Function() probeWritable = _probeWindowsFile;

  @visibleForTesting
  static void resetForTest() {
    _disabled = false;
    probeWritable = _probeWindowsFile;
  }

  static Future<T> read<T>(
    Future<T> Function() op, {
    Duration timeout = kTimeout,
  }) => _run(op, write: false, timeout: timeout);

  /// Writes and deletes (the plugin implements both as a file rewrite).
  static Future<T> write<T>(
    Future<T> Function() op, {
    Duration timeout = kTimeout,
  }) => _run(op, write: true, timeout: timeout);

  static Future<T> _run<T>(
    Future<T> Function() op, {
    required bool write,
    required Duration timeout,
  }) async {
    if (write) {
      if (_disabled) throw const SecureStorageUnavailable('disabled');
      await probeWritable();
    }
    try {
      return await op().timeout(timeout);
    } on TimeoutException {
      if (write) _disabled = true;
      throw const SecureStorageUnavailable('timeout');
    }
  }

  static Future<void> _probeWindowsFile() async {
    if (!Platform.isWindows) return;
    try {
      final dir = await getApplicationSupportDirectory();
      final file = File(p.join(dir.path, kPluginFileName));
      if (await file.exists()) {
        // Append mode: tests write access without truncating the data.
        final raf = await file.open(mode: FileMode.append);
        await raf.close();
      } else {
        await dir.create(recursive: true);
        final probe = File(p.join(dir.path, '.write_probe'));
        await probe.writeAsBytes(const <int>[0], flush: true);
        await probe.delete();
      }
    } on FileSystemException {
      throw const SecureStorageUnavailable('read_only');
    }
  }
}

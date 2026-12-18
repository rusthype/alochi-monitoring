import 'dart:async';

import 'package:alochi_monitoring/core/security/exam_proof_store.dart';
import 'package:alochi_monitoring/core/security/secure_storage_guard.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

ExamProof _proof() => ExamProof(
  proof: 'PROOF-SECRET-39',
  schoolId: 'uuid-39',
  schoolCode: '39',
  validUntil: DateTime.utc(2099),
);

void main() {
  setUp(() {
    SecureStorageGuard.resetForTest();
    SecureStorageGuard.probeWritable = () async {}; // no path_provider here
  });
  tearDown(SecureStorageGuard.resetForTest);

  test(
    'a write that never completes fails with timeout, not forever',
    () async {
      final r = SecureStorageGuard.write(
        () => Completer<void>().future,
        timeout: const Duration(milliseconds: 50),
      );
      await expectLater(
        r,
        throwsA(
          isA<SecureStorageUnavailable>().having(
            (e) => e.reason,
            'reason',
            'timeout',
          ),
        ),
      );
    },
  );

  test(
    'after a write timeout the plugin is not called again (no stacked loops)',
    () async {
      await expectLater(
        SecureStorageGuard.write(
          () => Completer<void>().future,
          timeout: const Duration(milliseconds: 20),
        ),
        throwsA(isA<SecureStorageUnavailable>()),
      );
      var called = false;
      await expectLater(
        SecureStorageGuard.write(() async => called = true),
        throwsA(
          isA<SecureStorageUnavailable>().having(
            (e) => e.reason,
            'reason',
            'disabled',
          ),
        ),
      );
      expect(called, isFalse);
      // reads are still allowed
      expect(await SecureStorageGuard.read(() async => 7), 7);
    },
  );

  test('a read timeout does not disable writes', () async {
    await expectLater(
      SecureStorageGuard.read(
        () => Completer<int>().future,
        timeout: const Duration(milliseconds: 20),
      ),
      throwsA(isA<SecureStorageUnavailable>()),
    );
    expect(await SecureStorageGuard.write(() async => 1), 1);
  });

  test(
    'unwritable file: refused up front, the plugin is never started',
    () async {
      SecureStorageGuard.probeWritable = () async =>
          throw const SecureStorageUnavailable('read_only');
      var started = false;
      await expectLater(
        SecureStorageGuard.write(() async => started = true),
        throwsA(
          isA<SecureStorageUnavailable>().having(
            (e) => e.reason,
            'reason',
            'read_only',
          ),
        ),
      );
      expect(started, isFalse);
    },
  );

  test('exception text carries a reason only (no path, key or value)', () {
    expect(
      const SecureStorageUnavailable('read_only').toString(),
      'SecureStorageUnavailable(read_only)',
    );
  });

  test(
    'ExamProofStore.save returns false within the deadline when storage hangs',
    () async {
      final logs = <String>[];
      final prev = debugPrint;
      debugPrint = (String? m, {int? wrapWidth}) => logs.add(m ?? '');
      addTearDown(() => debugPrint = prev);
      final sw = Stopwatch()..start();
      final fast = _FastHangBackend();
      final s2 = ExamProofStore(backend: fast);
      expect(await s2.save(_proof()), isFalse);
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
      // kept in memory: this run still works
      expect((await s2.current())?.proof, 'PROOF-SECRET-39');
      expect(logs.join('\n'), isNot(contains('PROOF-SECRET-39')));
      expect(logs.join('\n'), contains('SecureStorageUnavailable'));
    },
  );
}

class _FastHangBackend implements ExamProofBackend {
  @override
  Future<String?> read() async => null;
  @override
  Future<void> write(String value) => SecureStorageGuard.write(
    () => Completer<void>().future,
    timeout: const Duration(milliseconds: 100),
  );
  @override
  Future<void> delete() async {}
}

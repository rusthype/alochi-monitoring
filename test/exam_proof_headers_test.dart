// X-Exam-Proof on pings and anonymous results; the queue carries the proof
// WITH the row (so a later code for another school cannot re-sign it) and the
// body never shows the `_exam_proof` carrier key.
import 'dart:convert';
import 'dart:io';

import 'package:alochi_monitoring/core/api/api_client.dart';
import 'package:alochi_monitoring/core/db/offline_queue.dart';
import 'package:alochi_monitoring/core/security/exam_proof_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MemBackend implements ExamProofBackend {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

ExamProof _proof(String proof, String code) => ExamProof(
      proof: proof,
      schoolId: 'uuid-$code',
      schoolCode: code,
      validUntil: DateTime.utc(2099),
    );

class _Seen {
  _Seen(this.path, this.headers, this.body);
  final String path;
  final Map<String, String> headers;
  final Map<String, dynamic> body;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late ExamProofStore store;
  late ExamProofStore saved;
  final seen = <_Seen>[];

  Future<T> online<T>(Future<T> Function() body) => http.runWithClient(
        body,
        () => MockClient((req) async {
          seen.add(_Seen(
              req.url.path,
              req.headers,
              (req.body.isEmpty ? {} : jsonDecode(req.body))
                  as Map<String, dynamic>));
          return http.Response(jsonEncode({'ok': true, 'id': 'r1'}), 200,
              headers: {'content-type': 'application/json'});
        }),
      );

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    saved = ExamProofStore.instance;
    store = ExamProofStore.instance = ExamProofStore(backend: _MemBackend());
    seen.clear();
    tmp = Directory.systemTemp.createTempSync('exam_proof_');
    await OfflineQueue.openAtPath(p.join(tmp.path, 'q.db'));
  });
  tearDown(() async {
    ExamProofStore.instance = saved;
    await OfflineQueue.resetForTest();
    tmp.deleteSync(recursive: true);
  });

  group('ping', () {
    test('proof for the pinged school -> header; no proof -> no header',
        () async {
      await online(
          () => MonitoringApi().sessionPing(sessionId: 's1', schoolCode: '39'));
      expect(seen.single.path, endsWith('/session/ping/'));
      expect(seen.single.headers.containsKey('X-Exam-Proof'), isFalse);

      await store.save(_proof('PROOF-39', '39'));
      seen.clear();
      await online(
          () => MonitoringApi().sessionPing(sessionId: 's1', schoolCode: '39'));
      expect(seen.single.headers['X-Exam-Proof'], 'PROOF-39');
      expect(seen.single.body.containsKey('_exam_proof'), isFalse);
    });

    test('a ping for another school / no school carries no proof', () async {
      await store.save(_proof('PROOF-39', '39'));
      await online(
          () => MonitoringApi().sessionPing(sessionId: 's1', schoolCode: '40'));
      await online(() => MonitoringApi().sessionPing(sessionId: 's1'));
      expect(seen, hasLength(2));
      for (final s in seen) {
        expect(s.headers.containsKey('X-Exam-Proof'), isFalse);
      }
    });
  });

  group('/result/ via the local queue', () {
    Map<String, dynamic> row(String code, {String? proof}) => {
          'name': 'A B',
          'school_code': code,
          'student_id': 's-$code',
          if (proof != null) '_exam_proof': proof,
        };

    test('proof travels in the header; the body never has _exam_proof',
        () async {
      await OfflineQueue.enqueueLocal(row('39', proof: 'PROOF-39'), 't1');
      final n = await online(() => MonitoringApi().flushOfflineQueue());
      expect(n, 1);
      final s = seen.single;
      expect(s.path, endsWith('/result/'));
      expect(s.headers['X-Exam-Proof'], 'PROOF-39');
      expect(s.body.containsKey('_exam_proof'), isFalse);
      expect(s.body['school_code'], '39');
    });

    test('an old row without the key goes out exactly as before', () async {
      await OfflineQueue.enqueueLocal(row('39'), 't1');
      await store.save(_proof('PROOF-39', '39')); // a proof exists NOW...
      await online(() => MonitoringApi().flushOfflineQueue());
      // ...but the old row was not signed when queued: no header is invented.
      expect(seen.single.headers.containsKey('X-Exam-Proof'), isFalse);
      expect(seen.single.body.keys, containsAll(['name', 'school_code']));
    });

    test('a later proof of another school does not re-sign an older row',
        () async {
      await OfflineQueue.enqueueLocal(row('39', proof: 'PROOF-39'), 't1');
      await store.save(_proof('PROOF-40', '40')); // proctor moved on
      await OfflineQueue.enqueueLocal(row('40', proof: 'PROOF-40'), 't2');
      await online(() => MonitoringApi().flushOfflineQueue());
      expect(seen, hasLength(2));
      final byCode = {for (final s in seen) s.body['school_code']: s};
      expect(byCode['39']!.headers['X-Exam-Proof'], 'PROOF-39');
      expect(byCode['40']!.headers['X-Exam-Proof'], 'PROOF-40');
    });

    test('an expired-but-queued row still sends its own proof', () async {
      final expired = ExamProof(
          proof: 'PROOF-OLD',
          schoolId: 'uuid-39',
          schoolCode: '39',
          validUntil: DateTime.utc(2020));
      await store.save(expired);
      await OfflineQueue.enqueueLocal(row('39', proof: 'PROOF-OLD'), 't1');
      await online(() => MonitoringApi().flushOfflineQueue());
      expect(seen.single.headers['X-Exam-Proof'], 'PROOF-OLD');
    });

    test('the row is stored with the proof inside the encrypted payload',
        () async {
      await OfflineQueue.enqueueLocal(row('39', proof: 'PROOF-39'), 't1');
      final d = await OfflineQueue.db;
      final raw = (await d.query('local_queue')).single['payload'] as String;
      expect(raw, isNot(contains('PROOF-39')));
    });
  });
}

import 'dart:convert';

import 'package:alochi_monitoring/core/security/exam_proof_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemBackend implements ExamProofBackend {
  String? value;
  bool failWrites = false;
  bool failReads = false;
  int reads = 0;

  @override
  Future<String?> read() async {
    reads++;
    if (failReads) throw StateError('boom');
    return value;
  }

  @override
  Future<void> write(String v) async {
    if (failWrites) throw StateError('boom');
    value = v;
  }

  @override
  Future<void> delete() async => value = null;
}

ExamProof _proof({
  String proof = 'PROOF-39',
  String schoolId = 'uuid-39',
  String schoolCode = '39',
  DateTime? until,
}) =>
    ExamProof(
      proof: proof,
      schoolId: schoolId,
      schoolCode: schoolCode,
      validUntil: until ?? DateTime.utc(2026, 12, 20, 12),
    );

void main() {
  late _MemBackend mem;
  late DateTime now;
  ExamProofStore store() => ExamProofStore(backend: mem, clock: () => now);

  setUp(() {
    mem = _MemBackend();
    now = DateTime.utc(2026, 12, 20, 9);
  });

  test('save then load in a NEW store (restart) returns the same proof',
      () async {
    expect(await store().save(_proof()), isTrue);
    final back = await store().current();
    expect(back?.proof, 'PROOF-39');
    expect(back?.schoolId, 'uuid-39');
    expect(back?.schoolCode, '39');
    expect(back?.validUntil, DateTime.utc(2026, 12, 20, 12));
  });

  test('the 8-char code is not part of what is persisted', () async {
    await store().save(_proof());
    final keys = (jsonDecode(mem.value!) as Map).keys.toSet();
    expect(keys, {'proof', 'school_id', 'school_code', 'valid_until'});
  });

  test('validFor: same school and not expired; matches by id, else by code',
      () async {
    final s = store();
    await s.save(_proof());
    expect(await s.validFor(schoolId: 'uuid-39', schoolCode: '39'), isNotNull);
    expect(await s.validFor(schoolCode: '39'), isNotNull); // old backend: no id
    expect(await s.validFor(schoolId: 'uuid-40', schoolCode: '39'), isNull,
        reason: 'same number in another district is another school');
    expect(await s.validFor(schoolCode: '40'), isNull);
    expect(await s.validFor(), isNull);
  });

  test('validFor is null once valid_until has passed', () async {
    final s = store();
    await s.save(_proof());
    now = DateTime.utc(2026, 12, 20, 12, 0, 1);
    expect(await s.validFor(schoolId: 'uuid-39', schoolCode: '39'), isNull);
  });

  test('proofForSchoolCode keeps working a grace after expiry, then stops',
      () async {
    final s = store();
    await s.save(_proof());
    now = DateTime.utc(2026, 12, 20, 13); // 1h past valid_until
    expect(await s.proofForSchoolCode('39'), 'PROOF-39');
    now = DateTime.utc(2026, 12, 20, 14, 0, 1); // past grace
    expect(await s.proofForSchoolCode('39'), isNull);
    expect(await s.proofForSchoolCode('40'), isNull);
    expect(await s.proofForSchoolCode(''), isNull);
  });

  test('a second save replaces the first (one school at a time)', () async {
    final s = store();
    await s.save(_proof());
    await s
        .save(_proof(proof: 'PROOF-40', schoolId: 'uuid-40', schoolCode: '40'));
    expect(await s.proofForSchoolCode('39'), isNull);
    expect(await s.proofForSchoolCode('40'), 'PROOF-40');
  });

  test('clear removes memory and storage', () async {
    final s = store();
    await s.save(_proof());
    await s.clear();
    expect(await s.current(), isNull);
    expect(mem.value, isNull);
    expect(await store().current(), isNull);
  });

  test('a write failure keeps the proof for this run and reports false',
      () async {
    mem.failWrites = true;
    final s = store();
    expect(await s.save(_proof()), isFalse);
    expect(await s.proofForSchoolCode('39'), 'PROOF-39');
    expect(await store().current(), isNull); // not persisted
  });

  test('unreadable / garbage storage reads as "no proof", never throws',
      () async {
    mem.value = 'not json {{{';
    expect(await store().current(), isNull);
    mem.value = '{"proof":"","valid_until":"x"}';
    expect(await store().current(), isNull);
    mem.failReads = true;
    expect(await store().current(), isNull);
  });

  test('current() reads storage once', () async {
    await store().save(_proof());
    final s = store();
    await s.current();
    await s.current();
    await s.validFor(schoolCode: '39');
    expect(mem.reads, 1);
  });

  test('tryParse: redeem answer without proof / valid_until is unusable', () {
    expect(ExamProof.tryParse({'school_id': 'x'}), isNull);
    expect(ExamProof.tryParse({'proof': 'p', 'valid_until': 'junk'}), isNull);
    expect(ExamProof.tryParse('nope'), isNull);
    final ok = ExamProof.tryParse({
      'proof': 'p',
      'school_id': 7, // untrusted shape: stringified
      'school_code': '39',
      'valid_until': '2026-12-20T12:00:00+05:00',
    });
    expect(ok?.schoolId, '7');
    expect(ok?.validUntil, DateTime.utc(2026, 12, 20, 7));
  });
}

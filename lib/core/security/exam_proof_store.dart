// lib/core/security/exam_proof_store.dart
//
// "Test oynasi kodi" (exam-window code) proof. A proctor types the 8-char code
// once; the server swaps it for a signed proof of the school, which is kept in
// the OS protected store (Windows DPAPI via flutter_secure_storage) and sent as
// `X-Exam-Proof` on pings and anonymous results so the server knows which
// school's kiosk a result came from.
//
// The code itself is never stored. Neither the proof nor the code is ever
// logged / put in an error message (debugPrint below prints only the error
// TYPE).
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../services/server_clock.dart';
import 'secure_storage_guard.dart';

/// Where a queued / pinging result may still use a proof after `valid_until`:
/// a test started inside the window may finish a little after it, and the
/// server does not check expiry on /result/ and /session/ping/ anyway.
/// Request header carrying the proof, and the queue-payload key that carries it
/// until the row is sent (then it is moved to the header, never to the body).
const String kExamProofHeader = 'X-Exam-Proof';
const String kExamProofPayloadKey = '_exam_proof';

const Duration kExamProofGrace = Duration(hours: 2);

class ExamProof {
  const ExamProof({
    required this.proof,
    required this.schoolId,
    required this.schoolCode,
    required this.validUntil,
  });

  final String proof;
  final String schoolId;
  final String schoolCode;
  final DateTime validUntil;

  /// Null when the redeem answer is not usable (no proof / no valid_until).
  static ExamProof? tryParse(Object? json) {
    if (json is! Map) return null;
    final proof = json['proof']?.toString() ?? '';
    final until = DateTime.tryParse(json['valid_until']?.toString() ?? '');
    if (proof.isEmpty || until == null) return null;
    return ExamProof(
      proof: proof,
      schoolId: json['school_id']?.toString() ?? '',
      schoolCode: json['school_code']?.toString() ?? '',
      validUntil: until.toUtc(),
    );
  }

  Map<String, dynamic> toJson() => {
        'proof': proof,
        'school_id': schoolId,
        'school_code': schoolCode,
        'valid_until': validUntil.toIso8601String(),
      };

  /// Same school: by id when both sides know it (School.number is only unique
  /// per district), else by code.
  bool matches({String schoolId = '', String schoolCode = ''}) {
    if (schoolId.isNotEmpty && this.schoolId.isNotEmpty) {
      return schoolId == this.schoolId;
    }
    return schoolCode.isNotEmpty && schoolCode == this.schoolCode;
  }
}

/// Raw string storage; the real one is the OS protected store, tests pass a map.
abstract class ExamProofBackend {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> delete();
}

class SecureExamProofBackend implements ExamProofBackend {
  const SecureExamProofBackend();
  static const _storage = FlutterSecureStorage(
    wOptions: WindowsOptions(useBackwardCompatibility: false),
  );
  static const _key = 'exam_proof_v1';

  // Guarded: a read-only data file makes the plugin retry its write forever.
  @override
  Future<String?> read() =>
      SecureStorageGuard.read(() => _storage.read(key: _key));
  @override
  Future<void> write(String value) =>
      SecureStorageGuard.write(() => _storage.write(key: _key, value: value));
  @override
  Future<void> delete() =>
      SecureStorageGuard.write(() => _storage.delete(key: _key));
}

class ExamProofStore {
  ExamProofStore({ExamProofBackend? backend, DateTime Function()? clock})
      : _backend = backend ?? const SecureExamProofBackend(),
        _clock = clock ?? ServerClock.now;

  static ExamProofStore instance = ExamProofStore();

  final ExamProofBackend _backend;
  final DateTime Function() _clock;
  ExamProof? _cached;
  bool _loaded = false;

  Future<ExamProof?> current() async {
    if (_loaded) return _cached;
    try {
      final raw = await _backend.read();
      if (raw != null && raw.isNotEmpty) {
        _cached = ExamProof.tryParse(jsonDecode(raw));
      }
    } catch (e) {
      // Only the type: a FormatException message would quote the stored text.
      debugPrint('ExamProofStore: read failed (${e.runtimeType})');
    }
    _loaded = true;
    return _cached;
  }

  /// Gate for starting a new test: same school and `valid_until` not passed.
  Future<ExamProof?> validFor(
      {String schoolId = '', String schoolCode = ''}) async {
    final p = await current();
    if (p == null || !p.matches(schoolId: schoolId, schoolCode: schoolCode)) {
      return null;
    }
    return _clock().toUtc().isAfter(p.validUntil) ? null : p;
  }

  /// Proof string to send with a ping / result of [schoolCode] (see
  /// [kExamProofGrace]); null = send no header (old behaviour).
  Future<String?> proofForSchoolCode(String schoolCode) async {
    final p = await current();
    if (p == null || !p.matches(schoolCode: schoolCode)) return null;
    final limit = p.validUntil.add(kExamProofGrace);
    return _clock().toUtc().isAfter(limit) ? null : p.proof;
  }

  /// Kept in memory even when the protected store refuses the write (the
  /// current run still works); returns whether it was persisted.
  Future<bool> save(ExamProof proof) async {
    _cached = proof;
    _loaded = true;
    try {
      await _backend.write(jsonEncode(proof.toJson()));
      return true;
    } catch (e) {
      debugPrint('ExamProofStore: write failed (${e.runtimeType})');
      return false;
    }
  }

  Future<void> clear() async {
    _cached = null;
    _loaded = true;
    try {
      await _backend.delete();
    } catch (e) {
      debugPrint('ExamProofStore: delete failed (${e.runtimeType})');
    }
  }
}

import 'package:alochi_monitoring/core/api/api_client.dart';
import 'dart:async';

import 'package:alochi_monitoring/core/security/exam_proof_store.dart';
import 'package:alochi_monitoring/core/security/secure_storage_guard.dart';
import 'package:alochi_monitoring/features/session/exam_code_screen.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemBackend implements ExamProofBackend {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

ExamProof _proof({String id = 'uuid-39', String code = '39'}) => ExamProof(
    proof: 'PROOF',
    schoolId: id,
    schoolCode: code,
    validUntil: DateTime.utc(2099));

void main() {
  late _MemBackend mem;
  late ExamProofStore store;
  bool? popped;
  String? sentCode;

  Future<void> boot(
      WidgetTester tester, Future<ExamProof?> Function(String) redeem,
      {ExamProofBackend? backend}) async {
    popped = null;
    sentCode = null;
    mem = _MemBackend();
    store = ExamProofStore(backend: backend ?? mem);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('uz'),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => popped =
                await Navigator.of(context).push<bool>(MaterialPageRoute(
              builder: (_) => ExamCodeScreen(
                schoolId: 'uuid-39',
                schoolCode: '39',
                schoolLabel: '39-maktab',
                store: store,
                redeem: (c) {
                  sentCode = c;
                  return redeem(c);
                },
              ),
            )),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> submit(WidgetTester tester, String typed) async {
    await tester.enterText(find.byKey(const Key('examCodeField')), typed);
    await tester.pump();
    await tester.tap(find.byKey(const Key('examCodeConfirm')));
    await tester.pumpAndSettle();
  }

  String errText(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('examCodeError'))).data!;

  testWidgets('input is upper-cased, dashes/spaces dropped, 8 chars max',
      (tester) async {
    await boot(tester, (_) async => null);
    await tester.enterText(
        find.byKey(const Key('examCodeField')), 'abcd-23 45zz');
    await tester.pump();
    expect(find.text('ABCD2345'), findsOneWidget);
  });

  String format(String typed) => const ExamCodeFormatter()
      .formatEditUpdate(TextEditingValue.empty, TextEditingValue(text: typed))
      .text;

  test('Cyrillic layout: every code character can be typed, both cases', () {
    // backend CODE_ALPHABET (apps/monitoring/services/exam_proof.py) and the
    // ЙЦУКЕН key carrying each of its characters
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    const keys = 'ФИСВУАПРОЛДЬТЗЙКЫЕГМЦЧНЯ23456789';
    for (var i = 0; i < alphabet.length; i++) {
      expect(format(keys[i]), alphabet[i], reason: keys[i]);
      expect(format(keys[i].toLowerCase()), alphabet[i], reason: keys[i]);
    }
  });

  test('Uzbek Cyrillic keys and non-letter keys', () {
    expect(format('қўҚЎ'), 'SOSO');
    expect(format('хъжэбюёғҳ.,-'), '');
  });

  testWidgets('the error disappears as soon as the code is edited',
      (tester) async {
    await boot(tester, (_) async => throw const ApiException(400, 'x'));
    await submit(tester, 'ABCD2345');
    final field = find.byKey(const Key('examCodeField'));
    final error = find.byKey(const Key('examCodeError'));
    final ctrl = tester.widget<TextField>(field).controller!;
    // a caret/selection move (what a refocus does) is not an edit
    ctrl.selection = const TextSelection(baseOffset: 0, extentOffset: 8);
    await tester.pump();
    expect(error, findsOneWidget);
    await tester.enterText(field, 'W');
    await tester.pump();
    expect(error, findsNothing);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
  });

  testWidgets('confirm is disabled until 8 characters', (tester) async {
    await boot(tester, (_) async => _proof());
    await tester.enterText(find.byKey(const Key('examCodeField')), 'ABC');
    await tester.pump();
    final btn =
        tester.widget<FilledButton>(find.byKey(const Key('examCodeConfirm')));
    expect(btn.onPressed, isNull);
  });

  testWidgets('good code: proof saved, screen pops true, code not stored',
      (tester) async {
    await boot(tester, (_) async => _proof());
    await submit(tester, 'abcd-2345');
    expect(sentCode, 'ABCD2345');
    expect(popped, isTrue);
    expect((await store.current())?.proof, 'PROOF');
    expect(mem.value, isNot(contains('ABCD2345')));
  });

  testWidgets('400 -> one wrong-or-expired text, nothing saved',
      (tester) async {
    await boot(tester, (_) async => throw const ApiException(400, 'x'));
    await submit(tester, 'ABCD2345');
    final l10n =
        AppLocalizations.of(tester.element(find.byType(ExamCodeScreen)))!;
    expect(errText(tester), l10n.examCodeInvalid);
    expect(popped, isNull);
    expect(mem.value, isNull);
  });

  testWidgets('429 -> too many attempts text', (tester) async {
    await boot(tester, (_) async => throw const ApiException(429, 'x'));
    await submit(tester, 'ABCD2345');
    final l10n =
        AppLocalizations.of(tester.element(find.byType(ExamCodeScreen)))!;
    expect(errText(tester), l10n.examCodeTooMany);
  });

  testWidgets('no network -> "Internet kerak", can still skip', (tester) async {
    await boot(tester,
        (_) async => throw const ApiException(0, 'x', code: kApiNetwork));
    await submit(tester, 'ABCD2345');
    final l10n =
        AppLocalizations.of(tester.element(find.byType(ExamCodeScreen)))!;
    expect(errText(tester), l10n.examCodeNeedsInternet);
    await tester.tap(find.byKey(const Key('examCodeLater')));
    await tester.pumpAndSettle();
    expect(popped, isTrue);
    expect(mem.value, isNull);
  });

  testWidgets('another school\'s code is refused and NOT stored',
      (tester) async {
    await boot(tester, (_) async => _proof(id: 'uuid-40', code: '40'));
    await submit(tester, 'ABCD2345');
    final l10n =
        AppLocalizations.of(tester.element(find.byType(ExamCodeScreen)))!;
    expect(errText(tester), l10n.examCodeOtherSchool);
    expect(popped, isNull);
    expect(mem.value, isNull);
    expect(await store.current(), isNull);
  });

  testWidgets('"Keyinroq" continues without a proof', (tester) async {
    await boot(tester, (_) async => _proof());
    await tester.tap(find.byKey(const Key('examCodeLater')));
    await tester.pumpAndSettle();
    expect(popped, isTrue);
    expect(sentCode, isNull);
    expect(mem.value, isNull);
  });

  testWidgets(
      'after a failed attempt the field keeps the focus and takes the next code',
      (tester) async {
    // a real request takes time: the field is disabled (and unfocused) meanwhile
    await boot(tester, (_) async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      throw const ApiException(400, 'x');
    });
    await submit(tester, 'ABCD2345');
    final field = find.byKey(const Key('examCodeField'));
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue,
        reason: 'no extra click needed after an error');
    await tester.enterText(field, 'wxyz-9876');
    await tester.pump();
    expect(find.text('WXYZ9876'), findsOneWidget);
  });

  testWidgets(
      'storage that never answers: the screen continues within the deadline, proof kept for this run',
      (tester) async {
    SecureStorageGuard.resetForTest();
    SecureStorageGuard.probeWritable = () async {};
    addTearDown(SecureStorageGuard.resetForTest);
    await boot(tester, (_) async => _proof(), backend: _HangingStore());
    await tester.enterText(find.byKey(const Key('examCodeField')), 'ABCD2345');
    await tester.pump();
    await tester.tap(find.byKey(const Key('examCodeConfirm')));
    await tester.pump(const Duration(seconds: 3));
    expect(popped, isNull, reason: 'still within the storage deadline');
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pump(const Duration(seconds: 6)); // > 8 s guard deadline
    await tester.pumpAndSettle();
    expect(popped, isTrue, reason: 'bounded wait, then the app carries on');
    expect((await store.current())?.proof, 'PROOF');
  });
}

class _HangingStore implements ExamProofBackend {
  @override
  Future<String?> read() async => null;
  @override
  Future<void> write(String v) =>
      SecureStorageGuard.write(() => Completer<void>().future);
  @override
  Future<void> delete() async {}
}

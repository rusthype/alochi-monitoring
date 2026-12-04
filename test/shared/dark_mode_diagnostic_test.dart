// Second dark-mode wave: the diagnostic flow between the (already dark) school
// picker and finish screen, plus the defects found by rendering it.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:alochi_monitoring/core/api/api_client.dart';
import 'package:alochi_monitoring/core/cache/test_image_store.dart';
import 'package:alochi_monitoring/core/locale/locale_provider.dart';
import 'package:alochi_monitoring/core/models/models.dart';
import 'package:alochi_monitoring/features/diagnostic/screens/diagnostic_finished_screen.dart';
import 'package:alochi_monitoring/features/diagnostic/screens/diagnostic_history_screen.dart';
import 'package:alochi_monitoring/features/diagnostic/screens/diagnostic_session_setup_screen.dart';
import 'package:alochi_monitoring/features/diagnostic/widgets/diagnostic_question_card.dart';
import 'package:alochi_monitoring/features/diagnostic/widgets/diagnostic_tactile_option_card.dart';
import 'package:alochi_monitoring/features/session/student_results_screen.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import 'package:alochi_monitoring/shared/theme/app_palette.dart';
import 'package:alochi_monitoring/shared/theme/app_theme.dart';
import 'package:alochi_monitoring/shared/widgets/app_network_image.dart';
import 'package:alochi_monitoring/shared/widgets/student_kpi_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _app(Widget home, {Brightness brightness = Brightness.dark}) =>
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      locale: const Locale('uz'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    );

void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

class _ProfileApi extends MonitoringApi {
  @override
  Future<Map<String, dynamic>?> fetchMyProfile(
          {required String authToken}) async =>
      {
        'stats': {'tests_completed': 3, 'average_score': 60},
        'recent_results': [
          for (final day in [3, 9, 14])
            {
              'id': '$day',
              'title': 'T$day',
              'subject': 'math',
              'score': 50 + day,
              'submitted_at': DateTime.utc(2026, 10, day, 12).toIso8601String(),
            }
        ],
      };
}

void main() {
  testWidgets('dark theme: text and outlined buttons are not indigo',
      (t) async {
    final theme = AppTheme.darkTheme;
    for (final style in [
      theme.textButtonTheme.style!,
      theme.outlinedButtonTheme.style!,
    ]) {
      expect(style.foregroundColor!.resolve({}), AppColors.darkLink);
    }
  });

  testWidgets('diagnostic PIN screen is dark', (t) async {
    await t.pumpWidget(_app(const DiagnosticSessionSetupScreen(
        schoolId: '1', schoolName: 'M', schoolCode: '1', expectedPin: '11')));
    t.takeException(); // the square test font overflows the 480px card rows
    final context = t.element(find.byType(DiagnosticSessionSetupScreen));
    expect(t.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
        context.pal.pageBg);
  });

  testWidgets('diagnostic question and option cards are dark', (t) async {
    await t.pumpWidget(_app(Scaffold(
      body: Column(children: [
        DiagnosticQuestionCard(
          position: 1,
          questionText: 'Savol',
          imageUrl: '',
          svgVisual: '',
          flagged: false,
          onToggleFlag: () {},
        ),
        DiagnosticTactileOptionCard(
            label: 'A', text: 'Javob', selected: false, onTap: () {}),
      ]),
    )));
    final pal = t.element(find.byType(Scaffold)).pal;
    final card = t.widget<Container>(find
        .descendant(
            of: find.byType(DiagnosticQuestionCard),
            matching: find.byType(Container))
        .first);
    expect((card.decoration! as BoxDecoration).color, pal.surface);
    final option = t.widget<AnimatedContainer>(find.byType(AnimatedContainer));
    expect((option.decoration! as BoxDecoration).color, pal.surface);
  });

  testWidgets('finish screen: the return button label stays on one line',
      (t) async {
    _size(t, 1280, 720);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await t.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: _app(const DiagnosticFinishedScreen(studentName: 'Ali')),
    ));
    await t.pump(const Duration(seconds: 2));
    final l10n = AppLocalizations.of(t.element(find.byType(Scaffold)))!;
    final label = find.text(l10n.backToKioskBtn);
    final one = t.widget<Text>(label);
    final paragraph = t.getSize(label);
    expect(paragraph.height, lessThan(30), reason: '${one.data} wrapped');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('history: filter chips are never cut off in the 760px hub',
      (t) async {
    _size(t, 760, 700);
    await t.pumpWidget(_app(Scaffold(
      body: DiagnosticHistoryScreen(
        getAllOverride: () async => [
          {'student_name': 'Ali', 'status': 'pending', 'date_taken': 1000},
        ],
      ),
    )));
    await t.pumpAndSettle();
    final l10n = AppLocalizations.of(t.element(find.byType(Scaffold)))!;
    final chip = find.text(l10n.diagnosticHistoryFilterPending);
    final viewport = find
        .ancestor(of: chip, matching: find.byType(SingleChildScrollView))
        .first;
    expect(t.getRect(chip).right, lessThan(t.getRect(viewport).right));
  });

  testWidgets('results chart prints each date once', (t) async {
    _size(t, 2600, 900); // room for the wide square test font
    final saved = api;
    addTearDown(() => api = saved);
    api = _ProfileApi();
    await t.pumpWidget(_app(const Scaffold(
        body: StudentResultsScreen(
            session: StudentSession(
                token: 't',
                studentId: '1',
                studentName: 'Ali',
                variant: 1,
                grade: 5)))));
    await t.pumpAndSettle();
    for (final label in ['03.10', '09.10', '14.10']) {
      expect(find.text(label), findsOneWidget);
    }
  });

  testWidgets('KPI icon tile is not a pastel disc on dark', (t) async {
    const pastel = Color(0xFFE8F5E9);
    await t.pumpWidget(_app(const Scaffold(
        body: KpiTile(
            icon: Icons.star,
            iconColor: Color(0xFF2E7D32),
            iconBg: pastel,
            label: 'l',
            value: '1'))));
    final disc = t.widget<Container>(find
        .ancestor(of: find.byIcon(Icons.star), matching: find.byType(Container))
        .first);
    expect((disc.decoration! as BoxDecoration).color, isNot(pastel));
  });

  for (final brightness in Brightness.values) {
    testWidgets(
        '${brightness.name}: question image paper and zoom badge '
        '(badge only once the picture loaded)', (t) async {
      final dir = Directory.systemTemp.createTempSync('paper_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      messenger.setMockMethodCallHandler(channel, (_) async => dir.path);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final url = MonitoringApi.fixImageUrl('https://api.alochi.org/m/l.png');
      late TestImageStore store;
      await t.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawLine(
            Offset.zero, const Offset(60, 40), Paint()..color = Colors.black);
        final image = await recorder.endRecording().toImage(60, 40);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        store = TestImageStore(
            root: Directory('${dir.path}/imgs'),
            client: MockClient((_) async =>
                http.Response.bytes(png!.buffer.asUint8List(), 200)));
        TestImageStore.instanceForTest = store;
        await store.init();
        await store.fetch(url);
      });
      addTearDown(() => TestImageStore.instanceForTest = TestImageStore());

      await t.pumpWidget(_app(
          Scaffold(body: AppNetworkImage(url: url, height: 80, showZoom: true)),
          brightness: brightness));
      expect(find.byIcon(Icons.zoom_in), findsNothing); // not decoded yet
      for (var i = 0;
          i < 30 && find.byIcon(Icons.zoom_in).evaluate().isEmpty;
          i++) {
        await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await t.pump();
      }
      expect(find.byIcon(Icons.zoom_in), findsOneWidget);
      final image = t.widget<Image>(find.byType(Image));
      expect(image.color, brightness == Brightness.dark ? Colors.white : null);
      expect(image.colorBlendMode, BlendMode.dstOver);
    });
  }
}

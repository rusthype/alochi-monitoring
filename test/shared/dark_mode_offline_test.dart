// Third dark-mode wave: offline / LAN surfaces, the student cabinet, and the
// layout / emoji / avatar defects found by rendering them.
import 'dart:io';

import 'package:alochi_monitoring/core/api/api_client.dart';
import 'package:alochi_monitoring/core/models/models.dart';
import 'package:alochi_monitoring/core/services/test_catalog_service.dart';
import 'package:alochi_monitoring/features/diagnostic/widgets/diagnostic_widgets.dart';
import 'package:alochi_monitoring/features/offline/lan_connect_dialog.dart';
import 'package:alochi_monitoring/features/offline/offline_control_center_dialog.dart';
import 'package:alochi_monitoring/features/offline/offline_saved_screen.dart';
import 'package:alochi_monitoring/features/offline/teacher_lan_monitoring_screen.dart';
import 'package:alochi_monitoring/features/session/session_providers.dart';
import 'package:alochi_monitoring/features/session/session_setup_screen.dart';
import 'package:alochi_monitoring/features/session/student_messages_screen.dart';
import 'package:alochi_monitoring/features/session/student_results_screen.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import 'package:alochi_monitoring/shared/theme/app_palette.dart';
import 'package:alochi_monitoring/shared/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

Widget _app(Widget home, {bool dark = true, String lang = 'uz'}) => MaterialApp(
      theme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light),
      locale: Locale(lang),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    );

void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

const _session =
    StudentSession(token: 't', studentId: '1', studentName: 'Valiyev Ali');

class _Api extends MonitoringApi {
  @override
  Future<Map<String, dynamic>?> fetchMyProfile(
          {required String authToken}) async =>
      {
        'stats': {'tests_completed': 1, 'average_score': 64},
        'recent_results': [
          {'id': '1', 'title': 'T', 'subject': 'math', 'score': 64}
        ],
      };

  @override
  Future<List<Map<String, dynamic>>> fetchMessages(
          {required String authToken}) async =>
      const [];
}

Future<void> _pumpPin(WidgetTester t, {required bool dark}) async {
  _size(t, 1280, 720);
  final router = GoRouter(routes: [
    GoRoute(
        path: '/', builder: (_, __) => const SessionSetupScreen(testKey: 't1')),
  ]);
  await t.pumpWidget(ProviderScope(
    overrides: [
      selectedCatalogEntryProvider.overrideWith((ref) => const CatalogEntry(
            testKey: 't1',
            title: 'Monitoring',
            grade: 5,
            version: 1,
            status: CatalogStatus.notDownloaded,
            schoolButtons: [
              SchoolButton(
                  pin: '',
                  label: '2-maktab',
                  schoolCode: '2',
                  schoolId: 'u2',
                  randomVariant: false),
            ],
          )),
    ],
    child: MaterialApp.router(
      routerConfig: router,
      theme: AppTheme.theme,
      darkTheme: AppTheme.darkTheme,
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      locale: const Locale('ru'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
    ),
  ));
  await t.pump();
  await t.pump(const Duration(milliseconds: 100));
}

void main() {
  test('dark theme: filled buttons use white ink, not black on indigo', () {
    expect(AppTheme.darkTheme.colorScheme.onPrimary, Colors.white);
  });

  testWidgets('offline saved screen and LAN monitor are dark', (t) async {
    for (final screen in [
      OfflineSavedScreen(firstName: 'A', lastName: 'B', onNext: () {}),
      const TeacherLanMonitoringScreen(),
    ]) {
      await t.pumpWidget(_app(screen));
      final pal = t.element(find.byType(Scaffold)).pal;
      expect(t.widget<Scaffold>(find.byType(Scaffold)).backgroundColor, pal.bg);
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('offline center and LAN connect dialogs are dark', (t) async {
    _size(t, 900, 900);
    for (final dialog in [
      const OfflineControlCenterDialog(),
      const LanConnectDialog(),
    ]) {
      await t.pumpWidget(_app(Scaffold(body: dialog)));
      final pal = t.element(find.byType(Dialog)).pal;
      expect(t.widget<Dialog>(find.byType(Dialog)).backgroundColor,
          pal.surface);
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('PIN card keeps its height on a wrong PIN and keeps a 44px link',
      (t) async {
    await _pumpPin(t, dark: false);
    final l10n =
        AppLocalizations.of(t.element(find.byType(SessionSetupScreen)))!;
    final card = find
        .ancestor(
            of: find.byType(TextField), matching: find.byType(DecoratedBox))
        .at(1);
    final before = t.getSize(card).height;
    expect(
        t
            .getSize(find.widgetWithText(TextButton, l10n.otherSchoolBtn))
            .height,
        greaterThanOrEqualTo(44));
    await t.enterText(find.byType(TextField), '99');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(find.text(l10n.incorrectPin), findsOneWidget);
    expect(t.getSize(card).height, before);
  });

  testWidgets('PIN placeholder: stronger on dark, unchanged in light',
      (t) async {
    for (final (dark, alpha) in [(true, 0.75), (false, 0.4)]) {
      await _pumpPin(t, dark: dark);
      final hint = t
          .widget<TextField>(find.byType(TextField))
          .decoration!
          .hintStyle!
          .color!;
      expect(hint.a, closeTo(alpha, 0.01));
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('sort dropdowns stay compact; result buttons stay in the card',
      (t) async {
    _size(t, 1280, 900);
    final saved = api;
    addTearDown(() => api = saved);
    api = _Api();
    for (final screen in [
      const StudentResultsScreen(session: _session),
      const StudentMessagesScreen(session: _session),
    ]) {
      await t.pumpWidget(
          _app(Scaffold(body: screen), dark: false, lang: 'ru'));
      await t.pump();
      await t.pump();
      t.takeException(); // the square test font overflows unrelated rows
      final box = find
          .ancestor(
              of: find.byWidgetPredicate((w) => w is DropdownButton),
              matching: find.byType(Container))
          .first;
      expect(t.getSize(box).width, lessThan(500));
      if (screen is StudentResultsScreen) {
        final l10n =
            AppLocalizations.of(t.element(find.byType(StudentResultsScreen)))!;
        final button = find.widgetWithText(
            OutlinedButton, l10n.downloadPdfButton);
        final card =
            find.ancestor(of: button, matching: find.byType(Column)).first;
        expect(t.getRect(button).right,
            lessThanOrEqualTo(t.getRect(card).right + 0.5));
      }
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('student cards show a person icon, never initials', (t) async {
    await t.pumpWidget(_app(Scaffold(
        body: DiagnosticStudentCard(
            name: 'Aliyev Ali', isSelected: false, onTap: () {}))));
    expect(find.byIcon(Icons.person_rounded), findsOneWidget);
    expect(find.text('A'), findsNothing);
  });

  test('no emoji in UI sources or translations', () {
    final emoji = RegExp(r'[\u{1F300}-\u{1FAFF}\u{270F}]', unicode: true);
    final bad = [
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File &&
            (f.path.endsWith('.dart') || f.path.endsWith('.arb')) &&
            emoji.hasMatch(f.readAsStringSync()))
          f.path,
    ];
    expect(bad, isEmpty);
  });
}

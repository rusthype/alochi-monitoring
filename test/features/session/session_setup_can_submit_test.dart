// SessionSetupScreen: the confirm button follows the real PIN length (school
// code "2" expects the 2-digit PIN "22", not 4 digits), and the screen follows
// the dark theme (no light page / filled dark input box).
import 'package:alochi_monitoring/core/services/test_catalog_service.dart';
import 'package:alochi_monitoring/features/session/session_providers.dart';
import 'package:alochi_monitoring/features/session/session_setup_screen.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import 'package:alochi_monitoring/shared/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

const _entry = CatalogEntry(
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
      randomVariant: false,
    ),
  ],
);

Future<void> _pump(WidgetTester t, {required bool dark}) async {
  t.view.physicalSize = const Size(1280, 900);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final router = GoRouter(routes: [
    GoRoute(
        path: '/', builder: (_, __) => const SessionSetupScreen(testKey: 't1')),
  ]);
  await t.pumpWidget(ProviderScope(
    overrides: [
      selectedCatalogEntryProvider.overrideWith((ref) => _entry),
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

bool _confirmEnabled(WidgetTester t) {
  final label = AppLocalizations.of(t.element(find.byType(SessionSetupScreen)))!
      .confirmBtn;
  final g = find
      .ancestor(of: find.text(label), matching: find.byType(GestureDetector))
      .first;
  return t.widget<GestureDetector>(g).onTap != null;
}

void main() {
  testWidgets('school code 2: button enables after the 2 PIN digits',
      (t) async {
    await _pump(t, dark: false);
    expect(_confirmEnabled(t), isFalse);
    await t.enterText(find.byType(TextField), '2');
    await t.pump();
    expect(_confirmEnabled(t), isFalse);
    await t.enterText(find.byType(TextField), '22');
    await t.pump();
    expect(_confirmEnabled(t), isTrue);
  });

  testWidgets('dark theme: dark page and unfilled PIN field', (t) async {
    await _pump(t, dark: true);
    final scaffold = t.widget<Scaffold>(find
        .descendant(
            of: find.byType(SessionSetupScreen),
            matching: find.byType(Scaffold))
        .first);
    expect(scaffold.backgroundColor, const Color(0xFF121214));
    expect(t.widget<TextField>(find.byType(TextField)).decoration!.filled,
        isFalse);
  });
}

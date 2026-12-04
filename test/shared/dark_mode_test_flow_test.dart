// Dark-mode regressions found by rendering the test flow: white history cards
// with white names, a white finish screen, invisible skeletons, dark-ink SVG
// diagrams on a dark page.
import 'package:alochi_monitoring/core/engine/question_widgets.dart';
import 'package:alochi_monitoring/core/engine/test_models.dart';
import 'package:alochi_monitoring/core/locale/locale_provider.dart';
import 'package:alochi_monitoring/core/widgets/skeleton.dart';
import 'package:alochi_monitoring/features/diagnostic/screens/diagnostic_finished_screen.dart';
import 'package:alochi_monitoring/features/diagnostic/screens/diagnostic_history_screen.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import 'package:alochi_monitoring/shared/theme/app_palette.dart';
import 'package:alochi_monitoring/shared/widgets/history_card.dart';
import 'package:alochi_monitoring/shared/widgets/button_shape.dart';
import 'package:alochi_monitoring/shared/widgets/pill_chip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _dark(Widget child) => MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      locale: const Locale('uz'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: child,
    );

Color? _boxColor(WidgetTester t, Finder inside) {
  final c = t.widget<Container>(
      find.descendant(of: inside, matching: find.byType(Container)).first);
  return (c.decoration! as BoxDecoration).color;
}

AppPalette _pal(WidgetTester t, Type of) =>
    AppPalette.of(t.element(find.byType(of)));

void main() {
  testWidgets('history card uses the dark surface', (t) async {
    await t.pumpWidget(_dark(const HistoryCard(child: Text('Ali'))));
    expect(_boxColor(t, find.byType(HistoryCard)),
        _pal(t, HistoryCard).surface);
  });

  testWidgets('idle pill chip uses the dark surface', (t) async {
    await t.pumpWidget(_dark(
        Scaffold(body: Center(child: PillChip(label: 'x', onPressed: () {})))));
    expect(t.widget<BottomChip>(find.byType(BottomChip)).fill,
        _pal(t, PillChip).surface);
  });

  // The history cards are dark now, so their text on this screen must follow.
  testWidgets('diagnostic history row text is light on dark', (t) async {
    await t.pumpWidget(_dark(Scaffold(
      body: DiagnosticHistoryScreen(
        getAllOverride: () async => [
          {'student_name': 'Ali', 'status': 'sent', 'date_taken': 1000},
        ],
      ),
    )));
    await t.pumpAndSettle();
    expect(t.widget<Text>(find.text('Ali')).style!.color,
        _pal(t, DiagnosticHistoryScreen).text1);
  });

  testWidgets('skeleton is a light tint on dark', (t) async {
    await t.pumpWidget(_dark(const Center(child: Skeleton(width: 50))));
    expect(_boxColor(t, find.byType(Skeleton))!.r, 1.0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('SVG diagram sits on white paper in dark', (t) async {
    await t.pumpWidget(_dark(Scaffold(
      body: TextChoiceWidget(
        index: 0,
        question: const Question(
          type: QuestionType.textChoice,
          q: 'Q',
          opts: ['a', 'b'],
          svg: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">'
              '<line x1="0" y1="0" x2="10" y2="10" stroke="#1A237E"/></svg>',
        ),
        answer: null,
        onSelect: (_) {},
      ),
    )));
    final paper = t.widget<Container>(find
        .ancestor(of: find.byType(SvgPicture), matching: find.byType(Container))
        .first);
    expect((paper.decoration! as BoxDecoration).color, Colors.white);
  });

  testWidgets('finish screen is dark', (t) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await t.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: _dark(const DiagnosticFinishedScreen(studentName: 'Ali')),
    ));
    await t.pump(const Duration(seconds: 2)); // stars' delayed timers
    final scaffold = t.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor,
        _pal(t, DiagnosticFinishedScreen).bg);
    await t.pumpWidget(const SizedBox());
  });
}

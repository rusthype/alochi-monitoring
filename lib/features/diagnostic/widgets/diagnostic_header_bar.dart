// lib/features/diagnostic/widgets/diagnostic_header_bar.dart
//
// Presentational header for DiagnosticTestRunnerScreen: subject badge,
// answered-count, countdown timer, student name + language badge. The
// countdown itself (Timer.periodic) lives in the parent screen's State —
// this widget only renders whatever `remainingSeconds` it's given.
//
// For a fixed-variant attempt (isFixedVariant: true) the layout collapses
// to a single row (name+grade-pill+language on the left, timer on the
// right) — subject-pill/counter/progress-bar are the CAT-only layout below
// and are never shown here; DiagnosticQuestionDots (added by the screen,
// not this widget) carries progress instead.
import 'package:flutter/material.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import '../../../shared/theme/app_palette.dart';
import '../../../shared/theme/app_theme.dart';
import 'diagnostic_widgets.dart';

class DiagnosticHeaderBar extends StatelessWidget {
  final String subjectLabel;
  final IconData subjectIcon;
  final Color subjectColor;
  final int position;
  final int total;
  final String studentName;
  final String language;

  /// Null when the current flow has no known test duration (e.g. the CAT
  /// engine's start/answer responses carry no `duration_minutes` — see
  /// DiagnosticTestRunnerScreen's `_remainingSeconds` doc comment) — the
  /// timer row is simply omitted in that case.
  final int? remainingSeconds;

  /// Whether the current attempt is fixed-variant (all questions known
  /// upfront) — see DiagnosticTestRunnerScreen._isFixedVariantAttempt.
  final bool isFixedVariant;

  /// Student grade, shown as a colored pill next to the name — only used
  /// when [isFixedVariant] is true.
  final int? grade;

  /// Class label with letter (e.g. "3-B"). When non-empty it replaces the
  /// plain "N-sinf" pill.
  final String classLabel;

  const DiagnosticHeaderBar({
    super.key,
    required this.subjectLabel,
    required this.subjectIcon,
    required this.subjectColor,
    required this.position,
    required this.total,
    required this.studentName,
    required this.language,
    required this.isFixedVariant,
    this.grade,
    this.classLabel = '',
    this.remainingSeconds,
  });

  String _formatClock(int seconds) {
    final s = seconds < 0 ? 0 : seconds;
    final mm = (s ~/ 60).toString().padLeft(2, '0');
    final ss = (s % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    if (isFixedVariant) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    studentName,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.pal.ink3, fontSize: 13),
                  ),
                ),
                if (classLabel.trim().isNotEmpty) ...[
                  const SizedBox(width: 8),
                  _GradePill(
                    grade: grade ??
                        int.tryParse(
                            RegExp(r'^\d+').stringMatch(classLabel.trim()) ??
                                '') ??
                        1,
                    label: classLabel.trim(),
                  ),
                ] else if (grade != null) ...[
                  const SizedBox(width: 8),
                  _GradePill(grade: grade!),
                ],
                const SizedBox(width: 8),
                DiagnosticLanguageBadge(language: language),
              ],
            ),
          ),
          if (remainingSeconds != null) ...[
            const SizedBox(width: 12),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.timer_outlined, size: 17, color: context.pal.text1),
                const SizedBox(width: 4),
                Text(
                  '${_formatClock(remainingSeconds!)} ${l10n.timeLeftLabel}',
                  style: TextStyle(
                    color: context.pal.text1,
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ],
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: subjectColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(100),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(subjectIcon, size: 16, color: subjectColor),
                  const SizedBox(width: 6),
                  Text(
                    subjectLabel,
                    style: TextStyle(
                        color: subjectColor,
                        fontWeight: FontWeight.w700,
                        fontSize: 13),
                  ),
                ],
              ),
            ),
            Flexible(
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    l10n.diagnosticQuestionCounter(position, total),
                    style: TextStyle(
                        color: context.pal.ink3,
                        fontWeight: FontWeight.w600,
                        fontSize: 13),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    l10n.answeredLabel,
                    style: TextStyle(
                        color: context.pal.ink3,
                        fontWeight: FontWeight.w600,
                        fontSize: 13),
                  ),
                  if (remainingSeconds != null) ...[
                    const SizedBox(width: 12),
                    Icon(Icons.timer_outlined,
                        size: 15, color: context.pal.ink3),
                    const SizedBox(width: 4),
                    Text(
                      '${_formatClock(remainingSeconds!)} ${l10n.timeLeftLabel}',
                      style: TextStyle(
                          color: context.pal.ink3,
                          fontWeight: FontWeight.w600,
                          fontSize: 13),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: LinearProgressIndicator(
            value: total > 0 ? (position / total).clamp(0.0, 1.0) : 0,
            minHeight: 6,
            backgroundColor: context.pal.border,
            valueColor: const AlwaysStoppedAnimation(AppColors.brand),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              studentName,
              style: TextStyle(color: context.pal.ink3, fontSize: 13),
            ),
            const SizedBox(width: 8),
            DiagnosticLanguageBadge(language: language),
          ],
        ),
      ],
    );
  }
}

/// Grade badge, copied from test_screen.dart's private `_GradePill`
/// (read-only pattern reference — see this feature's task doc) so this
/// file never imports that screen.
class _GradePill extends StatelessWidget {
  final int grade;
  final String? label;
  const _GradePill({required this.grade, this.label});

  @override
  Widget build(BuildContext context) {
    final colors = {
      1: (
        AppColors.secondaryMuted,
        const Color(0xFF9A3412),
        AppColors.amberBorder,
      ),
      2: (AppColors.tealMuted, AppColors.tealInk, const Color(0xFF99F6E4)),
      3: (AppColors.blueMuted, AppColors.blueInk, AppColors.blueBorder),
      4: (AppColors.violetMuted, AppColors.violetInk, AppColors.violetBorder),
      5: (
        AppColors.emeraldMuted,
        AppColors.emeraldInk,
        const Color(0xFFA7F3D0),
      ),
    };
    final c = colors[grade] ?? colors[1]!;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: context.tint(c.$1, c.$3),
        border: Border.all(
            color: context.isDark ? c.$3.withValues(alpha: .4) : c.$3),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label ?? '$grade-${AppLocalizations.of(context)!.gradeShort}',
        style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: context.isDark ? c.$3 : c.$2),
      ),
    );
  }
}

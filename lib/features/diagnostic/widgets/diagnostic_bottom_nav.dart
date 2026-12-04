// lib/features/diagnostic/widgets/diagnostic_bottom_nav.dart
//
// Previous/Next-or-Finish button row — ONLY valid for a fixed-variant/
// all-questions-known-upfront attempt (see
// DiagnosticTestRunnerScreen._isFixedVariantAttempt doc comment). Never
// rendered for a CAT/adaptive attempt. The question-number carousel that
// used to live inside this widget now lives above the question card as
// DiagnosticQuestionDots; the caller (DiagnosticTestRunnerScreen) wraps
// this row in its own centered/floating dock chrome.
import 'package:flutter/material.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import '../../../shared/theme/app_palette.dart';
import '../../../shared/theme/app_theme.dart';

class DiagnosticBottomNav extends StatelessWidget {
  final VoidCallback? onPrevious;
  final VoidCallback onNext;
  final VoidCallback onFinish;
  final VoidCallback onEarlyFinish;
  final bool isLast;
  final bool submitting;
  final bool hasNextSubject;

  const DiagnosticBottomNav({
    super.key,
    required this.onNext,
    required this.onFinish,
    required this.onEarlyFinish,
    required this.isLast,
    required this.submitting,
    this.onPrevious,
    this.hasNextSubject = false,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Row(
      children: [
        Visibility(
          maintainSize: true,
          maintainState: true,
          maintainAnimation: true,
          visible: onPrevious != null,
          child: SizedBox(
            // 140, not 110: 110 guessed too small for "Oldingi" + icon,
            // wrapping the label onto 2 lines (found via a real local run).
            width: 140,
            height: 44,
            child: OutlinedButton.icon(
              onPressed: onPrevious,
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: Text(l10n.previousButton,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              style: OutlinedButton.styleFrom(
                foregroundColor: context.pal.ink2,
                side: BorderSide(color: context.pal.border),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
        ),
        const Spacer(),
        // Only offered mid-subject — on the last question the Finish/Next-
        // subject button below already covers ending the subject, a second
        // button there would be redundant. Spacer on BOTH sides (not a
        // trailing SizedBox gap) so it sits centered between Previous and
        // Next regardless of whether Previous is visible — it's wrapped in
        // Visibility(maintainSize: true, ...) above, so that slot is always
        // reserved.
        if (!isLast) ...[
          TextButton.icon(
            onPressed: submitting ? null : onEarlyFinish,
            icon: const Icon(Icons.flag_outlined, size: 18),
            label: Text(l10n.finishTestButton,
                style: const TextStyle(fontWeight: FontWeight.w600)),
            style: TextButton.styleFrom(foregroundColor: context.pal.ink2),
          ),
          const Spacer(),
        ],
        if (isLast)
          Flexible(
            child: ConstrainedBox(
              // Wider than the 140 "Keyingi" button: the last-question label
              // is a full sentence ("Перейти к следующему тесту"). Flexible +
              // FittedBox keep it on one line on narrow docks.
              constraints: const BoxConstraints(maxWidth: 330),
              child: SizedBox(
                height: 44,
                child: ElevatedButton.icon(
                  onPressed: submitting ? null : onFinish,
                  icon: submitting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : Icon(hasNextSubject
                          ? Icons.skip_next_rounded
                          : Icons.flag_rounded),
                  label: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                        hasNextSubject
                            ? l10n.nextSubjectButton
                            : l10n.finishTestButton,
                        maxLines: 1,
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                  ),
                  // Green (success) vs the orange brand colour of the plain
                  // "Next" button, so a child can't confuse "end this test"
                  // with "next question".
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.success,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ),
            ),
          )
        else
          SizedBox(
            width: 140,
            height: 44,
            child: ElevatedButton.icon(
              onPressed: onNext,
              icon: const Icon(Icons.arrow_forward_rounded),
              label: Text(l10n.nextButton,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.brand,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
      ],
    );
  }
}

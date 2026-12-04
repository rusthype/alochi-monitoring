// lib/features/diagnostic/widgets/diagnostic_question_card.dart
//
// Question chrome: "N-savol" counter + flag/bookmark toggle, question text,
// and the image/SVG visual — moved essentially unchanged out of
// DiagnosticTestRunnerScreen._buildQuestionView (see git history), except
// the SVG render now has an errorBuilder (malformed svg_visual previously
// rendered as a blank/black box with no fallback).
import 'package:flutter/material.dart';
import '../../../shared/widgets/fraction_text.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import '../../../shared/theme/app_palette.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/widgets/app_network_image.dart';
import '../../../shared/utils/svg_aspect.dart';
import '../../../shared/utils/responsive.dart';

class DiagnosticQuestionCard extends StatelessWidget {
  final int position;
  final String questionText;
  final String imageUrl;
  final String svgVisual;
  final bool flagged;

  /// Toggles this question's "Belgilash" (bookmark) marker. The flag itself
  /// stays local UI state for its immediate purpose — highlighting the dot
  /// in `DiagnosticQuestionDots` and driving the finish-dialog reminder —
  /// but the full flagged set for the attempt IS now sent once to
  /// `kiosk/finish/` (see `DiagnosticTestRunnerScreen._flaggedQuestionIds`)
  /// and shown as a simple count in the admin panel: never live, never
  /// per-question there.
  final VoidCallback onToggleFlag;

  /// Optional scratchpad entry point (fixed-variant only) — null on the
  /// CAT/adaptive flow, which renders no button and is otherwise unchanged.
  final VoidCallback? onOpenScratchpad;

  const DiagnosticQuestionCard({
    super.key,
    required this.position,
    required this.questionText,
    required this.imageUrl,
    required this.svgVisual,
    required this.flagged,
    required this.onToggleFlag,
    this.onOpenScratchpad,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: context.pal.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: context.pal.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                l10n.questionIndex(position),
                style: TextStyle(
                  color: context.pal.ink3,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  InkWell(
                    onTap: onToggleFlag,
                    borderRadius: BorderRadius.circular(100),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            flagged ? Icons.flag : Icons.outlined_flag,
                            size: 16,
                            color: flagged ? AppColors.amber : context.pal.ink3,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            l10n.flagQuestionButton,
                            style: TextStyle(
                              color:
                                  flagged ? AppColors.amber : context.pal.ink3,
                              fontWeight: FontWeight.w600,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (onOpenScratchpad != null) ...[
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: onOpenScratchpad,
                      icon: const Icon(Icons.edit_rounded, size: 16),
                      label: Text(l10n.diagnosticScratchpadButton),
                    ),
                  ],
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),
          FractionText(
            questionText,
            style: TextStyle(
              fontSize: isCompact(context) ? 17 : 21,
              fontWeight: FontWeight.bold,
              color: context.pal.text1,
            ),
          ),
          if (imageUrl.isNotEmpty) ...[
            const SizedBox(height: 16),
            ConstrainedBox(
              constraints:
                  BoxConstraints(maxHeight: clampedMediaHeight(context)),
              child: AppNetworkImage(
                url: imageUrl,
                fit: BoxFit.contain,
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ] else if (svgVisual.isNotEmpty) ...[
            const SizedBox(height: 16),
            ConstrainedBox(
              constraints:
                  BoxConstraints(maxHeight: clampedMediaHeight(context)),
              child: _paper(
                context,
                SvgPicture.string(
                  svgVisual,
                  width: () {
                    final ratio = svgAspectRatio(svgVisual);
                    return ratio == null
                        ? null
                        : clampedMediaHeight(context) * ratio;
                  }(),
                  fit: BoxFit.contain,
                  errorBuilder: (context, error, stackTrace) => Container(
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.err.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(Icons.image_not_supported_outlined,
                        color: context.pal.ink3),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Diagrams are drawn with dark ink: on dark give them white paper.
  Widget _paper(BuildContext context, Widget picture) => !context.isDark
      ? picture
      : Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
          ),
          child: picture,
        );
}

// lib/features/diagnostic/dialogs/diagnostic_export_no_pin_dialog.dart
//
// Shown instead of the PIN dialog when the chosen school has no PIN: the
// export is then unprotected, so the operator must confirm explicitly.
import 'package:flutter/material.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import '../../../shared/theme/app_palette.dart';
import '../../../shared/theme/app_theme.dart';

Future<bool?> showDiagnosticExportNoPinConfirm(BuildContext context) {
  final l10n = AppLocalizations.of(context)!;
  return showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: context.pal.surface,
      title: Text(l10n.diagnosticExportZipButton,
          style: TextStyle(color: context.pal.text1)),
      content: Text(l10n.diagnosticExportNoPinConfirm,
          style: TextStyle(color: context.pal.text1)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(l10n.cancel,
              style: TextStyle(
                  color: context.isDark ? context.pal.ink2 : context.pal.ink3)),
        ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(l10n.confirmBtn,
              style: const TextStyle(color: AppColors.brand)),
        ),
      ],
    ),
  );
}

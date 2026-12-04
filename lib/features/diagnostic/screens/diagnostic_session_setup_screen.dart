// lib/features/diagnostic/screens/diagnostic_session_setup_screen.dart
//
// Full-screen PIN confirmation for the diagnostic kiosk flow — copied
// (never imported) from lib/features/session/session_setup_screen.dart's
// floating navbar / header / school+PIN card / bottom action pill.
// Replaces the old popup PIN dialog (_showPinDialog) that used to live in
// diagnostic_school_select_screen.dart.
import 'package:flutter/material.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import 'package:go_router/go_router.dart';

import '../../../shared/theme/app_palette.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/widgets/hover_region.dart';
import '../../../shared/widgets/pill_top_bar.dart';
import '../data/diagnostic_pin_verifier.dart';

class DiagnosticSessionSetupScreen extends StatefulWidget {
  final String schoolId;
  final String schoolName;
  final String schoolCode;
  final String expectedPin;

  const DiagnosticSessionSetupScreen({
    super.key,
    required this.schoolId,
    required this.schoolName,
    required this.schoolCode,
    required this.expectedPin,
  });

  @override
  State<DiagnosticSessionSetupScreen> createState() =>
      _DiagnosticSessionSetupScreenState();
}

class _DiagnosticSessionSetupScreenState
    extends State<DiagnosticSessionSetupScreen> {
  final _pinCtrl = TextEditingController();
  final FocusNode _pinFocus = FocusNode();
  String? _err;
  bool _obscure = true;
  bool _isChecking = false;

  @override
  void initState() {
    super.initState();
    _pinCtrl.addListener(() => setState(() {}));
    _pinFocus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _pinCtrl.dispose();
    _pinFocus.dispose();
    super.dispose();
  }

  void _goBack() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/diagnostic_school_select');
    }
  }

  Future<void> _confirm() async {
    if (_isChecking) return;
    final l10n = AppLocalizations.of(context)!;

    setState(() {
      _err = null;
      _isChecking = true;
    });
    DiagnosticPinResult result;
    try {
      result = await verifyDiagnosticPin(
        schoolId: widget.schoolId,
        pin: _pinCtrl.text,
        legacyPin: widget.expectedPin,
      );
    } catch (_) {
      // Never leave the button disabled if the verifier throws unexpectedly.
      result = DiagnosticPinResult.error;
    }
    if (!mounted) return;
    if (result != DiagnosticPinResult.ok) {
      setState(() {
        _isChecking = false;
        _err = switch (result) {
          DiagnosticPinResult.throttled => l10n.tooManyAttempts,
          DiagnosticPinResult.noInternet => l10n.connectionError,
          DiagnosticPinResult.error => l10n.serverErrorRetry,
          _ => l10n.incorrectPin,
        };
      });
      return;
    }

    try {
      // Simulate slight delay for premium feel
      await Future.delayed(const Duration(milliseconds: 400));
      if (!mounted) return;

      await context.push('/diagnostic_class_select', extra: {
        'schoolId': widget.schoolId,
        'schoolName': widget.schoolName,
        'schoolCode': widget.schoolCode,
      });
    } finally {
      if (mounted) {
        setState(() => _isChecking = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final canSubmit = _pinCtrl.text.trim().isNotEmpty;
    final isSmall = MediaQuery.of(context).size.width < 800;

    return Scaffold(
      backgroundColor: context.pal.pageBg,
      body: SafeArea(
        child: Stack(
          children: [
            // Floating Navbar
            Positioned(
              top: isSmall ? 16 : 24,
              left: 16,
              right: 16,
              child: _buildFloatingNavbar(isSmall),
            ),

            // Main Content
            Positioned.fill(
              top: isSmall ? 80 : 100,
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                        horizontal: isSmall ? 16 : 24, vertical: 24)
                    .copyWith(bottom: 140),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildHeader(isSmall),
                        SizedBox(height: isSmall ? 16 : 24),
                        _buildSchoolCore(),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // Bottom Action Bar
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: _buildBottomAction(canSubmit),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFloatingNavbar(bool isSmall) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: PillTopBar(
          title: AppLocalizations.of(context)!.diagnosticTitle,
          onBack: _goBack,
          trailing: '1/3',
        ),
      ),
    );
  }

  Widget _buildHeader(bool isSmall) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: AppColors.accent.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(100),
            border: Border.all(color: AppColors.accent.withValues(alpha: 0.2)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.menu_book_rounded,
                  size: 12, color: AppColors.accent),
              const SizedBox(width: 6),
              Text(
                AppLocalizations.of(context)!.diagnosticHeaderTag,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 10,
                  letterSpacing: 2.0,
                  color: AppColors.accent,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Text(
          AppLocalizations.of(context)!.confirmSessionTitle,
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: isSmall ? 32 : 40,
            height: 1.1,
            letterSpacing: -1.0,
            color: context.pal.charcoal,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          AppLocalizations.of(context)!.testSessionInstruction,
          style: TextStyle(
            fontWeight: FontWeight.w500,
            fontSize: 15,
            height: 1.5,
            color: context.pal.stone,
          ),
        ),
      ],
    );
  }

  Widget _buildSchoolCore() {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.02),
        borderRadius: BorderRadius.circular(32),
        border: Border.all(color: Colors.black.withValues(alpha: 0.03)),
      ),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: context.pal.surface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
              color: (context.isDark
                  ? context.pal.border
                  : Colors.black.withValues(alpha: 0.05))),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.02),
              blurRadius: 20,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Selected School Info
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(16),
                border:
                    Border.all(color: AppColors.accent.withValues(alpha: 0.2)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: const BoxDecoration(
                      color: AppColors.accent,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.school_rounded,
                        color: Colors.white, size: 24),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.schoolName,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 18,
                            color: context.pal.charcoal,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.schoolCode,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 11,
                            letterSpacing: 1.0,
                            color: context.pal.stone,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: context.pal.surface.withValues(alpha: 0.5),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.check_rounded,
                        color: AppColors.accent, size: 18),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 24),
            Divider(
                color: context.isDark
                    ? context.pal.border
                    : const Color(0x0D000000),
                height: 1),
            const SizedBox(height: 20),
            Text(
              AppLocalizations.of(context)!.pinCodeRequired,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 11,
                letterSpacing: 1.5,
                color: context.pal.stone,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                color: context.pal.pageBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _pinFocus.hasFocus
                      ? AppColors.accent.withValues(alpha: 0.5)
                      : (context.isDark
                          ? context.pal.border
                          : Colors.black.withValues(alpha: 0.05)),
                ),
              ),
              child: TextField(
                controller: _pinCtrl,
                focusNode: _pinFocus,
                autofocus: true,
                obscureText: _obscure,
                keyboardType: TextInputType.number,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                  letterSpacing: _obscure ? 4.0 : 2.0,
                  color: context.pal.charcoal,
                ),
                decoration: InputDecoration(
                  hintText: AppLocalizations.of(context)!.enterPinCode,
                  hintStyle: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    letterSpacing: 0,
                    color: context.pal.stone
                        .withValues(alpha: context.isDark ? 0.75 : 0.4),
                  ),
                  prefixIcon: Icon(
                    Icons.lock_outline_rounded,
                    color: _pinFocus.hasFocus
                        ? AppColors.accent
                        : context.pal.stone.withValues(alpha: 0.6),
                    size: 20,
                  ),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_rounded
                          : Icons.visibility_off_rounded,
                      color: context.pal.stone.withValues(alpha: 0.6),
                      size: 20,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                  // Dark theme inputs are filled and bordered; the wrapping
                  // Container already paints this field.
                  filled: context.isDark ? false : null,
                  enabledBorder: context.isDark ? InputBorder.none : null,
                  focusedBorder: context.isDark ? InputBorder.none : null,
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 16),
                ),
                onSubmitted: (_) => _confirm(),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // An error replaces the help text, so the card keeps its
                // height and stays clear of the bottom pill.
                Expanded(
                  child: Row(
                    children: [
                      Icon(
                          _err != null
                              ? Icons.error_outline_rounded
                              : Icons.info_rounded,
                          color: _err != null
                              ? AppColors.err
                              : AppColors.accent.withValues(alpha: 0.7),
                          size: 16),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          _err ??
                              AppLocalizations.of(context)!
                                  .diagnosticPinHelpText,
                          style: TextStyle(
                            fontWeight: _err != null
                                ? FontWeight.w600
                                : FontWeight.w500,
                            fontSize: 12,
                            color: _err != null
                                ? AppColors.err
                                : context.pal.stone,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Semantics(
                  button: true,
                  label: AppLocalizations.of(context)!.otherSchoolBtn,
                  child: GestureDetector(
                    onTap: _goBack,
                    child: Text(
                      AppLocalizations.of(context)!.otherSchoolBtn,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                        color: context.pal.charcoal,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomAction(bool canSubmit) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            context.pal.pageBg.withValues(alpha: 0.0),
            context.pal.pageBg.withValues(alpha: 0.8),
            context.pal.pageBg,
          ],
        ),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Semantics(
            button: true,
            label: AppLocalizations.of(context)!.confirmBtn,
            child: HoverRegion(
              builder: (context, isHovered) => GestureDetector(
                onTap: canSubmit && !_isChecking ? _confirm : null,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOutCubic,
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  decoration: BoxDecoration(
                    color: canSubmit
                        ? (isHovered && !_isChecking
                            ? (context.isDark
                                ? context.pal.gray700
                                : const Color(0xFF333333))
                            : context.pal.charcoal)
                        : context.pal.charcoal.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(100),
                    boxShadow: canSubmit
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.1),
                              blurRadius: 32,
                              offset: const Offset(0, 16),
                            )
                          ]
                        : [],
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(left: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              AppLocalizations.of(context)!.confirmBtn,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                                letterSpacing: 0.5,
                                color: context.pal.surface,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              AppLocalizations.of(context)!
                                  .diagnosticNextStepClasses,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 10,
                                letterSpacing: 1.0,
                                color:
                                    context.pal.surface.withValues(alpha: 0.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: AppColors.accent,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.1),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: _isChecking
                            ? const Center(
                                child: SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                ),
                              )
                            : const Icon(Icons.arrow_forward_rounded,
                                color: Colors.white, size: 20),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

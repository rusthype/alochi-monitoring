import '../../shared/widgets/exit_error_scaffold.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import 'package:go_router/go_router.dart';

import '../../core/security/exam_proof_store.dart';
import '../../core/services/test_catalog_service.dart';
import '../../shared/theme/app_palette.dart';
import '../../shared/theme/app_theme.dart';
import '../../shared/widgets/hover_region.dart';
import '../../shared/widgets/pill_top_bar.dart';
import 'test_session.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'session_providers.dart';

class SessionSetupScreen extends ConsumerStatefulWidget {
  final String testKey;
  const SessionSetupScreen({super.key, required this.testKey});

  @override
  ConsumerState<SessionSetupScreen> createState() => _SessionSetupScreenState();
}

class _SessionSetupScreenState extends ConsumerState<SessionSetupScreen> {
  SchoolButton? _selected;
  final _pinCtrl = TextEditingController();
  String? _err;
  bool _obscure = true;
  final FocusNode _pinFocus = FocusNode();
  bool _isChecking = false;

  @override
  void initState() {
    super.initState();
    _pinCtrl.addListener(() => setState(() {}));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final entry = ref.read(selectedCatalogEntryProvider);
      if (entry == null || entry.testKey != widget.testKey) {
        context.go('/');
        return;
      }
      if (entry.schoolButtons.isEmpty) {
        ref.read(currentSessionProvider.notifier).state = TestSession.fromEntry(
          entry,
          schoolCode: '',
          schoolLabel: 'Umumiy',
        );
        context.pushReplacement('/student_entry');
      } else {
        final wantedCode = ref.read(selectedSchoolCodeProvider);
        SchoolButton? matched;
        if (wantedCode != null) {
          for (final sb in entry.schoolButtons) {
            if (sb.schoolCode == wantedCode) {
              matched = sb;
              break;
            }
          }
        }
        setState(() {
          _selected = matched ?? entry.schoolButtons.first;
        });
      }
    });
  }

  @override
  void dispose() {
    _pinCtrl.dispose();
    _pinFocus.dispose();
    super.dispose();
  }

  String _expectedPin(SchoolButton sb) {
    if (sb.pin.isNotEmpty) return sb.pin;
    final digits = sb.schoolCode.replaceAll(RegExp(r'[^0-9]'), '');
    return digits.isEmpty ? '1234' : '$digits$digits';
  }

  void _confirm() async {
    if (_selected == null || _isChecking) return;

    final l10n = AppLocalizations.of(context)!;
    final expected = _expectedPin(_selected!);

    if (expected.isNotEmpty && _pinCtrl.text.trim() != expected) {
      setState(() => _err = l10n.incorrectPin);
      return;
    }

    setState(() {
      _err = null;
      _isChecking = true;
    });

    // Simulate slight delay for premium feel
    await Future.delayed(const Duration(milliseconds: 400));
    if (!mounted) return;

    if (!await _examCodeReady(_selected!)) {
      if (mounted) setState(() => _isChecking = false);
      return;
    }
    if (!mounted) return;

    // schoolId — extra orqali uzatiladi (UUID'ni URL segmentiga aralashtirmaslik
    // uchun), School.number kolliziyasiz maktab aniqlash uchun (2026-09-07).
    context.pushReplacement('/group_select/${_selected!.schoolCode}',
        extra: {'schoolId': _selected!.schoolId});
  }

  /// A stored, unexpired exam-window proof of this school lets the proctor
  /// straight through; otherwise the code screen is pushed. `false` only when
  /// the proctor backed out of it ("Keyinroq" / verified both return true).
  Future<bool> _examCodeReady(SchoolButton sb) async {
    if (sb.schoolId.isEmpty && sb.schoolCode.isEmpty) return true;
    final proof = await ExamProofStore.instance
        .validFor(schoolId: sb.schoolId, schoolCode: sb.schoolCode);
    if (proof != null || !mounted) return true;
    final done = await context.push<bool>('/exam_code', extra: {
      'schoolId': sb.schoolId,
      'schoolCode': sb.schoolCode,
      'schoolLabel': sb.label,
    });
    return done == true;
  }

  @override
  Widget build(BuildContext context) {
    final entry = ref.watch(selectedCatalogEntryProvider);
    if (entry == null) {
      return ExitErrorScaffold(
          message: AppLocalizations.of(context)!.testLoadFailed);
    }
    final pal = AppPalette.of(context);
    if (_selected == null) {
      return Scaffold(
        backgroundColor: pal.pageBg,
        body: const Center(
            child: CircularProgressIndicator(color: AppColors.accent)),
      );
    }

    final expectedPin = _expectedPin(_selected!);
    final hasPin = expectedPin.isNotEmpty;
    // Same length rule as _confirm(): trimmed input vs the expected PIN (which
    // may be shorter than 4 digits, e.g. school code 2 -> "22").
    final canSubmit =
        !hasPin || _pinCtrl.text.trim().length >= expectedPin.length;
    final isSmall = MediaQuery.of(context).size.width < 800;

    return Scaffold(
      backgroundColor: pal.pageBg,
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
                    constraints: const BoxConstraints(maxWidth: 600),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildHeader(isSmall),
                        SizedBox(height: isSmall ? 16 : 24),
                        _buildSchoolCore(hasPin, entry),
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
          title: AppLocalizations.of(context)!.monitoringTestHeader,
          onBack: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
          trailing: '1/3',
        ),
      ),
    );
  }

  Widget _buildHeader(bool isSmall) {
    final pal = AppPalette.of(context);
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
                AppLocalizations.of(context)!.monitoringTestHeader,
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
            color: pal.charcoal,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          AppLocalizations.of(context)!.testSessionInstruction,
          style: TextStyle(
            fontWeight: FontWeight.w500,
            fontSize: 15,
            height: 1.5,
            color: pal.stone,
          ),
        ),
      ],
    );
  }

  Widget _buildSchoolCore(bool hasPin, CatalogEntry entry) {
    final pal = AppPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Light: the original translucent-black hairline; dark: palette border.
    final hairline = isDark ? pal.border : Colors.black.withValues(alpha: 0.05);
    final showEntryTitle =
        entry.title.isNotEmpty && entry.title != _selected!.label;
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.02),
        borderRadius: BorderRadius.circular(32),
        border: Border.all(color: Colors.black.withValues(alpha: 0.03)),
      ),
      child: Container(
        // With a PIN the card ends in the 44px "other school" button, which
        // brings its own space; more padding pushed the card under the
        // bottom pill at 1280x720.
        padding: EdgeInsets.fromLTRB(20, 20, 20, hasPin ? 6 : 20),
        decoration: BoxDecoration(
          color: pal.surface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: hairline),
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
                          _selected!.label,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 18,
                            color: pal.charcoal,
                          ),
                        ),
                        if (showEntryTitle) ...[
                          const SizedBox(height: 2),
                          Text(
                            entry.title,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 11,
                              letterSpacing: 1.0,
                              color: pal.stone,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: pal.surface.withValues(alpha: 0.5),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.check_rounded,
                        color: AppColors.accent, size: 18),
                  ),
                ],
              ),
            ),

            if (hasPin) ...[
              const SizedBox(height: 24),
              Divider(
                  color: isDark ? pal.border : const Color(0x0D000000),
                  height: 1),
              const SizedBox(height: 20),
              Text(
                AppLocalizations.of(context)!.pinCodeRequired,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 11,
                  letterSpacing: 1.5,
                  color: pal.stone,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  color: pal.pageBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: _pinFocus.hasFocus
                        ? AppColors.accent.withValues(alpha: 0.5)
                        : hairline,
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
                    color: pal.charcoal,
                  ),
                  decoration: InputDecoration(
                    hintText: AppLocalizations.of(context)!.enterPinCode,
                    hintStyle: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                      letterSpacing: 0,
                      color: pal.stone.withValues(alpha: isDark ? 0.75 : 0.4),
                    ),
                    prefixIcon: Icon(
                      Icons.lock_outline_rounded,
                      color: _pinFocus.hasFocus
                          ? AppColors.accent
                          : pal.stone.withValues(alpha: 0.6),
                      size: 20,
                    ),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscure
                            ? Icons.visibility_rounded
                            : Icons.visibility_off_rounded,
                        color: pal.stone.withValues(alpha: 0.6),
                        size: 20,
                      ),
                      onPressed: () => setState(() => _obscure = !_obscure),
                    ),
                    // Dark theme inputs are filled (a dark box in the card); the
                    // wrapping Container already paints the field. Light keeps
                    // the theme's focus ring.
                    filled: isDark ? false : null,
                    border: InputBorder.none,
                    enabledBorder: isDark ? InputBorder.none : null,
                    focusedBorder: isDark ? InputBorder.none : null,
                    errorBorder: isDark ? InputBorder.none : null,
                    disabledBorder: isDark ? InputBorder.none : null,
                    contentPadding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                  ],
                  onSubmitted: (_) => _confirm(),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        // A wrong PIN replaces the hint, so the card keeps its
                        // height and stays clear of the bottom pill.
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
                                AppLocalizations.of(context)!.enterTeacherCode,
                            style: TextStyle(
                              fontWeight: _err != null
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              fontSize: 12,
                              color: _err != null ? AppColors.err : pal.stone,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: AppLocalizations.of(context)!.otherSchoolBtn,
                    child: TextButton(
                      onPressed: () {
                        if (context.canPop()) {
                          context.pop();
                        } else {
                          context.go('/');
                        }
                      },
                      style: TextButton.styleFrom(
                        foregroundColor: pal.charcoal,
                        minimumSize: const Size(0, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        textStyle: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                      child: Text(AppLocalizations.of(context)!.otherSchoolBtn),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBottomAction(bool canSubmit) {
    final pal = AppPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Text on the charcoal pill: light = white (surface), dark = dark surface
    // (charcoal is near-white in dark mode, so white text would vanish).
    final onPill = pal.surface;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            pal.pageBg.withValues(alpha: 0.0),
            pal.pageBg.withValues(alpha: 0.8),
            pal.pageBg,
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
                            ? (isDark ? pal.gray700 : const Color(0xFF333333))
                            : pal.charcoal)
                        : pal.charcoal.withValues(alpha: 0.5),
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
                                color: onPill,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              AppLocalizations.of(context)!.nextStepStudentName,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 10,
                                letterSpacing: 1.0,
                                color: onPill.withValues(alpha: 0.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: canSubmit
                              ? AppColors.accent
                              : AppColors.accent.withValues(alpha: 0.5),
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

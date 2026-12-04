// lib/features/diagnostic/screens/diagnostic_finished_screen.dart
//
// Animated thank-you screen — the results endpoint is staff-only, so no
// scores are shown here. Auto-returns to the kiosk root after 15s.
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import '../../../core/offline/offline_session.dart';
import '../../../core/utils/student_name_formatter.dart';
import '../../../shared/theme/app_palette.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../core/db/offline_queue.dart';
import '../widgets/celebration_particles.dart';

const _kAutoReturnSeconds = 15;

class DiagnosticFinishedScreen extends StatefulWidget {
  const DiagnosticFinishedScreen({
    super.key,
    this.studentName,
    this.subjectsCompleted = const [],
    this.schoolId = '',
    this.schoolName = '',
    this.schoolCode = '',
    this.classLabel = '',
    this.language = '',
    this.hasWebTest = false,
    this.webTestKey = '',
    this.onReturn,
    this.title,
    this.returnLabel,
    this.pendingCountOverride,
  });

  final String? studentName;
  final List<String> subjectsCompleted;

  /// Class context the just-finished student belongs to — when both
  /// [schoolId] and [classLabel] are present, both the "Davom ettirish"
  /// button and the auto-return countdown navigate straight back to that
  /// class's roster (`DiagnosticStudentSelectScreen`) instead of the kiosk
  /// root, so the operator doesn't have to re-navigate
  /// school-select -> session-setup -> class-select for every student.
  /// Defaults to '' / false so every existing caller/test (none of which
  /// pass these) keeps falling back to today's `context.go('/')` behavior.
  final String schoolId;
  final String schoolName;
  final String schoolCode;
  final String classLabel;
  final String language;
  final bool hasWebTest;
  final String webTestKey;

  /// When provided, BOTH the return button and the 15s auto-return call this
  /// instead of navigating to the class roster / kiosk root. Used by the
  /// monitoring (non-diagnostic) flows, which return to the student entry
  /// screen their own way. Defaults to null -> unchanged diagnostic behavior.
  final VoidCallback? onReturn;

  /// Overrides the no-name fallback headline ("Diagnostika yakunlandi") so
  /// non-diagnostic callers don't say "Diagnostika". Null -> diagnostic text.
  final String? title;

  /// Overrides the return button label. Null -> "Bosh sahifaga qaytish".
  final String? returnLabel;

  /// Test seam for the offline-queue size; defaults to the real queue.
  @visibleForTesting
  final Future<int> Function()? pendingCountOverride;

  @override
  State<DiagnosticFinishedScreen> createState() =>
      _DiagnosticFinishedScreenState();
}

class _DiagnosticFinishedScreenState extends State<DiagnosticFinishedScreen>
    with TickerProviderStateMixin {
  late final AnimationController _entranceController;
  late final AnimationController _particlesController;
  late final AnimationController _pulseController;
  Timer? _autoReturnTimer;
  int _secondsLeft = _kAutoReturnSeconds;
  bool _isPaused = false;

  /// Results still queued on this PC; null until read (and whenever it cannot
  /// be read) - the thank-you only claims "sent" for a proven empty queue.
  int? _pending;
  Timer? _pendingTimer;

  @override
  void initState() {
    super.initState();
    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    )..forward();
    _particlesController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 4),
    )..repeat();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);

    if (!OfflinePackSession.isActive) {
      _refreshPending();
      _pendingTimer =
          Timer.periodic(const Duration(seconds: 2), (_) => _refreshPending());
    }

    _autoReturnTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_isPaused) return;
      if (_secondsLeft <= 1) {
        timer.cancel();
        if (mounted) _returnToClassOrHome();
        return;
      }
      setState(() => _secondsLeft--);
    });
  }

  Future<void> _refreshPending() async {
    try {
      final n = widget.pendingCountOverride != null
          ? await widget.pendingCountOverride!()
          : await OfflineQueue.totalPendingCount();
      if (mounted) setState(() => _pending = n);
    } catch (e) {
      // Unreadable queue: keep the last known value (initially unknown ->
      // "Saqlandi"), never claim "Yuborildi" on a guess.
      debugPrint('DiagnosticFinishedScreen: pending count unreadable: $e');
    }
  }

  @override
  void dispose() {
    _pendingTimer?.cancel();
    _autoReturnTimer?.cancel();
    _entranceController.dispose();
    _particlesController.dispose();
    _pulseController.dispose();
    super.dispose();
  }

  void _returnNow() {
    _autoReturnTimer?.cancel();
    _returnToClassOrHome();
  }

  /// Returns to this student's class roster when there's enough context to
  /// know which class that is; otherwise falls back to the kiosk root
  /// exactly as before (e.g. some other, currently-untraced code path that
  /// still constructs this screen with no school/class info).
  void _returnToClassOrHome() {
    if (widget.onReturn != null) {
      widget.onReturn!();
      return;
    }
    if (widget.schoolId.isNotEmpty && widget.classLabel.isNotEmpty) {
      context.go('/diagnostic_student_select', extra: {
        'schoolId': widget.schoolId,
        'schoolName': widget.schoolName,
        'schoolCode': widget.schoolCode,
        'classLabel': widget.classLabel,
        'language': widget.language.isEmpty ? 'uz' : widget.language,
        'hasWebTest': widget.hasWebTest,
        'webTestKey': widget.webTestKey,
      });
    } else {
      context.go('/');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final locale = Localizations.localeOf(context);
    final entrance = Tween<double>(begin: 0.85, end: 1.0).animate(
      CurvedAnimation(
        parent: _entranceController,
        curve: Curves.easeOutBack,
      ),
    );
    final fadeIn = CurvedAnimation(
      parent: _entranceController,
      curve: Curves.easeOutBack,
    );

    final pal = AppPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: pal.bg,
      body: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: CelebrationParticles(animation: _particlesController),
              ),
            ),
            Center(
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: ScaleTransition(
                    scale: entrance,
                    child: FadeTransition(
                      opacity: fadeIn,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AnimatedBuilder(
                            animation: _pulseController,
                            builder: (context, child) {
                              final scale =
                                  1.0 + (_pulseController.value * 0.06);
                              return Transform.scale(
                                  scale: scale, child: child);
                            },
                            child: SizedBox(
                              width: 104,
                              height: 104,
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Container(
                                    width: 96,
                                    height: 96,
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(28),
                                      gradient: const LinearGradient(
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                        colors: [
                                          AppColors.gold,
                                          AppColors.amber
                                        ],
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: AppColors.amber
                                              .withValues(alpha: 0.35),
                                          blurRadius: 24,
                                          offset: const Offset(0, 8),
                                        ),
                                      ],
                                    ),
                                    child: const Icon(
                                      Icons.emoji_events_rounded,
                                      color: Colors.white,
                                      size: 52,
                                    ),
                                  ),
                                  Positioned(
                                    bottom: -4,
                                    right: -4,
                                    child: Container(
                                      width: 32,
                                      height: 32,
                                      decoration: BoxDecoration(
                                        color: AppColors.success,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                            color:
                                                isDark ? pal.bg : Colors.white,
                                            width: 2.5),
                                      ),
                                      child: const Icon(
                                        Icons.check_rounded,
                                        color: Colors.white,
                                        size: 18,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          const _SequentialStars(),
                          const SizedBox(height: 24),
                          Text(
                            (widget.studentName != null &&
                                    widget.studentName!.trim().isNotEmpty)
                                ? l10n.diagnosticFinishedGreeting(
                                    toDisplayScript(
                                        formatStudentDisplayName(
                                            widget.studentName!),
                                        locale))
                                : (widget.title ?? l10n.diagnosticFinishedTitle),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.bold,
                              color: pal.text1,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            l10n.diagnosticFinishedSubtitle,
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 15, color: pal.ink2),
                          ),
                          const SizedBox(height: 16),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              // Pack mode: answers sit in the pack, not on the
                              // server. Otherwise "sent" only for a proven empty
                              // queue; queued results are "saved" (teachers see
                              // the pending chip on their screens).
                              if (OfflinePackSession.isActive)
                                _StatusPill(
                                  icon: Icons.check_circle_rounded,
                                  label: l10n.usbSavedTitle,
                                  color: pal.success,
                                )
                              else if (_pending == 0)
                                _StatusPill(
                                  icon: Icons.check_circle_rounded,
                                  label: l10n.diagnosticFinishedSubmittedPill,
                                  color: pal.success,
                                )
                              else
                                _StatusPill(
                                  icon: Icons.save_rounded,
                                  label: l10n.diagnosticFinishedSavedPill,
                                  color: AppColors.blue,
                                ),
                              if (widget.subjectsCompleted.isNotEmpty)
                                _StatusPill(
                                  icon: Icons.menu_book_rounded,
                                  label: l10n.diagnosticFinishedSubjectsPill(
                                      widget.subjectsCompleted.length),
                                  color: AppColors.blue,
                                ),
                              _StatusPill(
                                icon: Icons.lock_rounded,
                                label: l10n.diagnosticFinishedSecurePill,
                                color: isDark ? pal.link : AppColors.violet,
                              ),
                            ],
                          ),
                          const SizedBox(height: 20),
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? AppColors.blue.withValues(alpha: .12)
                                  : AppColors.blueMuted,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                  color: isDark
                                      ? AppColors.blue.withValues(alpha: .35)
                                      : AppColors.blueBorder),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.shield_rounded,
                                  color: isDark
                                      ? AppColors.blueBorder
                                      : AppColors.blueInk,
                                  size: 20,
                                ),
                                const SizedBox(width: 10),
                                Flexible(
                                  child: Text(
                                    l10n.diagnosticFinishedInfoNote,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: isDark
                                          ? AppColors.blueBorder
                                          : AppColors.blueInk,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 28),
                          Center(
                            child: SizedBox(
                              height: 46,
                              child: ElevatedButton.icon(
                                onPressed: _returnNow,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppColors.brand,
                                  foregroundColor: Colors.white,
                                  // At least 220 wide; longer labels grow the
                                  // pill instead of wrapping.
                                  minimumSize: const Size(220, 46),
                                  shape: const StadiumBorder(),
                                  elevation: 3,
                                  shadowColor:
                                      AppColors.brand.withValues(alpha: 0.35),
                                ),
                                icon: const Icon(Icons.home_rounded, size: 18),
                                label: Text(widget.returnLabel ?? l10n.backToKioskBtn),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            l10n.autoReturnTimerText(_secondsLeft),
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12, color: pal.ink3),
                          ),
                          const SizedBox(height: 6),
                          TextButton(
                            onPressed: () =>
                                setState(() => _isPaused = !_isPaused),
                            child: Text(_isPaused
                                ? l10n.diagnosticFinishedResumeBtn
                                : l10n.diagnosticFinishedPauseBtn),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SequentialStars extends StatefulWidget {
  const _SequentialStars();

  @override
  State<_SequentialStars> createState() => _SequentialStarsState();
}

class _SequentialStarsState extends State<_SequentialStars> {
  final List<bool> _lit = [false, false, false];

  @override
  void initState() {
    super.initState();
    for (var i = 0; i < 3; i++) {
      Future.delayed(Duration(milliseconds: 400 + i * 400), () {
        if (!mounted) return;
        setState(() => _lit[i] = true);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(3, (i) {
        final lit = _lit[i];
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: AnimatedScale(
            scale: lit ? 1.0 : 0.8,
            duration: const Duration(milliseconds: 300),
            curve: Curves.elasticOut,
            child: Icon(
              lit ? Icons.star_rounded : Icons.star_outline_rounded,
              size: i == 1 ? 30 : 24,
              color: lit ? AppColors.gold : context.pal.ink3,
            ),
          ),
        );
      }),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill(
      {required this.icon, required this.label, required this.color});

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(label,
              style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w600, color: color)),
        ],
      ),
    );
  }
}

// lib/features/diagnostic/widgets/diagnostic_widgets.dart
//
// Small shared visual pieces for the diagnostic kiosk flow screens, copied
// (never imported) from lib/features/session/group_select_screen.dart and
// student_entry_screen.dart's step-indicator / capsule-navbar / pill-button /
// avatar-card / floating-CTA patterns. Kept in one file to avoid tripling
// the same boilerplate across school/class/student select screens — this
// file itself never imports anything from lib/features/session/.
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import '../../../shared/theme/app_palette.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/widgets/pill_top_bar.dart';

/// Double-bordered rounded card chrome, copied from the session flow's
/// private `_DoubleBezel` widget.
class DiagnosticDoubleBezel extends StatelessWidget {
  final Widget child;
  const DiagnosticDoubleBezel({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.02),
        borderRadius: BorderRadius.circular(32),
        border: Border.all(color: Colors.black.withValues(alpha: 0.03)),
      ),
      padding: const EdgeInsets.all(4),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(28),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.02),
              blurRadius: 20,
              offset: const Offset(0, 4),
            ),
          ],
          border: Border.all(color: Colors.black.withValues(alpha: 0.04)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: child,
      ),
    );
  }
}

/// Floating capsule top bar: thin adapter over the shared [PillTopBar] that
/// keeps the `canPop() ? pop() : go('/')` default back fallback.
class DiagnosticTopBar extends StatelessWidget {
  final String title;
  final VoidCallback? onBack;
  const DiagnosticTopBar({super.key, required this.title, this.onBack});

  @override
  Widget build(BuildContext context) => PillTopBar(
        title: title,
        onBack: onBack ??
            () => context.canPop() ? context.pop() : context.go('/'),
      );
}

/// "• Qadam N" step badge, copied from group_select_screen's
/// `_buildStepIndicator`.
class DiagnosticStepIndicator extends StatelessWidget {
  final String text;
  final bool active;
  const DiagnosticStepIndicator(this.text, {super.key, this.active = true});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: active ? AppColors.brand : context.pal.gray200,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 12),
        Text(
          text.toUpperCase(),
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            letterSpacing: 2.0,
            color: context.pal.ink3,
          ),
        ),
      ],
    );
  }
}

/// Pill-shaped selectable button, copied from group_select_screen's
/// `_buildGroupPill`.
class DiagnosticPillButton extends StatelessWidget {
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  /// Highlight without filling (e.g. the school the proctor chose last).
  final bool accent;
  const DiagnosticPillButton({
    super.key,
    required this.label,
    required this.isSelected,
    required this.onTap,
    this.accent = false,
  });

  @override
  Widget build(BuildContext context) {
    final pal = AppPalette.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(100),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          decoration: BoxDecoration(
            color: isSelected ? AppColors.brand : pal.surface,
            borderRadius: BorderRadius.circular(100),
            border: Border.all(
              color: isSelected || accent ? AppColors.brand : pal.border,
              width: accent && !isSelected ? 2 : 1,
            ),
            boxShadow: [
              if (isSelected)
                BoxShadow(
                  color: AppColors.brand.withValues(alpha: 0.25),
                  blurRadius: 16,
                  offset: const Offset(0, 8),
                )
              else
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.02),
                  blurRadius: 2,
                  offset: const Offset(0, 1),
                ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 3,
                  softWrap: true,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isSelected ? Colors.white : pal.text1,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                    fontSize: 14,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
              if (isSelected) ...[
                const SizedBox(width: 8),
                const Icon(Icons.check_circle_rounded,
                    color: Colors.white, size: 18),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// O'quvchining diagnostika paketlari qanchalik offline-tayyor ekanligi —
/// faqat FIXED-VARIANT fanlar bo'yicha hisoblanadi (CAT/adaptiv fanlar
/// tabiatan oldindan yuklab bo'lmaydi, alohida belgi bilan ko'rsatiladi).
enum StudentPrefetchStatus { loading, ready, error }

/// 2-column avatar-initial card, copied from student_entry_screen's
/// private `_StudentCard` (context-menu/copy-name affordance dropped —
/// not part of this kiosk flow's scope).
class DiagnosticStudentCard extends StatelessWidget {
  final String name;
  final bool isSelected;
  final VoidCallback onTap;
  final StudentPrefetchStatus? status;
  final bool hasOnlineOnlySubject;
  final VoidCallback? onRetryTap;

  /// Diagnostic-attempt completion status — one of
  /// 'not_started'/'in_progress'/'partial'/'completed' from
  /// `KioskStudentListView` (see `diagnostic_student_select_screen.dart`).
  /// Distinct from [status] above, which is purely the offline-download-
  /// readiness indicator; both may render at once. Never carries a score —
  /// that stays admin-panel-only by explicit product decision.
  final String? attemptStatus;

  /// Localized subject label to show when [attemptStatus] == 'partial'
  /// (e.g. "Ingliz tili"), resolved by the caller from `next_subject`.
  final String? nextSubjectLabel;

  /// Added by a proctor, awaiting admin approval (`pending: true` row).
  final bool isPending;

  const DiagnosticStudentCard({
    super.key,
    required this.name,
    required this.isSelected,
    required this.onTap,
    this.status,
    this.hasOnlineOnlySubject = false,
    this.onRetryTap,
    this.attemptStatus,
    this.nextSubjectLabel,
    this.isPending = false,
  });

  @override
  Widget build(BuildContext context) {
    final initial = name.isNotEmpty ? name[0].toUpperCase() : '?';
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: isSelected
                ? AppColors.brand.withValues(alpha: 0.05)
                : (context.isDark ? context.pal.surface : context.pal.pageBg),
            border: Border.all(
              color: isSelected
                  ? AppColors.brand.withValues(alpha: 0.4)
                  : context.pal.border,
            ),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: isSelected
                      ? AppColors.brand
                      : (context.isDark ? context.pal.muted : Colors.white),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: isSelected ? AppColors.brand : context.pal.border,
                  ),
                ),
                alignment: Alignment.center,
                child: Text(
                  initial,
                  style: TextStyle(
                    color: isSelected ? Colors.white : context.pal.ink2,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      style: TextStyle(
                        color: isSelected ? AppColors.brand : context.pal.text1,
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (isPending) ...[
                      const SizedBox(height: 4),
                      const _PendingApprovalBadge(),
                    ],
                  ],
                ),
              ),
              // Icon-only (19px) so it costs the name almost no width; kept
              // inline to keep non-pending cards compact.
              if (attemptStatus != null) ...[
                const SizedBox(width: 6),
                _AttemptStatusBadge(
                  attemptStatus: attemptStatus!,
                  nextSubjectLabel: nextSubjectLabel,
                ),
              ],
              if (hasOnlineOnlySubject) ...[
                const SizedBox(width: 6),
                Tooltip(
                  message: AppLocalizations.of(context)!
                      .diagnosticOnlineRequiredTooltip,
                  child: Icon(Icons.wifi_tethering,
                      size: 14, color: context.pal.ink3),
                ),
              ],
              if (status != null) ...[
                const SizedBox(width: 6),
                StudentStatusBadge(status: status!, onRetryTap: onRetryTap),
              ],
              const SizedBox(width: 8),
              Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: isSelected ? AppColors.brand : context.pal.surface,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: isSelected
                        ? AppColors.brand
                        : (context.isDark
                            ? context.pal.ink3
                            : Colors.grey.shade300),
                  ),
                ),
                alignment: Alignment.center,
                child: isSelected
                    ? const Icon(Icons.check_rounded,
                        color: Colors.white, size: 10)
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class StudentStatusBadge extends StatelessWidget {
  final StudentPrefetchStatus status;
  final VoidCallback? onRetryTap;

  /// Optional hover/long-press hint (the monitoring roster passes one; the
  /// diagnostic card keeps its icon-only look).
  final String? tooltip;
  const StudentStatusBadge(
      {super.key, required this.status, this.onRetryTap, this.tooltip});

  @override
  Widget build(BuildContext context) {
    final badge = _icon();
    return tooltip == null ? badge : Tooltip(message: tooltip!, child: badge);
  }

  Widget _icon() {
    switch (status) {
      case StudentPrefetchStatus.ready:
        return const Icon(Icons.check_circle_outline,
            size: 16, color: Colors.green);
      case StudentPrefetchStatus.loading:
        return const SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case StudentPrefetchStatus.error:
        return InkWell(
          onTap: onRetryTap,
          child:
              const Icon(Icons.error_outline, size: 16, color: AppColors.error),
        );
    }
  }
}

/// Diagnostic-attempt completion badge — separate from [StudentStatusBadge]
/// (offline-download readiness) and NEVER shows a score/percentage, by
/// explicit product decision (scores stay admin-panel-only). Round
/// icon-only status badge next to the student's name (no text in the card
/// itself — the full label still reaches the operator via [Tooltip], e.g.
/// on long-press on the kiosk's touch screen).
/// "Tasdiq kutilmoqda" pill for a child a proctor added that the admin has
/// not approved yet (they can still take the test).
class _PendingApprovalBadge extends StatelessWidget {
  const _PendingApprovalBadge();

  @override
  Widget build(BuildContext context) {
    final label = AppLocalizations.of(context)!.studentPendingBadge;
    return Tooltip(
      message: label,
      child: Container(
        key: const Key('pendingBadge'),
        constraints: const BoxConstraints(maxWidth: 150),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: context.tint(AppColors.secondaryMuted, AppColors.secondary),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.hourglass_top_rounded,
              size: 12, color: AppColors.secondary),
          const SizedBox(width: 4),
          Flexible(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: AppColors.secondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600)),
          ),
        ]),
      ),
    );
  }
}

class _AttemptStatusBadge extends StatelessWidget {
  final String attemptStatus;
  final String? nextSubjectLabel;
  const _AttemptStatusBadge(
      {required this.attemptStatus, this.nextSubjectLabel});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final IconData icon;
    final Color color;
    final String tooltip;
    switch (attemptStatus) {
      case 'completed':
        icon = Icons.check_rounded;
        color = Colors.green;
        tooltip = l10n.rosterStatusCompletedTooltip;
        break;
      case 'in_progress':
        icon = Icons.sync_rounded;
        color = Colors.amber[800]!;
        tooltip = l10n.rosterStatusInProgressTooltip;
        break;
      case 'partial':
        icon = Icons.arrow_forward_rounded;
        color = Colors.amber[800]!;
        final next = nextSubjectLabel?.trim();
        tooltip = (next == null || next.isEmpty)
            ? l10n.rosterStatusPartialTooltip
            : l10n.rosterStatusPartialNextTooltip(next);
        break;
      default:
        return const SizedBox.shrink();
    }
    return Tooltip(
      message: tooltip,
      child: Container(
        width: 19,
        height: 19,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: context.pal.surface, width: 1.5),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.35),
              blurRadius: 3,
              offset: const Offset(0, 1),
            ),
          ],
        ),
        alignment: Alignment.center,
        child: Icon(icon, size: 12, color: Colors.white),
      ),
    );
  }
}

/// Small static "O'zbek" / "Русский" language chip — shown next to a class
/// or student so a proctor never puts a student in the wrong-language test.
class DiagnosticLanguageBadge extends StatelessWidget {
  final String language; // 'uz' | 'ru'
  const DiagnosticLanguageBadge({super.key, required this.language});

  @override
  Widget build(BuildContext context) {
    final isRu = language == 'ru';
    final l10n = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: (isRu ? Colors.purple : Colors.teal).withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(100),
      ),
      child: Text(
        isRu
            ? (l10n?.languageRussian ?? 'Русский')
            : (l10n?.languageUzbek ?? "O'zbek"),
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: context.isDark
              ? (isRu ? Colors.purple.shade200 : Colors.teal.shade200)
              : (isRu ? Colors.purple.shade700 : Colors.teal.shade700),
        ),
      ),
    );
  }
}

/// Floating pill CTA, copied from student_entry_screen's bottom action bar.
/// Caller wraps this in a `Positioned` inside a `Stack`.
class DiagnosticBottomCta extends StatelessWidget {
  final String label;
  final bool enabled;
  final bool loading;
  final VoidCallback? onTap;
  const DiagnosticBottomCta({
    super.key,
    required this.label,
    required this.enabled,
    this.loading = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: enabled ? onTap : null,
            borderRadius: BorderRadius.circular(30),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              height: 56,
              decoration: BoxDecoration(
                color: enabled ? context.pal.text1 : context.pal.border,
                borderRadius: BorderRadius.circular(30),
                boxShadow: enabled
                    ? [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.3),
                          blurRadius: 32,
                          offset: const Offset(0, 16),
                        ),
                      ]
                    : [],
              ),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 16),
                      child: Text(
                        label,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          // The pill is near-white on dark.
                          color: !context.isDark
                              ? Colors.white
                              : (enabled
                                  ? context.pal.surface
                                  : context.pal.ink2),
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                        ),
                      ),
                    ),
                  ),
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: enabled
                          ? AppColors.brand
                          : (context.isDark
                              ? context.pal.hover
                              : Colors.grey.shade400),
                      shape: BoxShape.circle,
                    ),
                    child: loading
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.arrow_forward_rounded,
                            size: 16, color: Colors.white),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Small "showing cached/stale data" indicator for the kiosk roster/school
/// screens — shown only when a live fetch failed and cached data is being
/// rendered instead (see DiagnosticKioskApi's cache-fallback + the screens'
/// `_fromCache` flag). Never shown while the live fetch is working.
class DiagnosticOfflineBadge extends StatelessWidget {
  /// False when the cache was used because the server answered 429/5xx (we are
  /// online): neutral "saved list" wording instead of "offline".
  final bool offline;
  const DiagnosticOfflineBadge({super.key, this.offline = true});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.cloud_off_rounded, size: 16, color: Colors.amber),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              offline
                  ? l10n.diagnosticOfflineCached
                  : l10n.diagnosticServerBusyCached,
              style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.amber),
            ),
          ),
        ],
      ),
    );
  }
}

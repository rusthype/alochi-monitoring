// lib/features/diagnostic/screens/diagnostic_class_select_screen.dart
//
// Diagnostic kiosk flow — step 2: pick the class within the chosen school.
// Same step-indicator/pill-grid pattern as diagnostic_school_select_screen.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import '../../../core/api/api_error_text.dart';
import '../../../shared/theme/app_palette.dart';
import '../../../shared/theme/app_theme.dart';
import '../data/diagnostic_kiosk_api.dart';
import '../providers/diagnostic_locale_provider.dart';
import '../widgets/diagnostic_widgets.dart';

/// Natural sort comparator: '1-A' < '2-A' < '9-A' < '10-A' < '11-B', not ASCII order.
int compareClassLabels(String a, String b) {
  final regExp = RegExp(r'(\d+|\D+)');
  final matchesA = regExp.allMatches(a).map((m) => m.group(0)!).toList();
  final matchesB = regExp.allMatches(b).map((m) => m.group(0)!).toList();

  for (int i = 0; i < matchesA.length && i < matchesB.length; i++) {
    final partA = matchesA[i];
    final partB = matchesB[i];
    final numA = int.tryParse(partA);
    final numB = int.tryParse(partB);
    if (numA != null && numB != null) {
      final comp = numA.compareTo(numB);
      if (comp != 0) return comp;
    } else {
      final comp = partA.toLowerCase().compareTo(partB.toLowerCase());
      if (comp != 0) return comp;
    }
  }
  return matchesA.length.compareTo(matchesB.length);
}

class DiagnosticClassSelectScreen extends ConsumerStatefulWidget {
  final String schoolId;
  final String schoolName;
  final String schoolCode;

  const DiagnosticClassSelectScreen({
    super.key,
    required this.schoolId,
    required this.schoolName,
    this.schoolCode = '',
  });

  @override
  ConsumerState<DiagnosticClassSelectScreen> createState() =>
      _DiagnosticClassSelectScreenState();
}

class _DiagnosticClassSelectScreenState
    extends ConsumerState<DiagnosticClassSelectScreen> {
  bool _loading = true;
  Object? _error;
  List<Map<String, dynamic>> _classes = [];
  bool _fromCache = false;
  bool _cacheOffline = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (classes, fromCache) =
          await diagnosticKioskApi.listClasses(widget.schoolId);
      if (!mounted) return;
      classes.sort((a, b) => compareClassLabels(
          (a['class_label'] ?? '').toString(),
          (b['class_label'] ?? '').toString()));
      setState(() {
        _classes = classes;
        _fromCache = fromCache;
        _cacheOffline = diagnosticKioskApi.lastFallbackWasOffline;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  void _selectClass(String classLabel, String language,
      {bool hasWebTest = false, String webTestKey = ''}) {
    final langCode = language.toLowerCase().trim() == 'ru' ? 'ru' : 'uz';
    ref.read(diagnosticLocaleProvider.notifier).setLocale(Locale(langCode));
    context.push('/diagnostic_student_select', extra: {
      'schoolId': widget.schoolId,
      'schoolName': widget.schoolName,
      'schoolCode': widget.schoolCode,
      'classLabel': classLabel,
      'language': language,
      'hasWebTest': hasWebTest,
      'webTestKey': webTestKey,
    });
  }

  void _showNoTests(AppLocalizations l10n) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(l10n.diagnosticClassWithoutTests),
        duration: const Duration(seconds: 6),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final hasMultipleLanguages = _classes
            .map((c) => (c['language'] ?? 'uz').toString().toLowerCase())
            .toSet()
            .length >
        1;
    return Scaffold(
      backgroundColor: context.pal.bg,
      body: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : SingleChildScrollView(
                      padding: const EdgeInsets.only(
                          top: 90, bottom: 40, left: 16, right: 16),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 768),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              DiagnosticStepIndicator(l10n.diagnosticStep(2)),
                              const SizedBox(height: 12),
                              Text(
                                l10n.diagnosticSelectClass,
                                style: TextStyle(
                                  fontSize: 32,
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: -0.5,
                                  color: context.pal.text1,
                                ),
                              ),
                              const SizedBox(height: 24),
                              if (_error == null && _fromCache)
                                DiagnosticOfflineBadge(
                                    offline: _cacheOffline),
                              if (_error != null) ...[
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: context.tint(
                                        AppColors.errorMuted, AppColors.error),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                        color: AppColors.error
                                            .withValues(alpha: 0.2)),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(Icons.warning_rounded,
                                          color: AppColors.error, size: 20),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                            localizedApiError(l10n, _error!),
                                            style: TextStyle(
                                                color: context.isDark
                                                    ? AppColors.dangerBorder
                                                    : AppColors.error,
                                                fontSize: 14,
                                                fontWeight: FontWeight.w500)),
                                      ),
                                      TextButton(
                                        onPressed: _load,
                                        child: Text(l10n.retry),
                                      ),
                                    ],
                                  ),
                                ),
                              ] else if (_classes.isEmpty)
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 40),
                                  child: Text(
                                    l10n.diagnosticNoClasses,
                                    style: TextStyle(
                                        fontSize: 16, color: context.pal.ink3),
                                  ),
                                )
                              else
                                Wrap(
                                  spacing: 12,
                                  runSpacing: 12,
                                  children: _classes.map((c) {
                                    final classLabel =
                                        (c['class_label'] ?? '').toString();
                                    final language =
                                        (c['language'] ?? 'uz').toString();
                                    final hasWebTest =
                                        c['has_web_test'] == true;
                                    final webTestKey =
                                        (c['web_test_key'] ?? '').toString();
                                    final isRu = language.toLowerCase() == 'ru';
                                    final showBadge =
                                        hasMultipleLanguages || isRu;
                                    // Offline pack without tests for this
                                    // class's grade: dimmed, never opened.
                                    final noTests = c['no_tests'] == true;
                                    return Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Opacity(
                                          opacity: noTests ? 0.45 : 1,
                                          child: DiagnosticPillButton(
                                            label: classLabel,
                                            isSelected: false,
                                            onTap: noTests
                                                ? () => _showNoTests(l10n)
                                                : () => _selectClass(
                                                    classLabel, language,
                                                    hasWebTest: hasWebTest,
                                                    webTestKey: webTestKey),
                                          ),
                                        ),
                                        if (showBadge) ...[
                                          const SizedBox(width: 6),
                                          DiagnosticLanguageBadge(
                                              language: language),
                                        ],
                                        if (hasWebTest) ...[
                                          const SizedBox(width: 6),
                                          const Icon(Icons.public_rounded,
                                              size: 16, color: AppColors.brand),
                                        ],
                                      ],
                                    );
                                  }).toList(),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
            Positioned(
              top: 16,
              left: 16,
              right: 16,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 600),
                  child: DiagnosticTopBar(
                    title: widget.schoolName,
                    // Default DiagnosticTopBar fallback is
                    // `canPop() ? pop() : go('/')`. Normally this screen is
                    // reached via a push from session_setup, so canPop() is
                    // true and the default just pops back to the PIN screen
                    // -- fine, untouched below. But diagnostic_student_select
                    //_screen.dart's own Ortga fallback (post-finish, when the
                    // operator lands here via go_router's stack-resetting
                    // `go()`) now reaches this screen the same way, so
                    // canPop() is false here too. In that case fall through
                    // to school_select instead of the generic '/' home --
                    // same pattern as student_select's own fallback.
                    onBack: () {
                      if (context.canPop()) {
                        context.pop();
                      } else {
                        context.go('/diagnostic_school_select');
                      }
                    },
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

// lib/features/session/exam_code_screen.dart
//
// "Test oynasi kodi": the proctor types the school's 8-char exam-window code
// once; the server answers with a signed proof that ExamProofStore keeps (the
// code itself is never stored or logged). Pushed by session_setup_screen after
// the school PIN when no valid proof for the school is stored; pops `true`
// to continue (verified OR "Keyinroq" = skipped) and null on Back.
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api/api_client.dart';
import '../../core/api/api_error_text.dart';
import '../../core/security/exam_proof_store.dart';
import '../../shared/theme/app_palette.dart';
import '../../shared/theme/app_theme.dart';
import '../../shared/widgets/pill_top_bar.dart';

const int kExamCodeLength = 8;

// Cyrillic letter -> Latin letter printed on the same physical key (ЙЦУКЕН).
// Ў and Қ are the Uzbek Cyrillic layout's letters on the O and S keys; its
// other letters sit where the Russian ones do.
const String _cyrillicKeys = 'ЙЦУКЕНГШЩЗФЫВАПРОЛДЯЧСМИТЬЎҚ';
const String _latinKeys = 'QWERTYUIOPASDFGHJKLZXCVBNMOS';

/// Upper-cases, reads Cyrillic as the Latin letter on the same key (the teacher
/// forgot to switch the layout), and drops everything that is not a letter or digit (a pasted
/// "abcd-2345" or "ABCD 2345" becomes ABCD2345), capped at [kExamCodeLength].
class ExamCodeFormatter extends TextInputFormatter {
  const ExamCodeFormatter();

  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    var t = newValue.text.toUpperCase().split('').map((c) {
      final i = _cyrillicKeys.indexOf(c);
      return i < 0 ? c : _latinKeys[i];
    }).join();
    t = t.replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (t.length > kExamCodeLength) t = t.substring(0, kExamCodeLength);
    return TextEditingValue(
      text: t,
      selection: TextSelection.collapsed(offset: t.length),
    );
  }
}

class ExamCodeScreen extends StatefulWidget {
  const ExamCodeScreen({
    super.key,
    required this.schoolId,
    required this.schoolCode,
    required this.schoolLabel,
    this.redeem,
    this.store,
  });

  final String schoolId;
  final String schoolCode;
  final String schoolLabel;

  /// Test seams; default: the real server and the protected store.
  final Future<ExamProof?> Function(String code)? redeem;
  final ExamProofStore? store;

  @override
  State<ExamCodeScreen> createState() => _ExamCodeScreenState();
}

class _ExamCodeScreenState extends State<ExamCodeScreen> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  String? _err;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _canSubmit => _ctrl.text.length == kExamCodeLength && !_busy;

  String _errorText(AppLocalizations l10n, Object e) {
    if (e is ApiException) {
      final transport = e.statusCode == 0 ||
          e.code == kApiNetwork ||
          e.code == kApiTimeout ||
          e.code == kApiTls;
      if (transport) return l10n.examCodeNeedsInternet;
      if (e.code != kApiBadResponse) {
        if (e.statusCode == 400) return l10n.examCodeInvalid;
        if (e.statusCode == 429) return l10n.examCodeTooMany;
      }
    }
    return localizedApiError(l10n, e);
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final redeem = widget.redeem ?? onlineApi.redeemExamWindow;
      final proof = await redeem(_ctrl.text);
      if (!mounted) return;
      if (proof == null) {
        setState(() => _err = l10n.serverErrorRetry);
        return;
      }
      if (!proof.matches(
          schoolId: widget.schoolId, schoolCode: widget.schoolCode)) {
        // Another school's code: refused, nothing is stored.
        setState(() => _err = l10n.examCodeOtherSchool);
        return;
      }
      await (widget.store ?? ExamProofStore.instance).save(proof);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      // Only the type: neither the code nor the answer may reach a log.
      debugPrint('ExamCodeScreen: redeem failed (${e.runtimeType})');
      if (mounted) setState(() => _err = _errorText(l10n, e));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        // The field is disabled while the request runs and the click on the
        // button moves focus away: give the field the focus back so the next
        // code can be typed straight away (nothing to refocus after a pop).
        if (_err != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _focus.requestFocus();
          });
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final pal = AppPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isSmall = MediaQuery.of(context).size.width < 800;
    final hairline = isDark ? pal.border : Colors.black.withValues(alpha: 0.05);
    return Scaffold(
      backgroundColor: pal.pageBg,
      body: SafeArea(
        child: Stack(
          children: [
            Positioned(
              top: isSmall ? 16 : 24,
              left: 16,
              right: 16,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 600),
                  child: PillTopBar(
                    title: l10n.examCodeTitle,
                    onBack: () => Navigator.of(context).maybePop(),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              top: isSmall ? 80 : 100,
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                    horizontal: isSmall ? 16 : 24, vertical: 24),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 600),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          l10n.examCodeTitle,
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
                          l10n.examCodeInstruction,
                          style: TextStyle(
                            fontWeight: FontWeight.w500,
                            fontSize: 15,
                            height: 1.5,
                            color: pal.stone,
                          ),
                        ),
                        const SizedBox(height: 24),
                        Container(
                          padding: const EdgeInsets.all(20),
                          decoration: BoxDecoration(
                            color: pal.surface,
                            borderRadius: BorderRadius.circular(24),
                            border: Border.all(color: hairline),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (widget.schoolLabel.isNotEmpty) ...[
                                Row(
                                  children: [
                                    const Icon(Icons.school_rounded,
                                        color: AppColors.accent, size: 20),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        widget.schoolLabel,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 16,
                                          color: pal.charcoal,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 16),
                              ],
                              Container(
                                decoration: BoxDecoration(
                                  color: pal.pageBg,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: _focus.hasFocus
                                        ? AppColors.accent
                                            .withValues(alpha: 0.5)
                                        : hairline,
                                  ),
                                ),
                                child: TextField(
                                  key: const Key('examCodeField'),
                                  controller: _ctrl,
                                  focusNode: _focus,
                                  autofocus: true,
                                  enabled: !_busy,
                                  autocorrect: false,
                                  enableSuggestions: false,
                                  textCapitalization:
                                      TextCapitalization.characters,
                                  textAlign: TextAlign.center,
                                  inputFormatters: const [ExamCodeFormatter()],
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 22,
                                    letterSpacing: 6.0,
                                    color: pal.charcoal,
                                  ),
                                  decoration: InputDecoration(
                                    hintText: l10n.examCodeHint,
                                    hintStyle: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14,
                                      letterSpacing: 0,
                                      color: pal.stone.withValues(
                                          alpha: isDark ? 0.75 : 0.5),
                                    ),
                                    filled: isDark ? false : null,
                                    border: InputBorder.none,
                                    enabledBorder:
                                        isDark ? InputBorder.none : null,
                                    focusedBorder:
                                        isDark ? InputBorder.none : null,
                                    disabledBorder:
                                        isDark ? InputBorder.none : null,
                                    contentPadding: const EdgeInsets.symmetric(
                                        vertical: 16),
                                  ),
                                  // Only on a text change: refocusing moves
                                  // the selection and must keep the error.
                                  onChanged: (_) {
                                    if (_err != null) {
                                      setState(() => _err = null);
                                    }
                                  },
                                  onSubmitted: (_) => _submit(),
                                ),
                              ),
                              if (_err != null) ...[
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    const Icon(Icons.error_outline_rounded,
                                        color: AppColors.err, size: 16),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        _err!,
                                        key: const Key('examCodeError'),
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 12,
                                          color: AppColors.err,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                              const SizedBox(height: 20),
                              FilledButton(
                                key: const Key('examCodeConfirm'),
                                onPressed: _canSubmit ? _submit : null,
                                style: FilledButton.styleFrom(
                                  backgroundColor: pal.charcoal,
                                  foregroundColor: pal.surface,
                                  minimumSize: const Size.fromHeight(48),
                                  shape: const StadiumBorder(),
                                ),
                                child: _busy
                                    ? SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2, color: pal.surface),
                                      )
                                    : Text(l10n.confirmBtn),
                              ),
                              const SizedBox(height: 8),
                              TextButton(
                                key: const Key('examCodeLater'),
                                onPressed: _busy
                                    ? null
                                    : () => Navigator.of(context).pop(true),
                                style: TextButton.styleFrom(
                                  foregroundColor: pal.charcoal,
                                  minimumSize: const Size.fromHeight(44),
                                ),
                                child: Text(l10n.examCodeLaterBtn),
                              ),
                              const SizedBox(height: 4),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(Icons.info_rounded,
                                      color: AppColors.accent
                                          .withValues(alpha: 0.7),
                                      size: 16),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      l10n.examCodeLaterNote,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w500,
                                        fontSize: 12,
                                        color: pal.stone,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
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

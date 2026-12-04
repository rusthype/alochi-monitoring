// lib/features/diagnostic/screens/diagnostic_student_select_screen.dart
//
// Diagnostic kiosk flow — step 3: search + 2-col avatar-card grid + floating
// CTA, pattern copied (never imported) from
// lib/features/session/student_entry_screen.dart. Shows ALL candidates in
// the class regardless of finished status (decision #5 in the plan) — a
// repeat attempt surfaces the CAT engine's own "already finished" error.
// `parent_phone` is never requested/rendered here (the backend never sends
// it for this endpoint).
import 'dart:async';
import 'dart:math' as math;
import 'package:connectivity_plus/connectivity_plus.dart' show ConnectivityResult;
import '../../../core/network/connectivity_edges.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import '../../../core/api/api_client.dart' show ApiException;
import '../../../core/api/api_error_text.dart';
import '../../../core/models/add_student.dart';
import '../../../shared/widgets/add_student_dialog.dart';
import '../../../shared/theme/app_palette.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../core/offline/lan_client_session.dart' show isOfflineModeOpen;
import '../../../core/offline/offline_session.dart';
import '../data/diagnostic_kiosk_api.dart';
import '../data/diagnostic_prefetch_cache.dart';
import '../utils/diagnostic_image_prefetch.dart';
import '../widgets/diagnostic_widgets.dart';
import '../../../core/utils/student_name_formatter.dart';

/// Fixed contract with the alochi-unit-tests Vercel frontend's
/// `/kiosk-entry` route: it reads `code` (an opaque exchange code, per the
/// S-003 fix) off the query string, redeems it for a token itself, and
/// auto-logs the student in.
const String _kWebTestEntryUrl =
    'https://alochi-unit-tests.vercel.app/kiosk-entry';

/// `_peekAndCache`ning ichki natijasi — status-hisoblash uchun.
enum _PeekOutcome { cached, skippedCat, failed }

/// `_peekAndCache` retry jadvali — bitta tranzit tarmoq/429 xatosi butun
/// sinfni "error" qilib ko'rsatmasligi uchun (real maktab operatori "yarim
/// sinfda error bo'ldi" deb xabar bergan, 2026-09-20 — sequential bulk
/// prefetch'da bitta uzilish keyingi bir nechta o'quvchiga ham ta'sir
/// qilishi mumkin edi, chunki hech qanday avtomatik retry yo'q edi).
/// Jami 3 ta urinish (bu ro'yxat + boshlang'ich urinish). Flat backoff — bu
/// repo'da hali Retry-After header ishlatilmagan (grep tasdiqlangan), shuning
/// uchun 429 uchun ham xuddi shu jadval yetarli.
const _peekRetryDelays = [
  Duration(milliseconds: 500),
  Duration(milliseconds: 1500),
];

/// Localized full subject label for the roster's "partial" attempt-status
/// badge (`next_subject` from `KioskStudentListView`). Deliberately NOT
/// imported from diagnostic_test_runner_screen.dart's own `_subjectLabel` —
/// this kiosk flow's own convention (see this file's header comment) is to
/// copy small per-screen helpers rather than share them.
String _subjectLabel(AppLocalizations l10n, String subject) {
  switch (subject) {
    case 'math':
      return l10n.mathSubjectFull;
    case 'english':
      return l10n.englishSubjectFull;
    default:
      return subject;
  }
}

class DiagnosticStudentSelectScreen extends StatefulWidget {
  final String schoolId;
  final String schoolName;
  final String schoolCode;
  final String classLabel;
  final String language;
  final bool hasWebTest;
  final String webTestKey;

  /// Test-only overrides — default to the real [diagnosticKioskApi] methods.
  /// Mirrors the *Override convention already used in
  /// diagnostic_test_runner_screen.dart, extended to this screen so the
  /// Task 2 background-prefetch-on-tap flow (and the Task 1 Enter shortcut
  /// that depends on a selected student) is testable without real HTTP.
  final Future<(List<Map<String, dynamic>>, bool)> Function(
      String schoolId, String classLabel)? listStudentsOverride;
  final Future<Map<String, dynamic>> Function(int grade, {String language})?
      availableSubjectsOverride;
  final Future<Map<String, dynamic>> Function(
      {required String attemptId,
      required String subject})? peekSubjectOverride;

  /// Test-only override for the connectivity stream — lets tests inject a
  /// fake stream instead of the real `Connectivity()` plugin, which doesn't
  /// work in the test environment. Mirrors the same convention in
  /// diagnostic_test_runner_screen.dart.
  final Stream<List<ConnectivityResult>>? connectivityStreamOverride;

  /// Test-only override of the "Bola qo'shish" server call; defaults to
  /// [diagnosticKioskApi.addStudent] for this school/class/language.
  final Future<AddStudentResult> Function(AddStudentDraft draft,
      {required bool confirmNew})? addStudentOverride;

  const DiagnosticStudentSelectScreen({
    super.key,
    required this.schoolId,
    required this.schoolName,
    this.schoolCode = '',
    required this.classLabel,
    required this.language,
    this.hasWebTest = false,
    this.webTestKey = '',
    this.listStudentsOverride,
    this.availableSubjectsOverride,
    this.peekSubjectOverride,
    this.connectivityStreamOverride,
    this.addStudentOverride,
  });

  @override
  State<DiagnosticStudentSelectScreen> createState() =>
      _DiagnosticStudentSelectScreenState();
}

class _DiagnosticStudentSelectScreenState
    extends State<DiagnosticStudentSelectScreen> {
  bool _loading = true;
  bool _starting = false;
  Object? _error;
  List<Map<String, dynamic>> _students = [];
  bool _fromCache = false;
  bool _cacheOffline = true;
  Map<String, dynamic>? _selected;
  final _searchCtrl = TextEditingController();
  String _query = '';

  /// Keyboard-focus node for the Enter/NumpadEnter shortcut (Task 1) — must
  /// be focused for `CallbackShortcuts` bindings to fire.
  final _focusNode = FocusNode();

  /// Task 2: every subject's `kiosk/peek/` result for the currently-tapped
  /// student's attempt, keyed by `attempt_id` then subject — threaded into
  /// `DiagnosticTestRunnerScreen.prefetchedSubjects` on start so even the
  /// FIRST subject can begin from a warm cache. Peek is side-effect-free
  /// (see diagnostic_kiosk_api.dart), so unlike a real start-attempt call it
  /// is safe to fire for every subject up front, not just the current one.
  /// Hoisted into [DiagnosticPrefetchCache] (app-process-lifetime singleton)
  /// instead of a plain field — `diagnostic_finished_screen.dart`'s
  /// `context.go('/')` resets the whole go_router stack on every single
  /// student finish, which would otherwise destroy this State object (and
  /// silently wipe a bulk "download whole class" pass) the moment the FIRST
  /// student completes their test.
  Map<String, Map<String, Map<String, dynamic>>> get _peekCache =>
      DiagnosticPrefetchCache.instance.peekCache;

  /// The exact subject list `_prefetchSubjectsForStudent` already resolved
  /// via `availableSubjects`, keyed by attempt_id — threaded into
  /// `DiagnosticTestRunnerScreen.prefetchedAllSubjects` so a fresh attempt
  /// can start from the cached [_peekCache] package even when the runner's
  /// own live `availableSubjects` re-fetch fails offline (see that screen's
  /// `_bootstrap` catch block).
  Map<String, List<String>> get _allSubjectsCache =>
      DiagnosticPrefetchCache.instance.allSubjectsCache;

  /// `availableSubjects(grade, language)` result cache, keyed by
  /// `"grade|language"` — shared across every student in the class instead
  /// of re-fetched per student (see [DiagnosticPrefetchCache.
  /// subjectsByGradeLanguage] doc for the 2026-09-20 incident this fixes).
  Map<String, Map<String, dynamic>> get _subjectsByGradeLanguage =>
      DiagnosticPrefetchCache.instance.subjectsByGradeLanguage;

  /// Task: har bir o'quvchining fixed-variant fanlari bo'yicha offline-
  /// tayyorlik holati. Yozuv yo'q = hali umuman urinilmagan (belgi
  /// ko'rsatilmaydi).
  Map<String, StudentPrefetchStatus> get _studentStatus =>
      DiagnosticPrefetchCache.instance.studentStatus;

  /// Shu o'quvchida kamida bitta CAT/adaptiv (fixed_variant==false) fan
  /// borligi — status-hisobiga kirmaydi, alohida neytral belgi bilan
  /// ko'rsatiladi.
  Map<String, bool> get _studentHasOnlineOnlySubject =>
      DiagnosticPrefetchCache.instance.studentHasOnlineOnlySubject;

  /// Har bir o'quvchining joriy prefetch operatsiyasi — "Boshlash" tugmasi
  /// va bulk-yuklash shu Future'ni kutishi mumkin (status enumning o'zi
  /// kutilmaydigan, shuning uchun alohida saqlanadi).
  final Map<String, Future<void>> _prefetchInFlight = {};

  bool _prefetchingAll = false;
  int _prefetchedCount = 0;
  bool _waitingForPrefetch = false;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(() {
      setState(() => _query = _searchCtrl.text.trim().toLowerCase());
    });
    _load();
    _armConnectivityRefresh();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _focusNode.dispose();
    _connectivitySub?.cancel();
    super.dispose();
  }

  /// Reuses diagnostic_test_runner_screen.dart's `_armBootstrapAutoRetry`
  /// connectivity-listener pattern — the roster can load from a stale local
  /// cache while offline (see `_load()`'s `fromCache` flag /
  /// `DiagnosticOfflineBadge`), and without this, that "Офлайн" banner
  /// stays stuck showing forever even after the network actually comes
  /// back, since nothing else ever re-triggers `_load()`. Unlike the
  /// runner's one-shot version, this keeps listening for the screen's
  /// whole lifetime (network can flap more than once while an operator
  /// lingers here) and only re-fetches when currently showing stale data
  /// or an error — a clean load has nothing to refresh.
  void _armConnectivityRefresh() {
    final stream = widget.connectivityStreamOverride ??
        connectivityChanges();
    _connectivitySub = stream.listen((results) {
      final online = results.isNotEmpty &&
          results.any((r) => r != ConnectivityResult.none);
      if (online && mounted && (_fromCache || _error != null)) {
        _load();
      }
    });
  }

  /// Task 2: background, best-effort warm-up fired the moment a student
  /// card is tapped — never awaited by the tap handler, never surfaces an
  /// error to the UI. Peeks EVERY subject the student's grade actually has
  /// (via `availableSubjects`, the same call the runner screen's own
  /// `_bootstrap` makes) and caches only the fixed-variant ones (a `false`
  /// `fixed_variant` means nothing to prefetch for that subject).
  Future<void> _prefetchSubjectsForStudent(Map<String, dynamic> student) async {
    final attemptId = (student['attempt_id'] ?? '').toString();
    if (attemptId.isEmpty) return;
    final grade =
        (student['session_grade'] as num?)?.toInt() ?? _gradeFromClassLabel();
    if (mounted) {
      setState(() => _studentStatus[attemptId] = StudentPrefetchStatus.loading);
    }
    try {
      // Per-student test language (a mixed uz+ru class); falls back to the
      // class language when the row carries none.
      final lang = diagnosticStudentLanguage(student, widget.language);
      final subjectsCacheKey = '$grade|$lang';
      var subjectsResp = _subjectsByGradeLanguage[subjectsCacheKey];
      if (subjectsResp == null) {
        final availableSubjects = widget.availableSubjectsOverride ??
            diagnosticKioskApi.availableSubjects;
        subjectsResp = await availableSubjects(grade, language: lang);
        _subjectsByGradeLanguage[subjectsCacheKey] = subjectsResp;
      }
      final subjects = (subjectsResp['subjects'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const <String>[];
      _allSubjectsCache[attemptId] = subjects;
      var cachedCount = 0;
      var anyFailed = false;
      var anyOnlineOnly = false;
      // Ketma-ket (parallel emas) — 20-30 o'quvchilik sinf uchun bulk-
      // yuklashda tarmoq/throttle xavfini oshirmaslik uchun ataylab shunday
      // (avvalgi seansda tasdiqlangan qaror).
      for (final subject in subjects) {
        final outcome = await _peekAndCache(attemptId, subject);
        switch (outcome) {
          case _PeekOutcome.cached:
            cachedCount++;
            break;
          case _PeekOutcome.skippedCat:
            anyOnlineOnly = true;
            break;
          case _PeekOutcome.failed:
            anyFailed = true;
            break;
        }
      }
      if (mounted) {
        setState(() {
          _studentHasOnlineOnlySubject[attemptId] = anyOnlineOnly;
          if (anyFailed) {
            _studentStatus[attemptId] = StudentPrefetchStatus.error;
          } else if (cachedCount > 0) {
            _studentStatus[attemptId] = StudentPrefetchStatus.ready;
          } else {
            // Fanlarning barchasi CAT/adaptiv — hech narsa keshlanmadi,
            // "tayyor" deb da'vo qilib bo'lmaydi.
            _studentStatus.remove(attemptId);
          }
        });
      }
    } catch (e) {
      debugPrint('Diagnostic subject-prefetch (availableSubjects) failed: $e');
      if (mounted) {
        setState(() => _studentStatus[attemptId] = StudentPrefetchStatus.error);
      }
    }
  }

  /// Header'dagi "Barcha testlarni yuklash" tugmasi — joriy (qidiruv bilan
  /// filtrlangan) ro'yxat bo'yicha KETMA-KET (parallel emas — throttle
  /// xavfsizligi) har bir hali `ready` bo'lmagan o'quvchini prefetch qiladi.
  Future<void> _prefetchAllStudents() async {
    if (_prefetchingAll) return;
    final targets = _filtered;
    setState(() {
      _prefetchingAll = true;
      _prefetchedCount = 0;
    });
    for (final student in targets) {
      final attemptId = (student['attempt_id'] ?? '').toString();
      if (attemptId.isEmpty) {
        if (mounted) setState(() => _prefetchedCount++);
        continue;
      }
      if (_studentStatus[attemptId] != StudentPrefetchStatus.ready) {
        final future = _prefetchSubjectsForStudent(student);
        _prefetchInFlight[attemptId] = future;
        await future;
      }
      if (mounted) setState(() => _prefetchedCount++);
    }
    if (mounted) setState(() => _prefetchingAll = false);
  }

  Future<_PeekOutcome> _peekAndCache(String attemptId, String subject) async {
    for (var attempt = 0;; attempt++) {
      try {
        final peekSubject =
            widget.peekSubjectOverride ?? diagnosticKioskApi.peekSubject;
        final resp = await peekSubject(attemptId: attemptId, subject: subject);
        if (resp['fixed_variant'] == false) return _PeekOutcome.skippedCat;
        _peekCache.putIfAbsent(attemptId, () => {})[subject] = resp;
        final questions = (resp['questions'] as List?)
            ?.whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        if (questions != null && questions.isNotEmpty) {
          unawaited(prefetchDiagnosticImages(questions));
        }
        return _PeekOutcome.cached;
      } catch (e) {
        if (attempt >= _peekRetryDelays.length) {
          debugPrint('Diagnostic peek prefetch for "$subject" failed after '
              '${_peekRetryDelays.length + 1} attempts: $e');
          return _PeekOutcome.failed;
        }
        await Future.delayed(_peekRetryDelays[attempt]);
      }
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final override = widget.listStudentsOverride;
      final (students, fromCache) = override != null
          ? await override(widget.schoolId, widget.classLabel)
          : await diagnosticKioskApi.listStudents(
              widget.schoolId, widget.classLabel,
              language: widget.language);
      if (!mounted) return;
      setState(() {
        _students = students;
        _fromCache = fromCache;
        _cacheOffline = diagnosticKioskApi.lastFallbackWasOffline;
        _loading = false;
        final selectedId = _selected != null
            ? (_selected!['attempt_id'] ?? '').toString()
            : '';
        if (selectedId.isNotEmpty) {
          _selected = students.cast<Map<String, dynamic>?>().firstWhere(
                (s) => (s?['attempt_id'] ?? '').toString() == selectedId,
                orElse: () => null,
              );
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  /// Order- and script-insensitive token key so "Aliyev Ali" matches a
  /// candidate "Ali Aliyev" (and Cyrillic spellings of the same name).
  static String _nameKey(String raw) {
    final tokens = cyrillicToLatinUzbek(raw)
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList()
      ..sort();
    return tokens.join(' ');
  }

  void _selectRow(Map<String, dynamic> row) {
    setState(() {
      _selected = row;
      _searchCtrl.clear();
      _query = '';
    });
    final attemptId = (row['attempt_id'] ?? '').toString();
    final future = _prefetchSubjectsForStudent(row);
    if (attemptId.isNotEmpty) _prefetchInFlight[attemptId] = future;
    unawaited(future);
  }

  /// "Bola qo'shish": a created child arrives as a pending attempt row and is
  /// selected like any tapped student; "Bu shumi?" -> yes selects the existing
  /// roster row (matched by name — the diagnostic roster has attempts, not
  /// student ids) or, if that child sits in another class, says where.
  Future<void> _addStudent() async {
    final outcome = await showAddStudentDialog(
      context,
      onSubmit: widget.addStudentOverride ??
          (draft, {required confirmNew}) => diagnosticKioskApi.addStudent(
                schoolId: widget.schoolId,
                classLabel: widget.classLabel,
                language: widget.language,
                draft: draft,
                confirmNew: confirmNew,
              ),
    );
    if (outcome == null || !mounted) return;
    switch (outcome) {
      case AddStudentCreated(:final result):
        final row = result.toDiagnosticRow();
        final exists = _students
            .any((s) => (s['attempt_id'] ?? '').toString() == result.id);
        if (!exists) setState(() => _students = [..._students, row]);
        _selectRow(exists
            ? _students.firstWhere(
                (s) => (s['attempt_id'] ?? '').toString() == result.id)
            : row);
      case AddStudentUseExisting(:final student):
        final key = _nameKey(student.name);
        // Backend candidates carry the roster `attempt_id`; name is the
        // fallback for older backends.
        final match = _students.cast<Map<String, dynamic>?>().firstWhere(
              (s) => student.attemptId.isNotEmpty
                  ? (s?['attempt_id'] ?? '').toString() == student.attemptId
                  : _nameKey((s?['student_name'] ?? '').toString()) == key,
              orElse: () => null,
            );
        if (match != null) {
          _selectRow(match);
        } else {
          final l10n = AppLocalizations.of(context)!;
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(l10n.addStudentCandidateOtherClass(
                student.name,
                student.groupName.isNotEmpty
                    ? student.groupName
                    : l10n.gradeClass(student.grade))),
            duration: const Duration(seconds: 6),
          ));
        }
    }
  }

  List<Map<String, dynamic>> get _filtered {
    if (_query.isEmpty) return _students;
    final query = cyrillicToLatinUzbek(_query).toLowerCase();
    return _students
        .where((s) => cyrillicToLatinUzbek((s['student_name'] ?? '').toString())
            .toLowerCase()
            .contains(query))
        .toList();
  }

  /// Grade is derived from the class label's leading digits (e.g. "4-A" → 4).
  int _gradeFromClassLabel() {
    final match = RegExp(r'^(\d+)').firstMatch(widget.classLabel);
    return int.tryParse(match?.group(1) ?? '') ?? 1;
  }

  Future<void> _start() async {
    final s = _selected;
    if (s == null || _waitingForPrefetch) return;
    final attemptId = (s['attempt_id'] ?? '').toString();
    if (_studentStatus[attemptId] == StudentPrefetchStatus.loading) {
      final inFlight = _prefetchInFlight[attemptId];
      if (inFlight != null) {
        setState(() => _waitingForPrefetch = true);
        // Himoya-таймаut — tarmoq osilib qolsa ham "Boshlash" abadiy
        // bloklanmasin (runner ekranining o'z _bootstrap zaxira yo'li
        // baribir ishlaydi, prefetch tugamagan bo'lsa ham).
        await inFlight.timeout(const Duration(seconds: 5), onTimeout: () {});
        if (mounted) setState(() => _waitingForPrefetch = false);
      }
    }
    if (!mounted) return;
    // A fully finished student must not silently get a duplicate attempt.
    if (OfflinePackSession.isActive &&
        s['status'] == 'completed' &&
        !await _confirmRetake()) {
      return;
    }
    if (!mounted) return;
    if (!widget.hasWebTest) {
      _startCat(s);
      return;
    }
    final l10n = AppLocalizations.of(context)!;
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => _TestTypeSheet(l10n: l10n),
    );
    if (!mounted || choice == null) return;
    if (choice == 'web') {
      _startWebTest(s);
    } else {
      _startCat(s);
    }
  }

  Future<bool> _confirmRetake() async {
    final l10n = AppLocalizations.of(context)!;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.diagnosticRetakeTitle),
        content: Text(l10n.diagnosticRetakeBody),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(l10n.cancel)),
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(l10n.diagnosticRetakeConfirm)),
        ],
      ),
    );
    return ok == true;
  }

  /// Set when a test was launched from this roster. The finished screen
  /// returns with `go()` (same route, State reused, push-future never
  /// completes), so the router's rebuild (didUpdateWidget) is the signal: the
  /// roster then re-reads the chain and drops the previous student's selection.
  bool _attemptLaunched = false;

  void _afterAttempt() {
    // The router also rebuilds this widget when the runner is pushed on top;
    // only a roster that is the current route again has been returned to.
    if (!_attemptLaunched || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent == false) return;
    _attemptLaunched = false;
    setState(() => _selected = null);
    _load();
  }

  @override
  void didUpdateWidget(DiagnosticStudentSelectScreen old) {
    super.didUpdateWidget(old);
    if (_attemptLaunched) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _afterAttempt());
    }
  }

  void _startCat(Map<String, dynamic> s) {
    final attemptId = (s['attempt_id'] ?? '').toString();
    _attemptLaunched = true;
    context.push('/diagnostic_test_runner', extra: {
      'attemptId': attemptId,
      // Raw (unformatted) name on purpose — this flows into
      // HeartbeatService.startTest() and becomes the identity shown in the
      // live monitoring/proctoring feed. Stripping the patronymic there
      // would make same-name classmates indistinguishable to the teacher.
      // The roster card above already shows the cleaned name; the runner
      // screen formats it again for its own on-screen display.
      'studentName': (s['student_name'] ?? '').toString(),
      'grade': (s['session_grade'] as num?)?.toInt() ?? _gradeFromClassLabel(),
      'schoolCode': widget.schoolCode,
      'language': diagnosticStudentLanguage(s, widget.language),
      // Display-only, for DiagnosticHistoryDb (Task 4).
      'schoolName': widget.schoolName,
      'classLabel': widget.classLabel,
      // Carried through to DiagnosticFinishedScreen so it can navigate
      // straight back to this same class's roster instead of the kiosk root.
      'schoolId': widget.schoolId,
      'hasWebTest': widget.hasWebTest,
      'webTestKey': widget.webTestKey,
      // Task 2: whatever this student's subjects were already peeked into
      // while they sat selected on this screen (may be empty/absent if the
      // peeks are still in flight or all came back non-fixed-variant).
      'prefetchedSubjects': _peekCache[attemptId] ?? const {},
      // Same "may still be in flight" caveat as prefetchedSubjects above —
      // an empty/absent list just falls back to the runner's own live fetch.
      'prefetchedAllSubjects': _allSubjectsCache[attemptId] ?? const <String>[],
    }).then((_) => _afterAttempt());
  }

  Future<void> _startWebTest(Map<String, dynamic> s) async {
    final l10n = AppLocalizations.of(context)!;
    setState(() => _starting = true);
    try {
      final exchangeCode = await diagnosticKioskApi.webTestStart(
        attemptId: (s['attempt_id'] ?? '').toString(),
        testKey: widget.webTestKey,
      );
      final uri = Uri.parse(_kWebTestEntryUrl)
          .replace(queryParameters: {'code': exchangeCode});
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(l10n.helpLinkOpenError),
          backgroundColor: AppColors.error,
        ));
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(localizedApiError(l10n, e)),
          backgroundColor: AppColors.error,
        ));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(l10n.helpLinkOpenError),
          backgroundColor: AppColors.error,
        ));
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final locale = Localizations.localeOf(context);
    final filtered = _filtered;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): () {
          if (_selected != null && !_starting && !_waitingForPrefetch) {
            _start();
          }
        },
        const SingleActivator(LogicalKeyboardKey.numpadEnter): () {
          if (_selected != null && !_starting && !_waitingForPrefetch) {
            _start();
          }
        },
      },
      child: Focus(
        autofocus: true,
        focusNode: _focusNode,
        child: Scaffold(
          backgroundColor: context.pal.bg,
          body: SafeArea(
            child: Stack(
              children: [
                Positioned.fill(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : SingleChildScrollView(
                          padding: const EdgeInsets.only(
                              top: 90, bottom: 140, left: 16, right: 16),
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 768),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  DiagnosticStepIndicator(
                                      l10n.diagnosticStep(3)),
                                  const SizedBox(height: 12),
                                  Text(
                                    l10n.diagnosticWhoTakesTest,
                                    style: TextStyle(
                                      fontSize: 32,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: -0.5,
                                      color: context.pal.text1,
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                  TextField(
                                    controller: _searchCtrl,
                                    decoration: InputDecoration(
                                      hintText: l10n.searchStudents,
                                      prefixIcon: const Icon(
                                          Icons.search_rounded,
                                          size: 20),
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  // Pack/LAN content is already local: nothing to
                                  // download. "Bola qo'shish" works in a USB pack
                                  // (local child) but not on a LAN client.
                                  if (!isOfflineModeOpen ||
                                      OfflinePackSession.isActive)
                                    Wrap(
                                      alignment: WrapAlignment.end,
                                      spacing: 8,
                                      runSpacing: 8,
                                      children: [
                                        OutlinedButton.icon(
                                          key: const Key('addStudentButton'),
                                          style: OutlinedButton.styleFrom(
                                              minimumSize: const Size(0, 44)),
                                          onPressed:
                                              _starting ? null : _addStudent,
                                          icon: const Icon(
                                              Icons.person_add_alt_1_rounded,
                                              size: 18),
                                          label: Text(l10n.addStudentButton),
                                        ),
                                        if (!isOfflineModeOpen)
                                          OutlinedButton.icon(
                                            style: OutlinedButton.styleFrom(
                                                minimumSize: const Size(0, 44)),
                                            onPressed: _prefetchingAll
                                                ? null
                                                : _prefetchAllStudents,
                                            icon: _prefetchingAll
                                                ? const SizedBox(
                                                    width: 14,
                                                    height: 14,
                                                    child:
                                                        CircularProgressIndicator(
                                                            strokeWidth: 2),
                                                  )
                                                : const Icon(
                                                    Icons
                                                        .download_for_offline_outlined,
                                                    size: 16),
                                            label: Text(_prefetchingAll
                                                ? l10n
                                                    .diagnosticDownloadAllProgress(
                                                        _prefetchedCount,
                                                        _filtered.length)
                                                : l10n
                                                    .diagnosticDownloadAllOffline),
                                          ),
                                      ],
                                    ),
                                  const SizedBox(height: 20),
                                  if (_error == null && _fromCache)
                                    DiagnosticOfflineBadge(
                                        offline: _cacheOffline),
                                  if (_error != null)
                                    Container(
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: context.tint(
                                            AppColors.errorMuted,
                                            AppColors.error),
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
                                                localizedApiError(
                                                    l10n, _error!),
                                                style: TextStyle(
                                                    color: context.isDark
                                                        ? AppColors.dangerBorder
                                                        : AppColors.error,
                                                    fontSize: 14,
                                                    fontWeight:
                                                        FontWeight.w500)),
                                          ),
                                          TextButton(
                                            onPressed: _load,
                                            child: Text(l10n.retry),
                                          ),
                                        ],
                                      ),
                                    )
                                  else if (filtered.isEmpty)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 40),
                                      child: Text(
                                        l10n.diagnosticNoStudents,
                                        style: TextStyle(
                                            fontSize: 16,
                                            color: context.pal.ink3),
                                      ),
                                    )
                                  else
                                    LayoutBuilder(
                                      builder: (context, constraints) {
                                        final isNarrow =
                                            constraints.maxWidth < 560;
                                        final cols = isNarrow ? 1 : 2;
                                        final ratio = isNarrow ? 8.4 : 4.2;
                                        final baseHeight =
                                            (constraints.maxWidth -
                                                    (cols - 1) * 8) /
                                                cols /
                                                ratio;
                                        final hasPending = filtered
                                            .any((s) => s['pending'] == true);
                                        final textScale =
                                            MediaQuery.textScalerOf(context)
                                                    .scale(14) /
                                                14;
                                        return GridView.builder(
                                          shrinkWrap: true,
                                          physics:
                                              const NeverScrollableScrollPhysics(),
                                          gridDelegate:
                                              SliverGridDelegateWithFixedCrossAxisCount(
                                            crossAxisCount: cols,
                                            mainAxisSpacing: 8,
                                            crossAxisSpacing: 8,
                                            childAspectRatio: ratio,
                                            // A pending card carries a badge
                                            // under a 2-line name: give the
                                            // grid enough height for it.
                                            mainAxisExtent: hasPending
                                                ? math.max(
                                                    baseHeight, 84 * textScale)
                                                : null,
                                          ),
                                          itemCount: filtered.length,
                                          itemBuilder: (context, index) {
                                            final student = filtered[index];
                                            final attemptId =
                                                (student['attempt_id'] ?? '')
                                                    .toString();
                                            final nextSubject =
                                                (student['next_subject'] ?? '')
                                                    .toString();
                                            return DiagnosticStudentCard(
                                              name: toDisplayScript(
                                                  formatStudentDisplayName(
                                                      (student['student_name'] ??
                                                              '')
                                                          .toString()),
                                                  locale),
                                              isSelected: _selected == student,
                                              status: _studentStatus[attemptId],
                                              hasOnlineOnlySubject:
                                                  _studentHasOnlineOnlySubject[
                                                          attemptId] ??
                                                      false,
                                              isPending:
                                                  student['pending'] == true,
                                              attemptStatus:
                                                  student['status'] as String?,
                                              nextSubjectLabel:
                                                  nextSubject.isEmpty
                                                      ? null
                                                      : _subjectLabel(
                                                          l10n, nextSubject),
                                              onRetryTap: () {
                                                final future =
                                                    _prefetchSubjectsForStudent(
                                                        student);
                                                if (attemptId.isNotEmpty) {
                                                  _prefetchInFlight[attemptId] =
                                                      future;
                                                }
                                                unawaited(future);
                                              },
                                              onTap: () {
                                                setState(
                                                    () => _selected = student);
                                                final future =
                                                    _prefetchSubjectsForStudent(
                                                        student);
                                                if (attemptId.isNotEmpty) {
                                                  _prefetchInFlight[attemptId] =
                                                      future;
                                                }
                                                unawaited(future);
                                              },
                                            );
                                          },
                                        );
                                      },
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
                        title: widget.classLabel,
                        // Default DiagnosticTopBar fallback is
                        // `canPop() ? pop() : go('/')` — but this screen is
                        // reached via diagnostic_finished_screen.dart's
                        // `context.go('/diagnostic_student_select', ...)`
                        // after every student finishes (a deliberate go_router
                        // stack RESET so the operator lands straight back on
                        // the roster instead of re-navigating school-select ->
                        // session-setup -> class-select). That reset also
                        // wipes canPop() to false, so the default fallback
                        // sent the operator all the way to the kiosk
                        // login/home screen when they pressed "Ortga" to
                        // switch classes, forcing a pincode re-entry (reported
                        // 2026-09-28). Same canPop()-first logic, just with a
                        // same-school-context fallback instead of home.
                        onBack: () {
                          if (context.canPop()) {
                            context.pop();
                          } else {
                            // go(), not push(): this screen was reached via
                            // a stack-resetting go() (see comment above), so
                            // canPop() is false. Using push() here used to
                            // leave THIS screen underneath the new
                            // class_select entry, which made class_select's
                            // own canPop()-based back button pop straight
                            // back to this same roster instead of reaching
                            // school_select -- a two-screen ping-pong loop
                            // (reported 2026-10-01). go() resets the stack
                            // again so class_select's canPop() is false too,
                            // continuing the same single-step-at-a-time
                            // fallback chain class_select now has.
                            context.go('/diagnostic_class_select', extra: {
                              'schoolId': widget.schoolId,
                              'schoolName': widget.schoolName,
                              'schoolCode': widget.schoolCode,
                            });
                          }
                        },
                      ),
                    ),
                  ),
                ),
                Positioned(
                  bottom: 20,
                  left: 20,
                  right: 20,
                  child: DiagnosticBottomCta(
                    label: l10n.diagnosticStartTest,
                    enabled:
                        _selected != null && !_starting && !_waitingForPrefetch,
                    loading: _starting || _waitingForPrefetch,
                    onTap: _start,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "CAT test" vs "Veb-test" picker, shown only for classes with
/// `has_web_test: true`. Pops `'cat'` or `'web'`.
class _TestTypeSheet extends StatelessWidget {
  final AppLocalizations l10n;
  const _TestTypeSheet({required this.l10n});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Container(
        decoration: BoxDecoration(
          color: context.pal.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: context.pal.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Text(
              l10n.diagnosticChooseTestType,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: context.pal.text1,
              ),
            ),
            const SizedBox(height: 12),
            _TestTypeOption(
              icon: Icons.bolt_rounded,
              label: l10n.diagnosticCatTestOption,
              onTap: () => Navigator.of(context).pop('cat'),
            ),
            const SizedBox(height: 8),
            _TestTypeOption(
              icon: Icons.public_rounded,
              label: l10n.diagnosticWebTestOption,
              onTap: () => Navigator.of(context).pop('web'),
            ),
          ],
        ),
      ),
    );
  }
}

class _TestTypeOption extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _TestTypeOption(
      {required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.isDark ? context.pal.muted : context.pal.pageBg,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          child: Row(
            children: [
              Icon(icon, size: 20, color: AppColors.brand),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: context.pal.text1,
                  ),
                ),
              ),
              Icon(Icons.chevron_right_rounded,
                  size: 20, color: context.pal.ink3),
            ],
          ),
        ),
      ),
    );
  }
}

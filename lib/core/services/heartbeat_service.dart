// lib/core/services/heartbeat_service.dart
import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../api/api_client.dart';
import '../network/network_info.dart';
import '../security/incident_log.dart';
import '../security/monitored_clock.dart';
import 'screen_capture_win.dart' show monitorCount;

class HeartbeatService with WidgetsBindingObserver {
  HeartbeatService._();
  static final HeartbeatService instance = HeartbeatService._();

  static const Duration _interval = Duration(seconds: 30);
  static const String _prefsKey = 'monitoring_session_id';

  /// Declared on every ping so the backend knows this build understands the
  /// `locked`/`extra_time_seconds`/`commands` reply fields (see
  /// [reconcileProctorState]) and the seat-binding `machine_id`/`mac_address`
  /// request fields — an older kiosk build that omits this list still gets
  /// served the legacy top-level `{"action":"lock"}` command instead.
  static const List<String> _capabilities = ['pause_lock', 'seat_id', 'exam_proof'];

  Timer? _timer;
  bool _started = false;
  // Persistent, per-device id (survives across app restarts) — used for
  // idle/online presence heartbeats when no test is in progress.
  String? _deviceSessionId;
  // Fresh id minted per startTest() call — each test attempt gets its own
  // MonitoringSession row, so `started_at` reflects when THIS test began
  // rather than being frozen at first-ever app launch (see
  // apps/monitoring/models.py MonitoringSession.started_at, auto_now_add).
  String? _testSessionId;
  String? get _activeSessionId => _testSessionId ?? _deviceSessionId;

  /// Public read-only surface for other features that need to tag their own
  /// telemetry (e.g. question_report_sheet.dart) with the same session id
  /// this service is already pinging under. Deliberately just a getter —
  /// never call anything here that would mutate ping/conflict/terminated
  /// state; that stays owned by [startTest]/[cancelTest]/[finishTest].
  String? get activeSessionId => _activeSessionId;

  String? _proctorToken;
  int _proctorIntervalMs = 2500;

  /// Per-session HMAC handed back by the ping response, consumed by
  /// ProctorService. Null until the first successful ping of a test session.
  String? get proctorToken => _proctorToken;
  int get proctorIntervalMs => _proctorIntervalMs;

  /// Public read-only progress surface for ProctorService (avoids
  /// duplicating question-index/total state that this service already owns).
  int? get currentQuestionIndex => _currentQuestionIndex;
  int? get totalQuestions => _totalQuestions;
  String? get currentQuestionText => _currentQuestionText;
  String? get selectedOptionText => _selectedOptionText;

  String _schoolCode = '';
  String _name = '';
  String _variant = '';
  String _testKey = '';
  String? _studentCode;
  int _tabSwitchCount = 0;

  /// Monotonic ms of the moment focus was lost during a test, null while the
  /// window has focus — see [didChangeAppLifecycleState].
  int? _focusLostAtMs;
  int? _currentQuestionIndex;
  int? _totalQuestions;
  List<int>? _questionTimes;
  String? _currentQuestionText;
  String? _selectedOptionText;
  Map<String, dynamic>? _answers;
  int? _elapsedSeconds;

  /// The active test's own countdown (seconds left), set by TestEngine every
  /// tick so a hub/teacher shows what the student sees, not an estimate.
  int? remainingSeconds;

  String? _cachedPlatform;
  String? _cachedAppVersion;
  String? _cachedDeviceName;
  String? _cachedMachineId;
  String? _cachedMacAddress;

  // The LAN address changes rarely but looking it up lists every interface;
  // answers can be reported every few seconds, so cache it briefly.
  String? _cachedLocalIp;
  DateTime? _localIpAt;
  static const Duration _localIpTtl = Duration(minutes: 2);

  // ── Answer-report coalescing ────────────────────────────────────────────
  /// Max wait between an answer change and its ping (trailing throttle: a
  /// student typing continuously still gets a report every [answerReportDelay]
  /// with the LATEST answers, and a burst of taps becomes one ping).
  @visibleForTesting
  static Duration answerReportDelay = const Duration(seconds: 2);
  Timer? _answerReportTimer;
  bool _answerPingInFlight = false;
  bool _answerPingDirty = false;

  /// Set by whichever screen is currently showing an active test
  /// (`_TestEngineState.initState`), cleared on its `dispose`. Invoked when
  /// a ping response comes back with `terminated: true` — i.e. an admin
  /// ended this device's session remotely via the panel — so the active
  /// test surface can force-exit exactly like a timeout auto-submit
  /// (see `_TestEngineState._finishNow`). Null when no test is in progress;
  /// the pre-test roster/catalog screens never set this.
  VoidCallback? onTerminated;

  /// True while a test screen is mounted (it owns [onTerminated]). The kiosk
  /// inactivity logout must not pull a student out of a running -- possibly
  /// teacher-paused -- test.
  bool get testScreenActive => onTerminated != null;

  /// The reconciled admin-lock (pause) state; a re-entering test screen reads
  /// it because the first ping reply arrives before the screen is mounted.
  bool get locked => _locked;

  // ── Admin-lock (pause) + extra-time reconciliation ──────────────────────
  // Both channels that can carry this state — this 30s ping AND
  // ProctorService's ~2.5s frame ingest — funnel through
  // [reconcileProctorState] so there is exactly one canonical `_locked`/
  // `_extraTimeBaseline`, however either arrives first. Reset per test
  // attempt (see startTest/cancelTest/finishTest) since extra_time_seconds
  // is cumulative for the CURRENT subject/test only.
  bool _locked = false;
  bool _terminatedFired = false;
  int _extraTimeBaseline = 0;

  /// Fired when the reconciled admin-lock (pause) state changes.
  ValueChanged<bool>? onLockChanged;

  /// Fired with the DELTA of seconds to add to the countdown — never the
  /// raw server value, which is a cumulative total for the current
  /// subject/test, not a delta. Diffing against the last-seen baseline here
  /// means a duplicate/replayed ping or frame response (same cumulative
  /// value) is a no-op instead of double-adding time.
  ValueChanged<int>? onExtendSeconds;

  ValueChanged<String>? onWarning;

  /// Fired for a `request_keyframe` command — set by ProctorService (the
  /// owner of the actual capture stream) while it's running, cleared when
  /// it stops.
  VoidCallback? onRequestKeyframe;

  /// Applies the `locked`/`extra_time_seconds`/`commands` fields the
  /// backend returns on every ping AND every proctor frame response.
  /// Idempotent: calling it twice with the same values fires no callbacks
  /// the second time, so a reconnect/duplicate response can't double-pause
  /// or double-add time.
  void reconcileProctorState({
    bool? locked,
    int? extraTimeSeconds,
    List<dynamic>? commands,
    bool terminated = false,
  }) {
    // Ping and frame replies both carry it: deliver once per attempt.
    final cb = onTerminated;
    if (terminated && cb != null && !_terminatedFired) {
      _terminatedFired = true;
      cb();
    }
    if (locked != null && locked != _locked) {
      _locked = locked;
      onLockChanged?.call(locked);
    }
    if (extraTimeSeconds != null) {
      final delta = extraTimeSeconds - _extraTimeBaseline;
      if (delta != 0) {
        _extraTimeBaseline = extraTimeSeconds;
        onExtendSeconds?.call(delta);
      }
    }
    if (commands == null || commands.isEmpty) return;
    for (final cmd in commands) {
      if (cmd is! Map) continue;
      switch (cmd['action']) {
        case 'warning':
          final msg = cmd['message'];
          if (msg is String && msg.trim().isNotEmpty) {
            onWarning?.call(msg.trim());
          }
        case 'request_keyframe':
          onRequestKeyframe?.call();
      }
    }
  }

  /// Cumulative extra seconds the server has reported for the current attempt
  /// (0 until the first reply that carries any). A restoring test screen
  /// reads it because a reply that arrived before the screen existed has
  /// already consumed its delta.
  int get extraTimeBaseline => _extraTimeBaseline;

  /// Tells the baseline that [seconds] are already reflected in a restored
  /// deadline, so the next server total only adds the part not yet applied.
  void seedExtraTimeBaseline(int seconds) => _extraTimeBaseline = seconds;

  void _resetProctorState() {
    _locked = false;
    _extraTimeBaseline = 0;
    _terminatedFired = false;
  }

  Future<void> _resolveDeviceInfoOnce() async {
    if (_cachedPlatform != null) return; // resolved once per process lifetime
    _cachedPlatform = Platform.isWindows
        ? 'windows'
        : Platform.isMacOS
            ? 'macos'
            : Platform.isLinux
                ? 'linux'
                : Platform.isAndroid
                    ? 'android'
                    : Platform.isIOS
                        ? 'ios'
                        : '';
    try {
      final info = await PackageInfo.fromPlatform();
      _cachedAppVersion = info.buildNumber.isNotEmpty
          ? '${info.version}+${info.buildNumber}'
          : info.version;
    } catch (_) {
      _cachedAppVersion = '';
    }
    // The actual computer's own name (e.g. Windows "DESKTOP-AB12CD3" or a
    // school-assigned PC name) — lets an admin tell which physical machine
    // a live session belongs to, unlike the generic desktop/mobile/tablet
    // device_type bucket.
    try {
      _cachedDeviceName = Platform.localHostname;
    } catch (_) {
      _cachedDeviceName = '';
    }
    // Seat-binding identity (Windows only; both already cache themselves
    // per app-run in network_info.dart, so this just triggers that once).
    _cachedMachineId = machineGuid();
    _cachedMacAddress = await primaryMac();
  }

  Future<void> start() async {
    if (_started) return;
    _started = true;
    // Broken prefs storage must not kill the heartbeat: fall back to a
    // per-run id (the seat binding still works, just not stable across runs).
    String? id;
    try {
      final prefs = await SharedPreferences.getInstance();
      id = prefs.getString(_prefsKey);
      if (id == null || id.isEmpty) {
        id = const Uuid().v4();
        await prefs.setString(_prefsKey, id);
      }
    } catch (e) {
      debugPrint('HeartbeatService prefs error: $e');
      id ??= const Uuid().v4();
    }
    _deviceSessionId = id;
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(_interval, (_) => _ping('active'));
    unawaited(_ping('active'));
  }

  /// Starts a new test session and fires its immediate ping, returning
  /// whether it is safe to proceed to the test screen.
  ///
  /// Returns `false` ONLY when the ping succeeded and the backend
  /// explicitly reported `conflict: true` (another device already holds an
  /// active session for this student_code+test_key). Returns `true` both
  /// when there is no conflict AND when the ping fails/throws — this check
  /// is best-effort and must never block offline test-taking.
  Future<bool> startTest({
    required String schoolCode,
    required String name,
    required String variant,
    required String testKey,
    String? studentCode,
    String? sessionId,
  }) async {
    _testSessionId = (sessionId != null && sessionId.isNotEmpty)
        ? sessionId
        : const Uuid().v4();
    _schoolCode = schoolCode;
    _name = name;
    _variant = variant;
    _testKey = testKey;
    _studentCode = studentCode;
    _tabSwitchCount = 0;
    _focusLostAtMs = null;
    _resetProctorState(); // fresh pause/extra-time baseline for this attempt
    // Proctoring metadata for this attempt (offline results carry it; see
    // IncidentLog). Start clean, then note a second monitor if present.
    IncidentLog.instance.drain();
    try {
      final monitors = monitorCount();
      if (monitors > 1) {
        IncidentLog.instance.add('multi_monitor', {'count': monitors});
      }
    } catch (e) {
      debugPrint('HeartbeatService: monitorCount failed (non-fatal): $e');
    }
    final response = await _ping('active');
    return !(response != null && response['conflict'] == true);
  }

  /// Reverts local state after a [startTest] call whose immediate ping came
  /// back with `conflict: true` — no MonitoringSession row was actually
  /// created server-side for that session id, so it must not linger as
  /// `_testSessionId`, or every subsequent idle-presence heartbeat (the
  /// app-wide 30s timer from [start]) would keep targeting a session that
  /// doesn't exist. Local-only, fires no network request. Callers must only
  /// invoke this when they did NOT proceed to the test screen — once a test
  /// is actually launched, `_testSessionId` must stay put for the rest of
  /// the attempt regardless of how the conflict check resolved.
  void cancelTest() {
    _cancelAnswerReport();
    _testSessionId = null;
    _schoolCode = '';
    _name = '';
    _variant = '';
    _testKey = '';
    _studentCode = null;
    _tabSwitchCount = 0;
    _proctorToken = null;
    remainingSeconds = null;
    _resetProctorState();
  }

  /// Drops a not-yet-sent answer report. The test screen calls this when it
  /// goes away: nothing is lost (a 'finished' ping carries the latest
  /// answers, and a submitted result supersedes them), but no timer may
  /// outlive the screen that scheduled it.
  void cancelPendingAnswerReport() => _cancelAnswerReport();

  void _cancelAnswerReport() {
    _answerReportTimer?.cancel();
    _answerReportTimer = null;
    _answerPingDirty = false;
  }

  void finishTest() {
    _cancelAnswerReport();
    if (_testSessionId == null) return;
    unawaited(_ping('finished', leaving: true));
    _testSessionId = null;
    _schoolCode = '';
    _name = '';
    _variant = '';
    _testKey = '';
    _studentCode = null;
    _tabSwitchCount = 0;
    _currentQuestionIndex = null;
    _totalQuestions = null;
    _questionTimes = null;
    _currentQuestionText = null;
    _selectedOptionText = null;
    _proctorToken = null;
    _answers = null;
    _elapsedSeconds = null;
    remainingSeconds = null;
    _resetProctorState();
  }

  /// Login qilgan talaba identitini idle-presence heartbeat'ga (start()
  /// tomonidan app ishga tushganda boshlanadigan) biriktiradi — shu bilan
  /// panelning "kutayotganlar" ro'yxatida faqat qurilma nomi o'rniga
  /// ism/maktab ko'rinadi. Yangi sessiya id yaratmaydi — talaba hali test
  /// boshlamagan, shuning uchun mavjud _deviceSessionId ping'iga qo'shiladi.
  /// group_name ataylab yuborilmaydi: LiveMonitoringView uni server tomonda
  /// Student.student_groups orqali student_code asosida aniqroq hisoblaydi.
  void setStudentContext({
    required String schoolCode,
    required String name,
    String? studentCode,
  }) {
    _schoolCode = schoolCode;
    _name = name;
    _studentCode = studentCode;
    unawaited(_ping('active'));
  }

  /// setStudentContext() bilan o'rnatilgan identitini tozalaydi — logout
  /// paytida chaqiriladi, shu bilan umumiy kioskdagi keyingi talaba oldingi
  /// talabaning ismi/maktabini idle heartbeat'da meros qilib olmaydi.
  void clearStudentContext() {
    _schoolCode = '';
    _name = '';
    _studentCode = null;
    unawaited(_ping('active'));
  }

  void updateProgress(
      int currentQuestionIndex, int totalQuestions, List<int> questionTimes,
      [String? currentQuestionText, String? selectedOptionText]) {
    _currentQuestionIndex = currentQuestionIndex;
    _totalQuestions = totalQuestions;
    _questionTimes = questionTimes;
    _currentQuestionText = currentQuestionText;
    _selectedOptionText = selectedOptionText;
  }

  /// Called by TestEngine on every answer change (power-outage-tolerant
  /// live sync). Fire-and-forget: the answers go out with the next ping,
  /// at most [answerReportDelay] later, with at most ONE such ping in
  /// flight - answers that change meanwhile are sent once, latest only, when
  /// it finishes. Instead of a ping per tap (a burst piled concurrent
  /// requests onto a slow network), a student who loses power mid-test can
  /// still resume on any PC via SessionResumeView with <= a couple of
  /// seconds of typing missing. Must never be awaited by the caller.
  void reportAnswers(Map<String, dynamic> answers, int elapsedSeconds) {
    _answers = answers;
    _elapsedSeconds = elapsedSeconds;
    if (_answerReportTimer?.isActive ?? false) return; // latest rides along
    _answerReportTimer = Timer(answerReportDelay, _flushAnswerReport);
  }

  void _flushAnswerReport() {
    _answerReportTimer = null;
    if (_answerPingInFlight) {
      _answerPingDirty = true;
      return;
    }
    _answerPingInFlight = true;
    // _ping never throws (it catches everything), so this future cannot
    // raise an unhandled error into the zone.
    unawaited(_ping('active').whenComplete(() {
      _answerPingInFlight = false;
      if (_answerPingDirty) {
        _answerPingDirty = false;
        _flushAnswerReport();
      }
    }));
  }

  Future<String?> _localIp() async {
    final at = _localIpAt;
    if (at != null && DateTime.now().difference(at) < _localIpTtl) {
      return _cachedLocalIp;
    }
    try {
      _cachedLocalIp = await getLocalIpAddress();
    } catch (e) {
      debugPrint('HeartbeatService: local ip lookup failed (non-fatal): $e');
    }
    _localIpAt = DateTime.now();
    return _cachedLocalIp;
  }

  /// [leaving]: an explicit leave of the test (finishTest). On a LAN client
  /// it goes out as a device-level ping (empty test_key), which the hub treats
  /// as "PC left the attempt"; every other api gets the real test_key.
  Future<Map<String, dynamic>?> _ping(String status,
      {bool leaving = false}) async {
    final id = _activeSessionId;
    if (id == null) return null;
    // Snapshot before the first await: finishTest() clears all of these right
    // after firing its 'finished' ping, and that ping must carry the real
    // identity (the backend overwrites the session's name/school_code/
    // student_code with whatever a ping sends).
    final testKey = (leaving && api.isLan) ? '' : _testKey;
    final remaining = remainingSeconds;
    final schoolCode = _schoolCode;
    final name = _name;
    final variant = _variant;
    final studentCode = _studentCode;
    final tabSwitchCount = _tabSwitchCount;
    final currentQuestionIndex = _currentQuestionIndex;
    final totalQuestions = _totalQuestions;
    final questionTimes = _questionTimes;
    final answers = _answers;
    final elapsedSeconds = _elapsedSeconds;
    // Everything below is best-effort and many callers are fire-and-forget
    // (unawaited): nothing may escape as an unhandled async error.
    try {
      await _resolveDeviceInfoOnce();
      final localIp = await _localIp();
      final response = await api.sessionPing(
        sessionId: id,
        schoolCode: schoolCode,
        name: name,
        variant: variant,
        testKey: testKey,
        status: status,
        studentCode: studentCode,
        tabSwitchCount: tabSwitchCount,
        currentQuestionIndex: currentQuestionIndex,
        totalQuestions: totalQuestions,
        questionTimes: questionTimes,
        platform: _cachedPlatform,
        appVersion: _cachedAppVersion,
        deviceName: _cachedDeviceName,
        answers: answers,
        elapsedSeconds: elapsedSeconds,
        remainingSeconds: remaining,
        localIp: localIp,
        machineId: _cachedMachineId,
        macAddress: _cachedMacAddress,
        capabilities: _capabilities,
      );
      // `terminated` is returned on every ping for a session an admin ended
      // remotely via the panel (not just the one that caused it), so this
      // check runs on every ping call site, not only the 30s heartbeat.
      // Reply fields are untrusted shapes: never hard-cast them.
      final tok = response['proctor_token'];
      if (tok is String && tok.isNotEmpty) _proctorToken = tok;
      final iv = response['proctor_interval_ms'];
      if (iv is num && iv >= 1000 && iv <= 30000) _proctorIntervalMs = iv.toInt();
      final locked = response['locked'];
      final extra = response['extra_time_seconds'];
      final commands = response['commands'];
      reconcileProctorState(
        locked: locked is bool ? locked : null,
        extraTimeSeconds: extra is num && extra.isFinite ? extra.toInt() : null,
        commands: commands is List ? commands : null,
        terminated: response['terminated'] == true,
      );
      return response;
    } catch (_) {
      return null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _recordFocusIncident(state);
    if (state == AppLifecycleState.detached ||
        state == AppLifecycleState.paused) {
      unawaited(_ping('finished'));
    } else if (state == AppLifecycleState.resumed) {
      if (_testKey.isNotEmpty) {
        _tabSwitchCount++;
      }
      unawaited(_ping('active'));
    }
  }

  /// Focus-loss / regain times for the offline result's `incidents`
  /// (decision 12). Only while a test is running.
  void _recordFocusIncident(AppLifecycleState state) {
    if (_testKey.isEmpty) return;
    final ticks = MonitoredClock.instance.ticksMs;
    if (state == AppLifecycleState.resumed) {
      final lostAt = _focusLostAtMs;
      if (lostAt != null) {
        _focusLostAtMs = null;
        IncidentLog.instance.add('focus_regained', {'away_ms': ticks - lostAt});
      }
    } else if (_focusLostAtMs == null) {
      _focusLostAtMs = ticks;
      IncidentLog.instance.add('focus_lost', {'state': state.name});
    }
  }

  void dispose() {
    _cancelAnswerReport();
    _timer?.cancel();
    _timer = null;
    WidgetsBinding.instance.removeObserver(this);
    _started = false;
  }
}

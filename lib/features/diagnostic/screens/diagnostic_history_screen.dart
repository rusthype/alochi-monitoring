// lib/features/diagnostic/screens/diagnostic_history_screen.dart
//
// Task 4: per-ATTEMPT diagnostic history tab, hosted inside
// OfflineHistoryHubScreen alongside the existing (unmodified) HistoryScreen.
// No own AppBar/Scaffold — it's a TabBarView body, the hub provides the
// shared chrome.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:alochi_monitoring/l10n/app_localizations.dart';
import '../../../core/db/diagnostic_history_db.dart';
import '../../../core/services/diagnostic_export_service.dart';
import '../../../core/sync/sync_service.dart';
import '../../../shared/theme/app_palette.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/widgets/history_card.dart';
import '../../offline/export_done_notice.dart' show revealInFolder;
import '../../../shared/widgets/pill_chip.dart';
import '../../../core/db/diagnostic_kiosk_cache.dart';
import '../data/diagnostic_export_schools.dart';
import '../data/diagnostic_pin_verifier.dart';
import '../dialogs/diagnostic_export_no_pin_dialog.dart';
import '../dialogs/diagnostic_export_pin_dialog.dart';
import '../dialogs/diagnostic_export_school_dialog.dart';

enum DiagnosticHistoryFilter { all, sent, pending }

class DiagnosticHistoryScreen extends StatefulWidget {
  /// Test-only overrides — default to the real DB/sync calls, same
  /// convention as SyncStatusBadge's `pendingCountOverride`/
  /// `flushNowOverride`.
  final Future<List<Map<String, dynamic>>> Function()? getAllOverride;
  final Future<SyncFlushOutcome> Function()? flushNowOverride;
  final Future<String> Function(
    List<Map<String, dynamic>> records, {
    void Function(int done)? onProgress,
  })? exportToZipOverride;
  final Future<List<Map<String, dynamic>>> Function()? loadSchoolsOverride;
  final Future<DiagnosticPinResult> Function({
    required String schoolId,
    required String pin,
    String legacyPin,
  })? verifyPinOverride;

  const DiagnosticHistoryScreen({
    super.key,
    this.getAllOverride,
    this.flushNowOverride,
    this.exportToZipOverride,
    this.loadSchoolsOverride,
    this.verifyPinOverride,
  });

  @override
  State<DiagnosticHistoryScreen> createState() =>
      _DiagnosticHistoryScreenState();
}

class _DiagnosticHistoryScreenState extends State<DiagnosticHistoryScreen> {
  List<Map<String, dynamic>> _records = [];
  bool _loading = true;
  bool _loadFailed = false;
  bool _sending = false;
  DiagnosticHistoryFilter _filter = DiagnosticHistoryFilter.all;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final getAll = widget.getAllOverride ?? DiagnosticHistoryDb.getAll;
    try {
      final res = await getAll();
      if (mounted) {
        setState(() {
          _records = res;
          _loading = false;
          _loadFailed = false;
        });
      }
    } catch (e) {
      debugPrint('DiagnosticHistoryScreen._load failed: $e');
      // Keep whatever was already on screen (a failed reload after a flush
      // must not blank the list); only the first load shows the error state.
      if (mounted) {
        setState(() {
          _loading = false;
          _loadFailed = _records.isEmpty;
        });
      }
    }
  }

  List<Map<String, dynamic>> get _filtered {
    switch (_filter) {
      case DiagnosticHistoryFilter.sent:
        return _records.where((r) => r['status'] == 'sent').toList();
      case DiagnosticHistoryFilter.pending:
        return _records.where((r) => r['status'] == 'pending').toList();
      case DiagnosticHistoryFilter.all:
        return _records;
    }
  }

  /// Per-row "Qayta yuborish" and the top "Barchasini yuborish" both reuse
  /// the app's existing generic full flush (SyncService.flushNow, already
  /// used by SyncStatusBadge) — a per-row-scoped retry isn't available
  /// anywhere in this codebase, and a full flush is fast/cheap enough that
  /// this acceptable simplification (per the feature brief) beats building
  /// new per-item retry plumbing.
  ///
  /// The flush itself never throws (SyncService swallows internal errors),
  /// so without this the button gave zero feedback either way — a real bug
  /// report ("bosganda serverga ketganmi bilib bo'lmayapti"). We now surface
  /// [SyncFlushOutcome] plus a before/after pending-count comparison (the
  /// outcome alone can be "success" even when this particular item's send
  /// was rejected — flushOfflineQueue swallows per-item failures too).
  Future<void> _flushThenReload() async {
    if (_sending) return;
    setState(() => _sending = true);
    final pendingBefore = _records.where((r) => r['status'] == 'pending').length;
    SyncFlushOutcome outcome;
    try {
      outcome = await (widget.flushNowOverride ??
          SyncService.instance.flushNowWithResult)();
    } finally {
      await _load();
      if (mounted) setState(() => _sending = false);
    }
    if (!mounted) return;
    final pendingAfter = _records.where((r) => r['status'] == 'pending').length;
    final l10n = AppLocalizations.of(context)!;
    String message;
    bool isError;
    switch (outcome) {
      case SyncFlushOutcome.noNetwork:
        message = l10n.diagnosticHistorySendNoNetwork;
        isError = true;
        break;
      case SyncFlushOutcome.busy:
        message = l10n.diagnosticHistorySendBusy;
        isError = false;
        break;
      case SyncFlushOutcome.error:
        message = l10n.diagnosticHistorySendError;
        isError = true;
        break;
      case SyncFlushOutcome.nothingPending:
      case SyncFlushOutcome.success:
        if (pendingAfter < pendingBefore) {
          message = l10n.diagnosticHistorySendSuccess;
          isError = false;
        } else {
          message = l10n.diagnosticHistorySendError;
          isError = true;
        }
        break;
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: isError ? AppColors.err : AppColors.ok,
    ));
  }

  bool _exporting = false;
  int _exportedCount = 0;
  int _exportTotal = 0;

  /// The school list the kiosk last cached (`listSchools`); only read here to
  /// resolve ids, names and PIN rules — never fetched live.
  static Future<List<Map<String, dynamic>>> _cachedSchools() async {
    final cached = await DiagnosticKioskCache.load('schools');
    if (cached is! List) return const [];
    return cached.whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();
  }

  Future<void> _handleExportZip() async {
    final l10n = AppLocalizations.of(context)!;
    final all = _filtered;
    if (all.isEmpty) return;
    final schools = groupExportSchools(
        all, await (widget.loadSchoolsOverride ?? _cachedSchools)());
    if (!mounted) return;
    // Skip the chooser only when there is nothing to choose or explain.
    final ExportSchool? school =
        (schools.unresolvedCount == 0 && schools.resolved.length == 1)
            ? schools.resolved.single
            : await showDiagnosticExportSchoolDialog(context, schools);
    if (school == null || !mounted) return;
    if (school.pinRequired) {
      final Future<DiagnosticPinResult> Function({
        required String schoolId,
        required String pin,
        String legacyPin,
      }) verify = widget.verifyPinOverride ?? verifyDiagnosticPin;
      final confirmed = await showDiagnosticExportPinDialog(context,
          verify: (pin) => verify(
              schoolId: school.id, pin: pin, legacyPin: school.legacyPin));
      if (confirmed != true || !mounted) return;
    } else {
      final ok = await showDiagnosticExportNoPinConfirm(context);
      if (ok != true || !mounted) return;
    }

    final records = school.records;
    setState(() {
      _exporting = true;
      _exportedCount = 0;
      _exportTotal = records.length;
    });
    String? savedPath;
    try {
      final exportToZip = widget.exportToZipOverride ??
          (List<Map<String, dynamic>> rs, {void Function(int done)? onProgress}) =>
              DiagnosticExportService.exportResultsToZip(rs,
                  l10n: l10n,
                  onProgress: onProgress,
                  schoolLabel: school.fileLabel);
      savedPath = await exportToZip(
        records,
        onProgress: (done) {
          if (mounted) setState(() => _exportedCount = done);
        },
      );
    } catch (e) {
      debugPrint('DiagnosticHistoryScreen._handleExportZip failed: $e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
    if (!mounted) return;
    if (savedPath == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(l10n.diagnosticExportError),
        backgroundColor: AppColors.err,
      ));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(l10n.diagnosticExportSuccess),
      backgroundColor: AppColors.ok,
      action: SnackBarAction(
        label: l10n.diagnosticExportOpenAction,
        textColor: Colors.white,
        onPressed: () => _revealSavedFile(savedPath!),
      ),
    ));
  }

  /// Reveals the saved zip in its actual Downloads folder instead of
  /// double-clicking the .zip itself: opening a .zip via OpenFilex hands it
  /// to Windows Explorer's built-in "compressed folder" viewer, which
  /// extracts any file the operator then opens into a throwaway
  /// %TEMP%\<guid>_<name>.zip.<n>\ path — a real bug report, the operator
  /// saw that temp path and concluded the export never reached Downloads
  /// at all. Selecting the file in its real folder proves it's really there.
  static Future<void> _revealSavedFile(String filePath) =>
      revealInFolder(filePath);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final filtered = _filtered;
    final hasPending = _records.any((r) => r['status'] == 'pending');
    final pal = AppPalette.of(context);
    return ColoredBox(
      color: pal.bg,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            // Buttons size to their label; the cap is proportional to the row
            // (not a fixed px) so desktop shows full labels while a narrow
            // window still leaves room for the scrollable chips (ellipsis
            // only as a last resort).
            child: LayoutBuilder(builder: (context, box) {
              final btnMax = BoxConstraints(maxWidth: box.maxWidth * 0.45);
              return Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _chip(l10n.diagnosticHistoryFilterAll,
                            DiagnosticHistoryFilter.all),
                        const SizedBox(width: 8),
                        _chip(l10n.diagnosticHistoryFilterSent,
                            DiagnosticHistoryFilter.sent),
                        const SizedBox(width: 8),
                        _chip(l10n.diagnosticHistoryFilterPending,
                            DiagnosticHistoryFilter.pending),
                      ],
                    ),
                  ),
                ),
                if (hasPending) ...[
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: btnMax,
                    child: TextButton.icon(
                      style: TextButton.styleFrom(foregroundColor: pal.link),
                      onPressed: _sending ? null : _flushThenReload,
                      icon: _sending
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.cloud_upload_rounded, size: 18),
                      label: Text(
                        l10n.diagnosticHistorySendAll,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: btnMax,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: pal.link,
                      // The default dark outline is pure white.
                      side: Theme.of(context).brightness == Brightness.dark
                          ? BorderSide(color: pal.border)
                          : null,
                    ),
                    onPressed: (_exporting || filtered.isEmpty)
                        ? null
                        : _handleExportZip,
                    icon: _exporting
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.folder_zip_outlined, size: 18),
                    label: Text(
                      _exporting
                          ? l10n.diagnosticExportProgress(
                              _exportedCount, _exportTotal)
                          : l10n.diagnosticExportZipButton,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            );
            }),
          ),
          Expanded(
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(color: AppColors.brand))
                : _loadFailed
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(l10n.loadFailed,
                                style: const TextStyle(
                                    color: AppColors.error, fontSize: 14)),
                            TextButton(
                              style: TextButton.styleFrom(
                                  foregroundColor: pal.link),
                              onPressed: () {
                                setState(() => _loading = true);
                                _load();
                              },
                              child: Text(l10n.retry),
                            ),
                          ],
                        ),
                      )
                    : filtered.isEmpty
                    ? HistoryEmpty(l10n.diagnosticHistoryNoRecords)
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 12),
                        itemBuilder: (ctx, i) =>
                            _row(context, l10n, filtered[i]),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _chip(String label, DiagnosticHistoryFilter value) => PillChip(
        label: label,
        selected: _filter == value,
        onPressed: () => setState(() => _filter = value),
      );

  Widget _row(
      BuildContext context, AppLocalizations l10n, Map<String, dynamic> r) {
    final date = DateTime.fromMillisecondsSinceEpoch(r['date_taken'] as int);
    final dateStr = DateFormat('dd.MM.yyyy HH:mm').format(date);
    final isSent = r['status'] == 'sent';
    final mathScore = r['math_score'];
    final engScore = r['english_score'];
    return HistoryCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.circle,
              size: 12, color: isSent ? AppColors.ok : AppColors.err),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${r['student_name'] ?? ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: AppPalette.of(context).text1,
                        fontSize: 15,
                        fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    HistoryTag('${l10n.schoolLabel}: ${r['school'] ?? ''}',
                        icon: Icons.school_outlined),
                    HistoryTag(
                        '${l10n.groupGradeLabel}: ${r['class_label'] ?? ''}',
                        icon: Icons.groups_outlined),
                    HistoryTag('${l10n.dateLabel}: $dateStr',
                        icon: Icons.event_outlined),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              HistoryTag('${l10n.mathShort}: ${mathScore ?? '-'}',
                  color: AppColors.brand),
              const SizedBox(height: 6),
              HistoryTag('${l10n.engShort}: ${engScore ?? '-'}',
                  color: AppColors.ok),
              if (!isSent)
                TextButton(
                  onPressed: _sending ? null : _flushThenReload,
                  style: TextButton.styleFrom(
                      foregroundColor: AppPalette.of(context).link,
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 28)),
                  child: Text(l10n.diagnosticHistoryResendRow,
                      style: const TextStyle(fontSize: 11)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

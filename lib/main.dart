// lib/main.dart
import 'core/diagnostics/active_test_gate.dart';
import 'core/diagnostics/device_command_client.dart';
import 'core/diagnostics/device_report_sender.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'core/sync/sync_service.dart';
import 'core/cache/test_image_store.dart';
import 'core/services/test_catalog_service.dart' show testCatalogService;
import 'core/services/heartbeat_service.dart';
import 'core/network/connectivity_service.dart';
import 'core/locale/locale_provider.dart';
import 'core/db/attempt_store.dart';
import 'core/services/attempt_recovery_service.dart';
import 'core/storage/prefs_loader.dart';
import 'core/theme/app_prefs_provider.dart';
import 'l10n/app_localizations.dart';
import 'shared/theme/app_theme.dart';
import 'core/router/app_router.dart';
import 'core/widgets/inactivity_wrapper.dart';
import 'core/widgets/command_palette.dart';
import 'package:flutter/services.dart';
import 'dart:io';
import 'package:mac_menu_bar/mac_menu_bar.dart';
import 'package:windows_single_instance/windows_single_instance.dart';
import 'core/services/update_service.dart';
import 'core/services/window_kiosk_win.dart';
import 'core/services/crash_reporter_service.dart';

void main(List<String> args) {
  // Defense-in-depth: Flutter's default ErrorWidget.builder renders an
  // essentially blank, textless box in release builds (the message is
  // stripped via `assert()`), which — with no Directionality/Theme/MediaQuery
  // ancestor available if the crash happens on the very first frame — reads
  // to a real user as an unexplained solid gray fill with no login screen,
  // no error, no spinner. That exact failure mode shipped in v1.0.58 (a
  // `AppLocalizations.of(context)!` null-check thrown from
  // AlochiMonitoringApp.build(), fixed below). Overriding the builder here
  // keeps a failed subtree visibly "empty but calm" instead of a gray fill,
  // WITHOUT ever showing exception text to a student (see
  // [buildErrorPlaceholder]); the details go to the log / crash reporter.
  ErrorWidget.builder = (FlutterErrorDetails details) {
    debugPrint('ErrorWidget: ${details.exceptionAsString()}');
    return buildErrorPlaceholder(details);
  };

  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();

    // Kiosk PCs relaunch the app off a desktop/taskbar shortcut without
    // first closing the already-running instance (observed on real school
    // hardware) — without this guard that spawns a second process fighting
    // the first one for the same maximized window, camera, and heartbeat
    // session. `ensureSingleInstance` exits this process immediately (via
    // `exit(0)` internally) when another instance already holds the named
    // pipe, so nothing below this block runs for that second launch.
    // `bringWindowToFront` is left off in favor of our own
    // `focusExistingWindow()`, which reuses this app's already-resolved
    // `_hwnd` (window_kiosk_win.dart) instead of the package resolving the
    // window a second, different way.
    if (!kIsWeb && Platform.isWindows) {
      await WindowsSingleInstance.ensureSingleInstance(
        args,
        'alochi_monitoring_app_single_instance_key',
        onSecondWindow: (arguments) {
          focusExistingWindow();
        },
        bringWindowToFront: false,
      );
    }

    // Dart/BoringSSL ships its own static root CA bundle (frozen at the SDK
    // version this build was compiled with) instead of reading the OS trust
    // store — so a server-side CA chain rollover (e.g. a new Let's Encrypt
    // cross-sign intermediate) that every browser already trusts can still
    // fail here with CERTIFICATE_VERIFY_FAILED / "unable to get local issuer
    // certificate" on Windows clients. Explicitly trusting the current ISRG
    // roots closes that gap without disabling verification.
    if (!kIsWeb) {
      try {
        for (final asset in [
          'assets/certs/isrg_root_x1.pem',
          'assets/certs/isrg_root_x2.pem',
        ]) {
          final bytes = (await rootBundle.load(asset)).buffer.asUint8List();
          SecurityContext.defaultContext.setTrustedCertificatesBytes(bytes);
        }
      } catch (error) {
        debugPrint('Trusted root CA bundle load failed: $error');
      }
    }

    FlutterError.onError = (details) {
      debugPrint('Flutter error: ${details.exceptionAsString()}');
      FlutterError.presentError(details);
      // Framework build/layout/paint errors go through FlutterError.onError,
      // not runZonedGuarded's error callback below — both hooks are needed
      // for full crash coverage.
      unawaited(CrashReporterService.captureCrash(
          details.exception, details.stack ?? StackTrace.current));
    };

    // Resolve the downloaded-test image folder up front so AppNetworkImage can
    // look files up synchronously (first frame, no spinner). Best-effort.
    if (!kIsWeb) {
      try {
        await TestImageStore.instance.init();
        // Resume/heal: top up images of cached tests left incomplete (power
        // cut, flaky network). Background, gentle, never throws.
        unawaited(testCatalogService.healIncompleteTests());
      } catch (e) {
        debugPrint('TestImageStore.init failed: $e');
      }
    }

    // Never null: on a broken prefs file this retries, then falls back to an
    // in-memory store — sharedPreferencesProvider MUST always be overridden
    // (un-overridden it throws UnimplementedError on the first frame).
    final prefs = await loadPrefsWithFallback(
      onFailure: (error, stack) =>
          unawaited(CrashReporterService.captureCrash(error, stack)),
    );

    // Attempt records get their own atomically-written files (a power cut can
    // tear the shared prefs file). Never throws; must precede any use.
    if (!kIsWeb) await AttemptStore.init();

    try {
      // Explicit ProviderContainer (instead of a bare ProviderScope) so that
      // main() — which runs outside the widget tree — can read the SAME
      // goRouterProvider instance the widget tree uses, to reuse its
      // NavigatorState for the "Check for Updates..." menu dialog below.
      // UncontrolledProviderScope wires this container into the app exactly
      // like ProviderScope would.
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
      );
      runApp(
        UncontrolledProviderScope(
          container: container,
          child: const AlochiMonitoringApp(),
        ),
      );
      if (!kIsWeb) {
        SyncService.instance.start();
        // Queue results a power cut left behind (finished-but-unsent, or time
        // ran out while the PC was down). Background; errors are logged only.
        AttemptRecoveryService.instance.start();
        unawaited(HeartbeatService.instance.start());
        ConnectivityService.instance.start();
        unawaited(CrashReporterService.uploadPending());
        DeviceReportSender.instance.start();
        DeviceCommandClient.instance.start();

        if (Platform.isWindows || Platform.isLinux) {
          // Startup window: Maximized with normal titlebar/taskbar visible.
          // F11 (below) still switches to the old borderless kiosk-fullscreen
          // mode when needed.
          enterMaximizedWindowed();
        }

        if (Platform.isMacOS) {
          try {
            // main() runs outside the widget tree, so there's no
            // BuildContext to call AppLocalizations.of(context) with here —
            // load the localizations bundle directly from the currently
            // selected locale instead.
            final menuL10n = await AppLocalizations.delegate
                .load(container.read(localeProvider));
            // Try each candidate menu title in order, but stop at the first
            // one that actually exists: MacMenuBar.addMenuItem's native side
            // matches menus by exact title and returns false (no exception)
            // when no menu with that title exists — it does not throw and
            // does not create a menu. Without capturing the bool and
            // breaking, every candidate that DOES match (e.g. both the real
            // app menu 'alochi_monitoring' and Cocoa's default 'Help' menu)
            // gets the item added, duplicating "Check for Updates..." in two
            // places in the menu bar.
            for (final mId in [
              'alochi_monitoring',
              'Alochi Monitoring',
              'APP_NAME',
              'Help'
            ]) {
              try {
                final added = await MacMenuBar.addMenuItem(
                  menuId: mId,
                  itemId: 'check_updates',
                  title: menuL10n.checkForUpdates,
                );
                if (added) break;
              } catch (e) {
                debugPrint('mac_menu_bar could not add to $mId: $e');
              }
            }
            // Reuse GoRouter's own (auto-created) navigatorKey so the menu
            // handler below — which runs outside any widget's BuildContext —
            // can show a dialog via its NavigatorState.
            final navigatorKey =
                container.read(goRouterProvider).routerDelegate.navigatorKey;
            MacMenuBar.setMenuItemSelectedHandler((itemId) async {
              if (itemId == 'check_updates') {
                final updateInfo =
                    await UpdateService.instance.fetchUpdateInfo();
                if (updateInfo != null) {
                  // Open the release page (not the raw asset URL) — it has
                  // the Gatekeeper "right-click -> Open" instructions this
                  // ad-hoc-signed build needs; a raw .dmg download here would
                  // leave the user with an unexplained "can't be opened".
                  await UpdateService.instance.openReleasePage();
                } else {
                  // Manual "Check for Updates..." is a user-initiated action;
                  // unlike the passive login-screen badge, staying silent
                  // when already up to date is indistinguishable from the
                  // menu item being broken.
                  final dialogContext = navigatorKey.currentContext;
                  if (dialogContext != null && dialogContext.mounted) {
                    showDialog<void>(
                      context: dialogContext,
                      builder: (context) => AlertDialog(
                        title: Text(AppLocalizations.of(context)!.updateBtn),
                        content: Text(
                          AppLocalizations.of(context)!.updateUpToDateMessage,
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: Text(AppLocalizations.of(context)!.okBtn),
                          ),
                        ],
                      ),
                    );
                  }
                }
              }
            });
          } catch (e) {
            debugPrint('mac_menu_bar error: $e');
          }
        }
      }
    } catch (error, stackTrace) {
      debugPrint('Startup error: $error');
      debugPrint('$stackTrace');
    }
  }, (error, stackTrace) {
    debugPrint('Uncaught app error: $error');
    debugPrint('$stackTrace');
    unawaited(CrashReporterService.captureCrash(error, stackTrace));
  }, zoneSpecification: ZoneSpecification(
    // Feeds CrashReporterService's ring buffer from EVERY existing
    // print/debugPrint call app-wide, without touching any of those call
    // sites individually — this is the only place that needs to know about
    // the ring buffer's existence.
    print: (self, parent, zone, line) {
      CrashReporterService.logLine(line);
      parent.print(zone, line);
    },
  ));
}

class AlochiMonitoringApp extends ConsumerWidget {
  const AlochiMonitoringApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locale = ref.watch(localeProvider);
    final router = ref.watch(goRouterProvider);
    final themeMode = ref.watch(themeModeProvider);
    final fontScale = ref.watch(fontScaleProvider);
    return InactivityWrapper(
      router: router,
      child: MaterialApp.router(
        // ROOT CAUSE of the v1.0.58/v1.0.59 "solid gray screen on launch"
        // bug: `title` is evaluated in AlochiMonitoringApp.build() — i.e.
        // using the context ABOVE MaterialApp.router in the tree, before
        // MaterialApp has created its own Localizations ancestor. Calling
        // AppLocalizations.of(context) there always returns null (no
        // Localizations ancestor exists yet), so the `!` threw
        // "Null check operator used on a null value" on literally every
        // launch — before login screen, before routing, before anything.
        // Flutter caught the build() exception and substituted its default
        // ErrorWidget, which in release mode renders as a textless
        // near-black/gray box (message text is stripped via `assert()`),
        // exactly matching the reported symptom. Fix: use `onGenerateTitle`,
        // which MaterialApp invokes from a Builder that IS a descendant of
        // the Localizations it establishes — the framework-sanctioned way
        // to localize the OS-level window/task-switcher title. `title`
        // stays as a static fallback (used only if onGenerateTitle is ever
        // null; here it's always ignored in favor of onGenerateTitle once
        // set, per MaterialApp's own docs).
        title: 'Alochi Monitoring',
        onGenerateTitle: (context) =>
            AppLocalizations.of(context)!.appNameTitle,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.theme,
        darkTheme: AppTheme.darkTheme,
        themeMode: themeMode,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router,
        builder: (context, child) {
          return MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(fontScale)),
            child: Shortcuts(
              shortcuts: <ShortcutActivator, Intent>{
                LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.keyK):
                    const CommandPaletteIntent(),
                LogicalKeySet(
                        LogicalKeyboardKey.control, LogicalKeyboardKey.keyK):
                    const CommandPaletteIntent(),
                LogicalKeySet(LogicalKeyboardKey.f11):
                    const FullscreenToggleIntent(),
              },
              child: Actions(
                actions: <Type, Action<Intent>>{
                  CommandPaletteIntent: CallbackAction<CommandPaletteIntent>(
                    onInvoke: (CommandPaletteIntent intent) {
                      if (kioskShortcutsBlocked()) return null;
                      CommandPalette.showFromRouter(router);
                      return null;
                    },
                  ),
                  FullscreenToggleIntent:
                      CallbackAction<FullscreenToggleIntent>(
                    onInvoke: (FullscreenToggleIntent intent) {
                      if (kioskShortcutsBlocked()) return null;
                      toggleFullscreen();
                      return null;
                    },
                  ),
                },
                child: child!,
              ),
            ),
          );
        },
      ),
    );
  }
}

/// What replaces a widget whose build threw. Release: a neutral, textless
/// placeholder (students must never see exception text or an error message —
/// the failure is logged and crash-reported elsewhere). Debug: the exception,
/// for the developer. Not localized on purpose: it has no text at all in
/// release.
@visibleForTesting
Widget buildErrorPlaceholder(FlutterErrorDetails details, {bool? debug}) {
  if (debug ?? kDebugMode) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Material(
        color: const Color(0xFF1B1B1F),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Text(
              details.exceptionAsString(),
              style: const TextStyle(color: Colors.white, fontSize: 14),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    );
  }
  return Builder(builder: (context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ColoredBox(
      color: dark ? AppColors.darkBg : AppColors.bg,
      child: const Center(
        child: Icon(Icons.hourglass_empty_rounded,
            color: AppColors.ink3, size: 36),
      ),
    );
  });
}

/// True while a student test is on screen: the command palette (jump to any
/// screen) and the F11 window-mode toggle must do nothing then. Either flag
/// is enough — the engine registers with [HeartbeatService]; every runner
/// holds the [ActiveTestGate].
@visibleForTesting
bool kioskShortcutsBlocked() =>
    HeartbeatService.instance.testScreenActive || ActiveTestGate.active.value;

class CommandPaletteIntent extends Intent {
  const CommandPaletteIntent();
}

class FullscreenToggleIntent extends Intent {
  const FullscreenToggleIntent();
}

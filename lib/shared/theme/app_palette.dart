import 'package:flutter/material.dart';

/// Brightness-aware neutral palette. Originally the login screen palette;
/// now shared so other screens can follow dark mode.
///
/// Brand/accent/error/ok/secondary colours are NOT here: they stay static
/// `AppColors` constants in both modes.
class AppPalette {
  // ── Login palette (original fields, values unchanged) ─────────────────────
  final Color canvas;
  final Color canvasWarm;
  final Color surface;
  final Color fieldFill;
  final Color segmentTrack;
  final Color muted;
  final Color hover;
  final Color border;
  final Color cardBorder;
  final Color ink1;
  final Color ink2;
  final Color ink3;
  final Color brandMuted;
  final Color success;
  final Color successMuted;

  /// Text-button / violet label ink. Light value == AppColors.primary; the
  /// indigo is unreadable on dark surfaces.
  final Color link;

  // ── Neutrals mirroring AppColors (light value == the AppColors constant) ──
  // Note: light `surface`, `border`, `ink2`, `ink3` above already equal
  // AppColors.surface/border/ink2/ink3, so screens can use those directly.

  /// Mirrors AppColors.ink1 in light mode (differs from login [ink1]).
  final Color text1;

  /// Mirrors AppColors.bg in light mode.
  final Color bg;

  /// Mirrors AppColors.pageBg in light mode.
  final Color pageBg;

  /// Mirrors AppColors.charcoal in light mode.
  final Color charcoal;

  /// Mirrors AppColors.stone in light mode.
  final Color stone;

  /// Mirrors AppColors.gray50 in light mode.
  final Color gray50;

  /// Mirrors AppColors.gray100 in light mode.
  final Color gray100;

  /// Mirrors AppColors.gray200 in light mode.
  final Color gray200;

  /// Mirrors AppColors.gray700 in light mode.
  final Color gray700;

  const AppPalette({
    required this.canvas,
    required this.canvasWarm,
    required this.surface,
    required this.fieldFill,
    required this.segmentTrack,
    required this.muted,
    required this.hover,
    required this.border,
    required this.cardBorder,
    required this.ink1,
    required this.ink2,
    required this.ink3,
    required this.brandMuted,
    required this.success,
    required this.successMuted,
    required this.link,
    required this.text1,
    required this.bg,
    required this.pageBg,
    required this.charcoal,
    required this.stone,
    required this.gray50,
    required this.gray100,
    required this.gray200,
    required this.gray700,
  });

  static AppPalette of(BuildContext c) => AppPalette.from(c);

  factory AppPalette.from(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark
        ? const AppPalette(
            canvas: Color(0xFF121214),
            canvasWarm: Color(0xFF171412),
            surface: Color(0xFF1E1E22),
            fieldFill: Color(0xFF232328),
            segmentTrack: Color(0xFF28282E),
            muted: Color(0xFF28282E),
            hover: Color(0xFF303037),
            border: Color(0xFF38383F),
            cardBorder: Color(0x0FFFFFFF),
            ink1: Color(0xFFF7F7F8),
            ink2: Color(0xFFA1A1AA),
            ink3: Color(0xFF71717A),
            brandMuted: Color(0xFF3B261C),
            success: Color(0xFF22C98B),
            successMuted: Color(0xFF17352C),
            link: Color(0xFFA78BFA),
            text1: Color(0xFFF7F7F8),
            bg: Color(0xFF121214),
            pageBg: Color(0xFF121214),
            charcoal: Color(0xFFF7F7F8),
            stone: Color(0xFFA1A1AA),
            gray50: Color(0xFF232328),
            gray100: Color(0xFF28282E),
            gray200: Color(0xFF38383F),
            gray700: Color(0xFFD4D4D8),
          )
        : const AppPalette(
            canvas: Color(0xFFF8F9FA),
            canvasWarm: Color(0xFFFAF7F2),
            surface: Color(0xFFFFFFFF),
            fieldFill: Color(0xFFFFFFFF),
            segmentTrack: Color(0xFFF3F4F6),
            muted: Color(0xFFF7F7F8),
            hover: Color(0xFFF5F5F5),
            border: Color(0xFFE5E7EB),
            cardBorder: Color(0xFFF0F1F3),
            ink1: Color(0xFF171717),
            ink2: Color(0xFF6B7280),
            ink3: Color(0xFF9CA3AF),
            brandMuted: Color(0xFFFFF1E6),
            success: Color(0xFF0F9A6E),
            successMuted: Color(0xFFECFDF5),
            link: Color(0xFF4F46E5),
            text1: Color(0xFF1A1A1A),
            bg: Color(0xFFF8F8F6),
            pageBg: Color(0xFFFAFAFA),
            charcoal: Color(0xFF111111),
            stone: Color(0xFF737373),
            gray50: Color(0xFFF9FAFB),
            gray100: Color(0xFFF3F4F6),
            gray200: Color(0xFFE5E7EB),
            gray700: Color(0xFF374151),
          );
  }
}

extension AppPaletteX on BuildContext {
  AppPalette get pal => AppPalette.from(this);

  bool get isDark => Theme.of(this).brightness == Brightness.dark;

  /// A pastel `*Muted` background in light; a faint [accent] wash on dark.
  Color tint(Color lightMuted, Color accent) =>
      isDark ? accent.withValues(alpha: .16) : lightMuted;
}

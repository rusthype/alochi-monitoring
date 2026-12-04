// lib/shared/widgets/student_kpi_tile.dart
//
// Generalized (public) version of my_tests_screen.dart's private
// `_StudentProfileCard._kpiTile` instance method, extracted into a
// standalone StatelessWidget. Visuals unchanged.
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/student_palette.dart';

class KpiTile extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final Color iconBg;
  final String label;
  final String value;

  const KpiTile({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.iconBg,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    final pal = StudentPalette(Theme.of(context).brightness == Brightness.dark);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
      decoration: BoxDecoration(color: pal.chipBg, borderRadius: AppRadii.roundedMd),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            // Dark: a wash of the icon's own colour instead of the pastel.
            decoration: BoxDecoration(
                color: pal.isDark ? iconColor.withValues(alpha: .2) : iconBg,
                shape: BoxShape.circle),
            alignment: Alignment.center,
            child: Icon(icon,
                color: pal.isDark
                    ? Color.lerp(iconColor, Colors.white, .35)
                    : iconColor,
                size: 20),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(value,
                    style: AppTextStyles.titleLarge.copyWith(
                        fontWeight: FontWeight.w800,
                        fontSize: 18,
                        color: pal.ink1)),
                Text(label,
                    style: AppTextStyles.caption.copyWith(color: pal.ink3)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

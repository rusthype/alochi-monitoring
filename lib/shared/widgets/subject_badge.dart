// lib/shared/widgets/subject_badge.dart
//
// Generalized (public) versions of my_tests_screen.dart's private
// `_SubjectBox` and `_StudentTestCard._subjectBadge()` instance method.
// [subjectBadge] takes the raw subject string directly (was previously an
// instance method reading `test.subject`) — same math/english/other switch,
// same visuals.
import 'package:flutter/material.dart';

/// 40x40 rounded-square leading icon box for a subject badge.
class SubjectBox extends StatelessWidget {
  final Color bg;

  /// Icon / text colour of [child]; on dark also the source of the wash.
  final Color ink;
  final Widget child;
  const SubjectBox(
      {super.key, required this.bg, required this.ink, required this.child});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fg = isDark ? Color.lerp(ink, Colors.white, .45)! : ink;
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
          color: isDark ? ink.withValues(alpha: .24) : bg,
          borderRadius: BorderRadius.circular(10)),
      alignment: Alignment.center,
      child: IconTheme.merge(
        data: IconThemeData(color: fg),
        child:
            DefaultTextStyle.merge(style: TextStyle(color: fg), child: child),
      ),
    );
  }
}

/// Subject icon badge: math/english/other, matched case-insensitively.
Widget subjectBadge(String subject) {
  final s = subject.toLowerCase();
  if (s == 'math') {
    return const SubjectBox(
      bg: Color(0xFFEDE7F6),
      ink: Color(0xFF673AB7),
      child: Icon(Icons.calculate_rounded, size: 22),
    );
  }
  if (s == 'english') {
    return const SubjectBox(
      bg: Color(0xFFE8F5E9),
      ink: Color(0xFF2E7D32),
      child: Text('EN',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
    );
  }
  return const SubjectBox(
    bg: Color(0xFFE3F2FD),
    ink: Color(0xFF1976D2),
    child: Icon(Icons.description_rounded, size: 22),
  );
}

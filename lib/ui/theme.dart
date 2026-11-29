import 'package:material_ui/material_ui.dart';

abstract final class MaokaiColors {
  static const canvas = Color(0xFF0C1318);
  static const panel = Color(0xFF141E25);
  static const raised = Color(0xFF1C2931);
  static const border = Color(0xFF35464E);
  static const foreground = Color(0xFFF2F5F3);
  static const muted = Color(0xFFA8B7BC);
  static const accent = Color(0xFF9CE6CA);
  static const ink = Color(0xFF10271D);
}

ThemeData maokaiTheme({required bool television}) {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: MaokaiColors.accent,
        brightness: Brightness.dark,
      ).copyWith(
        primary: MaokaiColors.accent,
        onPrimary: MaokaiColors.ink,
        surface: MaokaiColors.canvas,
        surfaceContainer: MaokaiColors.panel,
        surfaceContainerHigh: MaokaiColors.raised,
        onSurface: MaokaiColors.foreground,
        onSurfaceVariant: MaokaiColors.muted,
        outline: MaokaiColors.border,
        error: const Color(0xFFFFB4AB),
      );

  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: MaokaiColors.canvas,
    visualDensity: television
        ? VisualDensity.standard
        : VisualDensity.adaptivePlatformDensity,
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  return base.copyWith(
    appBarTheme: const AppBarTheme(
      backgroundColor: MaokaiColors.canvas,
      foregroundColor: MaokaiColors.foreground,
      scrolledUnderElevation: 0,
    ),
    dividerTheme: const DividerThemeData(
      color: MaokaiColors.border,
      thickness: 1,
    ),
    textTheme: base.textTheme.copyWith(
      displaySmall: base.textTheme.displaySmall?.copyWith(
        fontWeight: FontWeight.w700,
        letterSpacing: -1.6,
      ),
      headlineMedium: base.textTheme.headlineMedium?.copyWith(
        fontWeight: FontWeight.w700,
        letterSpacing: -0.7,
      ),
      titleLarge: base.textTheme.titleLarge?.copyWith(
        fontWeight: FontWeight.w600,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style:
          FilledButton.styleFrom(
            shape: shape,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            minimumSize: const Size(48, 48),
          ).copyWith(
            side: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.focused)
                  ? const BorderSide(color: Colors.white, width: 2)
                  : BorderSide.none,
            ),
          ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style:
          OutlinedButton.styleFrom(
            shape: shape,
            padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 13),
            minimumSize: const Size(48, 48),
            foregroundColor: MaokaiColors.foreground,
          ).copyWith(
            side: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.focused)
                  ? const BorderSide(color: MaokaiColors.accent, width: 2)
                  : const BorderSide(color: MaokaiColors.border),
            ),
          ),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: MaokaiColors.canvas,
      border: OutlineInputBorder(
        borderSide: const BorderSide(color: MaokaiColors.border),
        borderRadius: BorderRadius.circular(12),
      ),
      enabledBorder: OutlineInputBorder(
        borderSide: const BorderSide(color: MaokaiColors.border),
        borderRadius: BorderRadius.circular(12),
      ),
      focusedBorder: OutlineInputBorder(
        borderSide: const BorderSide(color: MaokaiColors.accent, width: 2),
        borderRadius: BorderRadius.circular(12),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
    ),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: MaokaiColors.raised,
      contentTextStyle: TextStyle(color: MaokaiColors.foreground),
    ),
  );
}

class MaokaiMark extends StatelessWidget {
  const MaokaiMark({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final icon = Container(
      width: 37,
      height: 37,
      decoration: BoxDecoration(
        color: MaokaiColors.accent,
        borderRadius: BorderRadius.circular(11),
      ),
      alignment: Alignment.center,
      child: const Icon(
        Icons.play_arrow_rounded,
        color: MaokaiColors.ink,
        size: 27,
      ),
    );
    if (compact) return icon;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        icon,
        const SizedBox(width: 10),
        const Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              'Maokai',
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w700,
                letterSpacing: -1.1,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

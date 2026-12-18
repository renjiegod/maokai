import 'package:material_ui/material_ui.dart';

abstract final class MaokaiColors {
  static const canvas = Color(0xFF080D12);
  static const surface = Color(0xFF0E161D);
  static const panel = Color(0xFF121C24);
  static const raised = Color(0xFF1A2731);
  static const border = Color(0xFF2C3E49);
  static const foreground = Color(0xFFF3F7F6);
  static const muted = Color(0xFF9FB2BA);
  static const accent = Color(0xFF8BE8C8);
  static const gold = Color(0xFFFFD27D);
  static const ink = Color(0xFF0D241A);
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
    // A remote has no pointer, so the control it is on must stand out.
    // Material's own focus overlay is too faint for a TV across the room.
    focusColor: television ? tvFocusOverlay : null,
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  // On TV every button and chip is outlined while it has focus. The ring
  // follows the focused state, which Material sets whatever the focus
  // highlight mode; widgets drawn without a ring, such as list tiles and
  // menu entries, get the overlay above (see useTelevisionFocusHighlights).
  final ring = television ? focusRing(MaokaiColors.accent) : null;
  final ringStyle = ButtonStyle(side: ring);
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
    dialogTheme: DialogThemeData(
      backgroundColor: MaokaiColors.panel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: MaokaiColors.border),
      ),
    ),
    textTheme: base.textTheme.copyWith(
      displaySmall: base.textTheme.displaySmall?.copyWith(
        fontWeight: FontWeight.w700,
        letterSpacing: -1.4,
      ),
      headlineMedium: base.textTheme.headlineMedium?.copyWith(
        fontWeight: FontWeight.w700,
        letterSpacing: -0.6,
      ),
      titleLarge: base.textTheme.titleLarge?.copyWith(
        fontWeight: FontWeight.w700,
        letterSpacing: -0.2,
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
    textButtonTheme: television ? TextButtonThemeData(style: ringStyle) : null,
    // Filled icon buttons are accent-coloured, so their ring is white.
    iconButtonTheme: television
        ? IconButtonThemeData(
            style: ButtonStyle(side: focusRing(MaokaiColors.foreground)),
          )
        : null,
    elevatedButtonTheme: television
        ? ElevatedButtonThemeData(style: ringStyle)
        : null,
    menuButtonTheme: television ? MenuButtonThemeData(style: ringStyle) : null,
    chipTheme: television ? ChipThemeData(side: _chipRing) : null,
    switchTheme: television ? SwitchThemeData(overlayColor: _toggle) : null,
    checkboxTheme: television ? CheckboxThemeData(overlayColor: _toggle) : null,
    radioTheme: television ? RadioThemeData(overlayColor: _toggle) : null,
  );
}

/// The overlay on a focused list tile, menu entry or card on TV.
final tvFocusOverlay = MaokaiColors.accent.withValues(alpha: 0.28);

/// A 2-pixel [color] outline while focused, and the control's own border
/// otherwise.
WidgetStateProperty<BorderSide?> focusRing(Color color) =>
    WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.focused)
          ? BorderSide(color: color, width: 2)
          : null,
    );

final _chipRing = WidgetStateBorderSide.resolveWith(
  (states) => states.contains(WidgetState.focused)
      ? const BorderSide(color: MaokaiColors.accent, width: 2)
      : null,
);

final _toggle = WidgetStateProperty.resolveWith<Color?>(
  (states) => states.contains(WidgetState.focused) ? tvFocusOverlay : null,
);

/// Shows Material's focus highlights whenever a widget has focus on TV.
///
/// Material draws them only in [FocusHighlightMode.traditional], and
/// Flutter keeps touch mode for keys it takes for a virtual keyboard's, such
/// as remote keys some TVs and the emulator inject. A TV has nothing to
/// touch, so the highlight follows focus alone. Returns a callback that
/// restores the automatic strategy.
VoidCallback useTelevisionFocusHighlights() {
  final focus = FocusManager.instance;
  final previous = focus.highlightStrategy;
  focus.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
  return () {
    if (focus.highlightStrategy == FocusHighlightStrategy.alwaysTraditional) {
      focus.highlightStrategy = previous;
    }
  };
}

/// A group of related controls in the desktop navigation row.
class BrowseBar extends StatelessWidget {
  const BrowseBar({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Material(
    color: MaokaiColors.panel,
    shape: const StadiumBorder(side: BorderSide(color: MaokaiColors.border)),
    child: Padding(
      padding: const EdgeInsets.all(4),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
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

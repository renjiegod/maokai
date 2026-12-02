import 'dart:convert';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../ui/client_preferences.dart';

/// Text colors offered for subtitles.
enum SubtitleColor {
  white('白色', Color(0xFFFFFFFF)),
  yellow('黄色', Color(0xFFFFE14D)),
  gray('浅灰', Color(0xFFD0D0D0)),
  cyan('青色', Color(0xFF7FE3FF)),
  green('绿色', Color(0xFF9DEB8C)),
  orange('橙色', Color(0xFFFFB45C));

  const SubtitleColor(this.label, this.color);

  final String label;
  final Color color;
}

/// How subtitle text stands out from the picture.
enum SubtitleEdge {
  outline('描边'),
  shadow('阴影'),
  box('半透明背景');

  const SubtitleEdge(this.label);

  final String label;
}

/// The look of text subtitles on this device, applied by every engine.
///
/// [size] is a percentage of the standard size, a text height of about 5% of
/// the picture. [lift] raises subtitles above their standard position by a
/// percentage of the picture height. ASS subtitles keep their own styling and
/// only follow size and position.
@immutable
class SubtitleStyle {
  const SubtitleStyle({
    this.size = 100,
    this.lift = 0,
    this.color = SubtitleColor.white,
    this.edge = SubtitleEdge.outline,
    this.bold = false,
  });

  factory SubtitleStyle.fromJson(Map<String, Object?> json) {
    // Saved values snap to the nearest step within the range.
    int step(String key, int fallback, int min, int max, int interval) {
      final value = json[key];
      if (value is! num || !value.isFinite) return fallback;
      return min +
          ((value.clamp(min, max) - min) / interval).round() * interval;
    }

    return SubtitleStyle(
      size: step('size', 100, minSize, maxSize, sizeStep),
      lift: step('lift', 0, 0, maxLift, liftStep),
      color:
          SubtitleColor.values.asNameMap()[json['color']] ??
          SubtitleColor.white,
      edge:
          SubtitleEdge.values.asNameMap()[json['edge']] ?? SubtitleEdge.outline,
      bold: json['bold'] == true,
    );
  }

  static const minSize = 50;
  static const maxSize = 200;
  static const sizeStep = 10;
  static const maxLift = 30;
  static const liftStep = 2;

  final int size;
  final int lift;
  final SubtitleColor color;
  final SubtitleEdge edge;
  final bool bold;

  double get scale => size / 100;
  bool get isDefault => this == const SubtitleStyle();

  String get sizeLabel => '$size%';
  String get liftLabel => lift == 0 ? '默认' : '上移 $lift%';

  SubtitleStyle larger() => copyWith(size: size + sizeStep);
  SubtitleStyle smaller() => copyWith(size: size - sizeStep);
  SubtitleStyle raised() => copyWith(lift: lift + liftStep);
  SubtitleStyle lowered() => copyWith(lift: lift - liftStep);

  SubtitleStyle copyWith({
    int? size,
    int? lift,
    SubtitleColor? color,
    SubtitleEdge? edge,
    bool? bold,
  }) => SubtitleStyle(
    size: (size ?? this.size).clamp(minSize, maxSize),
    lift: (lift ?? this.lift).clamp(0, maxLift),
    color: color ?? this.color,
    edge: edge ?? this.edge,
    bold: bold ?? this.bold,
  );

  Map<String, Object?> toJson() => {
    'size': size,
    'lift': lift,
    'color': color.name,
    'edge': edge.name,
    'bold': bold,
  };

  @override
  bool operator ==(Object other) =>
      other is SubtitleStyle &&
      other.size == size &&
      other.lift == lift &&
      other.color == color &&
      other.edge == edge &&
      other.bold == bold;

  @override
  int get hashCode => Object.hash(size, lift, color, edge, bold);

  @override
  String toString() => 'SubtitleStyle(${jsonEncode(toJson())})';
}

/// The subtitle style of this device. It is not synced, because screens
/// differ.
class SubtitleStyleStore extends ChangeNotifier {
  SubtitleStyleStore([PreferenceStore? preferences])
    : _preferences = preferences ?? SharedPreferenceStore();

  static const _key = 'subtitles.style';

  final PreferenceStore _preferences;
  SubtitleStyle style = const SubtitleStyle();
  Future<void>? _loading;
  bool _edited = false;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final raw = await _preferences.read(_key);
      final decoded = raw == null ? null : jsonDecode(raw);
      // A change made while loading wins over the saved style.
      if (decoded is Map<String, Object?> && !_edited) {
        style = SubtitleStyle.fromJson(decoded);
      }
    } catch (error) {
      debugPrint('Subtitle style unavailable: $error');
    }
    notifyListeners();
  }

  Future<void> update(SubtitleStyle next) async {
    _edited = true;
    if (next == style) return;
    style = next;
    notifyListeners();
    try {
      await _preferences.write(_key, jsonEncode(next.toJson()));
    } catch (error) {
      // The style still applies until the app closes.
      debugPrint('Subtitle style not saved: $error');
    }
  }

  Future<void> reset() => update(const SubtitleStyle());
}

/// Subtitle [text] drawn by Flutter near the bottom of the box it is given,
/// sized to the box height. Used where no engine draws the subtitles, and for
/// the preview in the settings.
class SubtitleLayer extends StatelessWidget {
  const SubtitleLayer({super.key, required this.text, required this.style});

  final String text;
  final SubtitleStyle style;

  /// The standard text size, as a share of the picture height. Media3 uses
  /// the same.
  static const standardSize = 0.0533;

  /// The standard gap below subtitles, as a share of the picture height.
  static const standardBottom = 0.06;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      if (text.trim().isEmpty || !bounds.hasBoundedHeight) {
        return const SizedBox.shrink();
      }
      final height = bounds.maxHeight;
      // Text follows the height of a 16:9 picture here, so that a portrait
      // screen does not get huge text.
      final picture = math.min(height, bounds.maxWidth * 9 / 16);
      return Padding(
        padding: EdgeInsets.fromLTRB(
          bounds.maxWidth * 0.05,
          0,
          bounds.maxWidth * 0.05,
          height * (standardBottom + style.lift / 100),
        ),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: _SubtitleText(
            text: text,
            style: style,
            fontSize: math.max(6, picture * standardSize * style.scale),
          ),
        ),
      );
    },
  );
}

class _SubtitleText extends StatelessWidget {
  const _SubtitleText({
    required this.text,
    required this.style,
    required this.fontSize,
  });

  final String text;
  final SubtitleStyle style;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final base = TextStyle(
      fontSize: fontSize,
      height: 1.25,
      color: style.color.color,
      fontWeight: style.bold ? FontWeight.w700 : FontWeight.w500,
      shadows: style.edge == SubtitleEdge.shadow
          ? [
              Shadow(
                color: const Color(0xC0000000),
                offset: Offset(fontSize * 0.06, fontSize * 0.06),
                blurRadius: fontSize * 0.1,
              ),
            ]
          : null,
    );
    Text line(TextStyle textStyle) => Text(
      text,
      textAlign: TextAlign.center,
      textScaler: TextScaler.noScaling,
      style: textStyle,
    );
    return switch (style.edge) {
      // A stroked copy under the text draws the outline.
      SubtitleEdge.outline => Stack(
        alignment: Alignment.center,
        children: [
          line(
            base.copyWith(
              foreground: Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = fontSize * 0.12
                ..strokeJoin = StrokeJoin.round
                ..color = const Color(0xFF000000),
            ),
          ),
          line(base),
        ],
      ),
      SubtitleEdge.shadow => line(base),
      SubtitleEdge.box => DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0x99000000),
          borderRadius: BorderRadius.circular(fontSize * 0.15),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: fontSize * 0.35,
            vertical: fontSize * 0.08,
          ),
          child: line(base),
        ),
      ),
    };
  }
}

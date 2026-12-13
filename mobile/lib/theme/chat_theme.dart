import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';


/// A colour theme for the chat screen: wallpaper colours and my bubble colours (light + dark).
class ChatThemeDef {
  const ChatThemeDef(this.id, this.name, this.light, this.dark, this.lightPattern, this.darkPattern, this.mine, this.mineDark);
  final String id;
  final String name;
  final List<Color> light; // wallpaper gradient (light mode)
  final List<Color> dark; // wallpaper gradient (dark mode)
  final Color lightPattern;
  final Color darkPattern;
  final List<Color> mine; // my bubble gradient (light mode)
  final List<Color> mineDark; // my bubble gradient (dark mode)
}

const chatThemes = <ChatThemeDef>[
  // Default: Hushavia — a quiet, cool-neutral wallpaper with a fine texture; my messages on a soft violet
  // tint with dark text (light mode) / deep brand violet (dark mode); white cards for others.
  // (the neutrals carry a faint touch of the brand violet, the texture dots are violet-grey: still Hushavia)
  ChatThemeDef('hush', 'Hushavia', [Color(0xFFEFECF8), Color(0xFFE6E7F2)], [Color(0xFF14121C), Color(0xFF171621)], Color(0xFFD8D3EA),
      Color(0xFF282438), [Color(0xFFEDE8FC), Color(0xFFE4DDFA)], [Color(0xFF4B3F7E), Color(0xFF43386F)]),
  // Sapphire — a clear indigo gradient for my messages, calm white cards for others.
  ChatThemeDef('classic', 'Sapphire', [Color(0xFFEEF1F8), Color(0xFFE7EBF5)], [Color(0xFF0A0D18), Color(0xFF0D1122)], Color(0xFFDDE3EF),
      Color(0xFF161B30), [Color(0xFF3442B8), Color(0xFF5A5CE6)], [Color(0xFF2F3CA6), Color(0xFF4D52D0)]),
  ChatThemeDef('teal', 'Teal', [Color(0xFFE6F3F1), Color(0xFFD8ECE8)], [Color(0xFF061614), Color(0xFF0A221F)], Color(0xFFCCE5E0),
      Color(0xFF12312C), [Color(0xFF0E6F68), Color(0xFF159488)], [Color(0xFF0E6A63), Color(0xFF13877C)]),
  ChatThemeDef('graphite', 'Graphite', [Color(0xFFEDEEF0), Color(0xFFE3E5E9)], [Color(0xFF0C0D10), Color(0xFF121418)], Color(0xFFD8DBE0),
      Color(0xFF1C1F25), [Color(0xFF2D333F), Color(0xFF4A5263)], [Color(0xFF3A4150), Color(0xFF545D71)]),
  ChatThemeDef('royal', 'Royal', [Color(0xFFEDEAFB), Color(0xFFE2DDF7)], [Color(0xFF100D22), Color(0xFF171230)], Color(0xFFD9D2F5),
      Color(0xFF221C42), [Color(0xFF3C2E99), Color(0xFF5B48CB)], [Color(0xFF45369F), Color(0xFF6352D2)]),
  ChatThemeDef('ocean', 'Ocean', [Color(0xFFDDEFFB), Color(0xFFC6E2F6)], [Color(0xFF07182A), Color(0xFF0C2840)], Color(0xFFBFDDF2),
      Color(0xFF12324D), [Color(0xFF1767CF), Color(0xFF2A7CCB)], [Color(0xFF1558B0), Color(0xFF2673BE)]),
  ChatThemeDef('forest', 'Forest', [Color(0xFFE2F4EA), Color(0xFFCCEADB)], [Color(0xFF08190F), Color(0xFF0E271B)], Color(0xFFC3E5D2),
      Color(0xFF143424), [Color(0xFF0B7A5A), Color(0xFF0C7F63)], [Color(0xFF0A6B50), Color(0xFF0C7860)]),
  ChatThemeDef('sunset', 'Coral', [Color(0xFFFFEEE6), Color(0xFFFFE1E8)], [Color(0xFF21101A), Color(0xFF2D1323)], Color(0xFFFFD8CE),
      Color(0xFF3A1A2C), [Color(0xFFE2553A), Color(0xFFD63F73)], [Color(0xFFC9452D), Color(0xFFB8356A)]),
  ChatThemeDef('lavender', 'Lavender', [Color(0xFFEDE9FF), Color(0xFFDFD8FF)], [Color(0xFF120F26), Color(0xFF1A1636)], Color(0xFFD9D1FA),
      Color(0xFF241F45), [Color(0xFF5B4BD6), Color(0xFF8E7CF8)], [Color(0xFF4F41BF), Color(0xFF7765E6)]),
  ChatThemeDef('gold', 'Gold', [Color(0xFFFBF3E2), Color(0xFFF3E4C2)], [Color(0xFF17130A), Color(0xFF221B0D)], Color(0xFFEEDDB7),
      Color(0xFF2E2512), [Color(0xFF8A6A24), Color(0xFF93702A)], [Color(0xFF7F6224), Color(0xFF8F6E2E)]),
  ChatThemeDef('midnight', 'Midnight', [Color(0xFFE4E6EE), Color(0xFFD5D9E5)], [Color(0xFF000000), Color(0xFF07080F)], Color(0xFFCDD1DE),
      Color(0xFF10121C), [Color(0xFF0E1122), Color(0xFF232945)], [Color(0xFF1C2140), Color(0xFF2B3360)]),
  // Hushavia Plus themes
  ChatThemeDef('aurora_gold', 'Aurora Gold', [Color(0xFFFFF4E0), Color(0xFFFFE3EC)], [Color(0xFF1A1208), Color(0xFF241226)], Color(0xFFF9DFC2),
      Color(0xFF2E1D20), [Color(0xFFF09819), Color(0xFFE8407A)], [Color(0xFFD9861A), Color(0xFFCC3A70)]),
  ChatThemeDef('neon', 'Midnight Neon', [Color(0xFFE6F7FF), Color(0xFFF1E6FF)], [Color(0xFF05040F), Color(0xFF0E0628)], Color(0xFFD3EEFA),
      Color(0xFF1A1240), [Color(0xFF00B4DB), Color(0xFF8E2DE2)], [Color(0xFF0098C2), Color(0xFF7A26CC)]),
  ChatThemeDef('rose_quartz', 'Rose Quartz', [Color(0xFFFFEEF3), Color(0xFFF3E9FF)], [Color(0xFF1C0D15), Color(0xFF1B1028)], Color(0xFFF7DCE6),
      Color(0xFF2E1A2A), [Color(0xFFE96FA4), Color(0xFFA77BF3)], [Color(0xFFD35B90), Color(0xFF9167DE)]),
  ChatThemeDef('emerald', 'Emerald Palace', [Color(0xFFE6F6EE), Color(0xFFF6EFD9)], [Color(0xFF04140D), Color(0xFF14130A)], Color(0xFFCFE9DA),
      Color(0xFF16301F), [Color(0xFF0B7A55), Color(0xFFC9A04A)], [Color(0xFF0A6A4A), Color(0xFFB08A3C)]),
  ChatThemeDef('velvet', 'Royal Velvet', [Color(0xFFF2E9FA), Color(0xFFFAF1DE)], [Color(0xFF12061E), Color(0xFF1C1208)], Color(0xFFE4D3F2),
      Color(0xFF2A1640), [Color(0xFF5B1F8C), Color(0xFFB8862B)], [Color(0xFF4F1A7A), Color(0xFFA27524)]),
  ChatThemeDef('cyber', 'Cyber Pulse', [Color(0xFFEFF9FF), Color(0xFFFFEAF8)], [Color(0xFF03030A), Color(0xFF0A0216)], Color(0xFFD9F0FB),
      Color(0xFF18103A), [Color(0xFFE0207F), Color(0xFF0B84B5)], [Color(0xFFC81B72), Color(0xFF0A7AA8)]),
  ChatThemeDef('sakura', 'Sakura', [Color(0xFFFFF0F4), Color(0xFFFDF7FA)], [Color(0xFF1A0C12), Color(0xFF140E14)], Color(0xFFF8DCE5),
      Color(0xFF331B26), [Color(0xFFFF8FB1), Color(0xFFF15C8E)], [Color(0xFFE0759A), Color(0xFFD64C7C)]),
  ChatThemeDef('arctic', 'Arctic Mint', [Color(0xFFE8FBF7), Color(0xFFEAF2FF)], [Color(0xFF041615), Color(0xFF07101F)], Color(0xFFCDEFE8),
      Color(0xFF103230), [Color(0xFF13C2A3), Color(0xFF3F7CF4)], [Color(0xFF0FA68B), Color(0xFF3468D6)]),
];

/// Themes only Hushavia Plus members can pick.
const plusThemes = {'aurora_gold', 'neon', 'rose_quartz', 'emerald', 'velvet', 'cyber', 'sakura', 'arctic'};

ChatThemeDef chatThemeById(String id) => chatThemes.firstWhere((t) => t.id == id, orElse: () => chatThemes.first);

/// What the user picked: a theme, a background pattern, or their own photo.
class ChatAppearance {
  const ChatAppearance({this.themeId = 'hush', this.pattern = 'texture', this.photoPath, this.dim = 0.15, this.blur = false});

  final String themeId;
  final String pattern; // texture (default) | doodle | dots | none
  final String? photoPath;
  final double dim; // 0..0.7 darkening over a photo
  final bool blur;

  ChatThemeDef get def => chatThemeById(themeId);

  ChatAppearance copyWith({String? themeId, String? pattern, String? photoPath, bool clearPhoto = false, double? dim, bool? blur}) => ChatAppearance(
        themeId: themeId ?? this.themeId,
        pattern: pattern ?? this.pattern,
        photoPath: clearPhoto ? null : (photoPath ?? this.photoPath),
        dim: dim ?? this.dim,
        blur: blur ?? this.blur,
      );

  String toJson() => jsonEncode({'v': 2, 't': themeId, 'p': pattern, if (photoPath != null) 'f': photoPath, 'd': dim, 'b': blur});

  static ChatAppearance fromJson(String? s) {
    if (s == null || s.isEmpty) return const ChatAppearance();
    try {
      final j = jsonDecode(s) as Map;
      final photo = j['f'] as String?;
      return ChatAppearance(
        themeId: (j['t'] ?? 'hush') as String,
        // before v2 "doodle" was simply the default: those chats get the new calmer texture
        pattern: j['v'] == null && (j['p'] == null || j['p'] == 'doodle') ? 'texture' : j['p'] as String,
        photoPath: photo != null && File(photo).existsSync() ? photo : null,
        dim: ((j['d'] ?? 0.15) as num).toDouble(),
        blur: j['b'] == true,
      );
    } catch (_) {
      return const ChatAppearance();
    }
  }
}

/// Gives the chat screen's widgets (bubbles, colours) the current chat appearance.
class ChatThemeScope extends InheritedWidget {
  const ChatThemeScope({super.key, required this.appearance, required super.child});
  final ChatAppearance appearance;

  static ChatAppearance? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<ChatThemeScope>()?.appearance;

  @override
  bool updateShouldNotify(ChatThemeScope old) => old.appearance.themeId != appearance.themeId ||
      old.appearance.pattern != appearance.pattern ||
      old.appearance.photoPath != appearance.photoPath ||
      old.appearance.dim != appearance.dim ||
      old.appearance.blur != appearance.blur;
}

/// My bubble gradient for the current chat theme (null outside a themed chat).
LinearGradient? mineGradientOf(BuildContext context) {
  final a = ChatThemeScope.maybeOf(context);
  if (a == null) return null;
  final dark = Theme.of(context).brightness == Brightness.dark;
  final c = dark ? a.def.mineDark : a.def.mine;
  return LinearGradient(colors: c, begin: Alignment.topLeft, end: Alignment.bottomRight);
}

final _softBubble = <Color, bool>{};

/// True when my bubbles are light (soft lilac), so their text and icons are dark.
bool softMineOf(BuildContext context) {
  final appearance = ChatThemeScope.maybeOf(context);
  if (appearance == null) return false;
  final theme = appearance.def;
  final colors = Theme.of(context).brightness == Brightness.dark ? theme.mineDark : theme.mine;
  return _softBubble.putIfAbsent(colors.first, () => colors.first.computeLuminance() > 0.5);
}

/// Colours for things drawn on my bubble: white on a deep bubble, dark ink on a soft one.
class MineInk {
  static const ink = Color(0xFF1C1838); // text on a soft bubble
  static const accent = Color(0xFF5433C5); // names, links, icons on a soft bubble
  static Color text(BuildContext c) => softMineOf(c) ? ink : Colors.white;
  static Color muted(BuildContext c) => softMineOf(c) ? const Color(0xFF575273) : Colors.white70;
  /// a round button / chip on my bubble
  static Color fill(BuildContext c) => softMineOf(c) ? accent : Colors.white.withValues(alpha: 0.18);
  /// progress / waveform colour on my bubble
  static Color line(BuildContext c) => softMineOf(c) ? accent : Colors.white;
}

/// Chat background: theme gradient + pattern, or a photo (dimmed / blurred).
class ChatBackground extends StatelessWidget {
  const ChatBackground({super.key, required this.appearance, required this.child, this.screenHeight = false});
  final ChatAppearance appearance;

  /// Keep the wallpaper at the full screen height (the chat screen, where the keyboard opens).
  final bool screenHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final def = appearance.def;
    final photo = appearance.photoPath;
    Widget bg;
    if (photo != null) {
      // decode at screen size, not the camera's full resolution
      final size = MediaQuery.sizeOf(context);
      final dpr = MediaQuery.devicePixelRatioOf(context);
      Widget img = Image.file(File(photo),
          fit: BoxFit.cover, width: double.infinity, height: double.infinity, gaplessPlayback: true, cacheHeight: (size.height * dpr).round());
      if (appearance.blur) img = ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14), child: img);
      bg = Stack(fit: StackFit.expand, children: [
        img,
        ColoredBox(color: Colors.black.withValues(alpha: (appearance.dim + (dark ? 0.2 : 0)).clamp(0.0, 0.85))),
      ]);
    } else {
      bg = CustomPaint(
        painter: _PatternPainter(
          colors: dark ? def.dark : def.light,
          ink: dark ? def.darkPattern : def.lightPattern,
          pattern: appearance.pattern,
        ),
        isComplex: true,
        child: const SizedBox.expand(),
      );
    }
    // its own layer: painted once, not again on every scroll frame of the messages above it.
    // It keeps the full screen height: when the keyboard opens it isn't squeezed (and repainted /
    // re-blurred on every frame of the keyboard sliding up), the keyboard simply covers its bottom.
    return LayoutBuilder(builder: (context, box) {
      final screenH = MediaQuery.sizeOf(context).height;
      final h = !box.hasBoundedHeight ? screenH : (screenHeight ? math.max(box.maxHeight, screenH) : box.maxHeight);
      return Stack(clipBehavior: Clip.hardEdge, children: [
        Positioned(top: 0, left: 0, right: 0, height: h, child: RepaintBoundary(child: bg)),
        Positioned.fill(child: child),
      ]);
    });
  }
}

class _PatternPainter extends CustomPainter {
  _PatternPainter({required this.colors, required this.ink, required this.pattern});
  final List<Color> colors;
  final Color ink;
  final String pattern;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..shader = LinearGradient(colors: colors, begin: Alignment.topLeft, end: Alignment.bottomRight).createShader(rect));
    if (pattern == 'texture') {
      // a fine, even dot grid at low contrast plus a soft light from the top: calm, like paper
      final glow = Paint()
        ..shader = RadialGradient(
          center: const Alignment(0, -1.1),
          radius: 1.25,
          colors: [Colors.white.withValues(alpha: colors.first.computeLuminance() > 0.5 ? 0.55 : 0.04), Colors.transparent],
        ).createShader(rect);
      canvas.drawRect(rect, glow);
      final p = Paint()..color = ink;
      const gap = 18.0;
      for (var y = gap / 2; y < size.height; y += gap) {
        for (var x = gap / 2; x < size.width; x += gap) {
          canvas.drawCircle(Offset(x, y), 0.85, p);
        }
      }
    } else if (pattern == 'dots') {
      final p = Paint()..color = ink;
      const gap = 22.0;
      for (var y = 0.0, row = 0; y < size.height + gap; y += gap, row++) {
        for (var x = (row.isOdd ? gap / 2 : 0.0); x < size.width + gap; x += gap) {
          canvas.drawCircle(Offset(x, y), 1.7, p);
        }
      }
    } else if (pattern == 'doodle') {
      final stroke = Paint()
        ..color = ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      const cell = 76.0;
      var i = 0;
      for (var y = -10.0; y < size.height + cell; y += cell) {
        for (var x = -10.0 + ((y / cell).round().isOdd ? cell / 2 : 0); x < size.width + cell; x += cell) {
          canvas.save();
          canvas.translate(x + 20, y + 20);
          canvas.rotate((i * 37 % 50 - 25) * math.pi / 180);
          _doodle(canvas, i % 8, stroke);
          canvas.restore();
          i++;
        }
      }
    }
  }

  void _doodle(Canvas c, int k, Paint p) {
    switch (k) {
      case 0: // chat bubble
        c.drawRRect(RRect.fromLTRBR(-12, -9, 12, 7, const Radius.circular(7)), p);
        c.drawLine(const Offset(-6, 7), const Offset(-9, 13), p);
        break;
      case 1: // heart
        final h = Path()
          ..moveTo(0, 9)
          ..cubicTo(-14, 0, -8, -11, 0, -4)
          ..cubicTo(8, -11, 14, 0, 0, 9);
        c.drawPath(h, p);
        break;
      case 2: // star
        final s = Path();
        for (var j = 0; j < 10; j++) {
          final r = j.isEven ? 11.0 : 5.0;
          final a = -math.pi / 2 + j * math.pi / 5;
          j == 0 ? s.moveTo(r * math.cos(a), r * math.sin(a)) : s.lineTo(r * math.cos(a), r * math.sin(a));
        }
        s.close();
        c.drawPath(s, p);
        break;
      case 3: // paper plane
        final pl = Path()
          ..moveTo(-11, 1)
          ..lineTo(12, -9)
          ..lineTo(3, 10)
          ..lineTo(0, 2)
          ..close();
        c.drawPath(pl, p);
        break;
      case 4: // moon
        final m = Path()
          ..addArc(Rect.fromCircle(center: Offset.zero, radius: 10), math.pi * 0.35, math.pi * 1.3)
          ..arcTo(Rect.fromCircle(center: const Offset(4, -2), radius: 8), math.pi * 1.45, -math.pi * 1.0, false);
        c.drawPath(m, p);
        break;
      case 5: // music note
        c.drawCircle(const Offset(-5, 7), 4, p);
        c.drawLine(const Offset(-1, 7), const Offset(-1, -10), p);
        c.drawLine(const Offset(-1, -10), const Offset(8, -7), p);
        break;
      case 6: // smile
        c.drawCircle(Offset.zero, 10, p);
        c.drawArc(Rect.fromCircle(center: const Offset(0, 1), radius: 5.5), 0.3, math.pi - 0.6, false, p);
        break;
      default: // sparkle
        c.drawLine(const Offset(0, -10), const Offset(0, 10), p);
        c.drawLine(const Offset(-10, 0), const Offset(10, 0), p);
        c.drawLine(const Offset(-5, -5), const Offset(5, 5), p);
        c.drawLine(const Offset(5, -5), const Offset(-5, 5), p);
    }
  }

  @override
  bool shouldRepaint(covariant _PatternPainter old) => old.colors != colors || old.ink != ink || old.pattern != pattern;
}

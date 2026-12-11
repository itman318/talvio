import 'package:flutter/material.dart';

/// Hushavia's look ("Midnight & Violet"): deep ink surfaces, one calm violet accent, mint for "secure",
/// champagne gold for Hushavia Plus, Plus Jakarta Sans type. Change these constants to re-brand the app.
class Brand {
  Brand._();

  static const font = 'Jakarta';

  // core palette
  static const primary = Color(0xFF6D4AFF); // Hush Violet
  static const primaryDeep = Color(0xFF5232E0);
  static const primaryLight = Color(0xFFB5A3FF);
  static const rose = Color(0xFFE0417A);
  static const accent = Color(0xFF369982); // Signal Mint: online, read, secure, success
  static const amber = Color(0xFFF5B544);
  static const ink = Color(0xFF292634); // headers, my bubbles, dark surfaces
  static const inkSoft = Color(0xFF383344);
  /// Secondary text/icons readable on both the light and the dark background.
  /// Secondary text (times, subtitles, hints). One grey per mode, both easy to read:
  /// light #6D6879 (5.1:1 on the light background), dark #9A96A8 (5.5:1 on dark cards).
  static const mutedLight = Color(0xFF6D6879);
  static const mutedDark = Color(0xFF9A96A8);
  /// Set by the app for the mode on screen (see main.dart).
  static bool darkNow = false;
  static Color get muted => darkNow ? mutedDark : mutedLight;
  static const faint = Color(0xFF959AAF);
  static const premium = Color(0xFFC9A45C); // champagne gold (Hushavia Plus)
  static const violet = Color(0xFF7C5CFF);
  static const sky = Color(0xFF3C9BEA);
  static const green = Color(0xFF22B573);

  /// Signature "Aurora" gradient: orchid to plum. Buttons, badges, story rings, highlights.
  static const aurora = LinearGradient(
    colors: [Color(0xFF9A7BFF), Color(0xFF6D4AFF), Color(0xFF4A2FD8)],
    stops: [0, 0.5, 1],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  /// A very light aurora wash for backgrounds behind illustrations and headers.
  static LinearGradient auroraSoft(bool dark) => LinearGradient(
        colors: dark
            ? const [Color(0xFF1E1A3E), Color(0xFF16233A)]
            : const [Color(0xFFF1EDFF), Color(0xFFECE7FF), Color(0xFFE7F1ED)],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      );

  // gradients
  static const mineGradient = LinearGradient(colors: [Color(0xFF7E62FF), Color(0xFF5B3CEB)], begin: Alignment.topLeft, end: Alignment.bottomRight);
  static const storyGradient = SweepGradient(colors: [Color(0xFF9A7BFF), Color(0xFF6D4AFF), Color(0xFF3FD8C0), Color(0xFF8F72FF), Color(0xFF9A7BFF)]);
  static const heroGradient = LinearGradient(colors: [Color(0xFF9A7BFF), primary, Color(0xFF4A2FD8)], begin: Alignment.topLeft, end: Alignment.bottomRight);
  static const plusGradient = LinearGradient(colors: [Color(0xFFE6C987), Color(0xFFC9A45C), Color(0xFFA9853F)], begin: Alignment.topLeft, end: Alignment.bottomRight);

  /// Avatar gradients (initials avatars get one of these by id) — muted, jewel-toned.
  static const avatarGradients = [
    [Color(0xFFF59A82), Color(0xFFDA6A52)],
    [Color(0xFFE884A8), Color(0xFFC4547E)],
    [Color(0xFF9C8DF0), Color(0xFF6A59D8)],
    [Color(0xFF55C4B2), Color(0xFF26968A)],
    [Color(0xFFEFC37C), Color(0xFFD89C45)],
    [Color(0xFF74AEEA), Color(0xFF4881CF)],
    [Color(0xFF82C79A), Color(0xFF44A068)],
    [Color(0xFF9AA2BE), Color(0xFF636B89)],
  ];

  static final _lightTheme = _theme(Brightness.light);
  static final _darkTheme = _theme(Brightness.dark);

  static final _lilacLight = _theme(Brightness.light, softLilac: true);
  static final _lilacDark = _theme(Brightness.dark, softLilac: true);

  static ThemeData light({bool softLilac = false}) => softLilac ? _lilacLight : _lightTheme;
  static ThemeData dark({bool softLilac = false}) => softLilac ? _lilacDark : _darkTheme;

  static ThemeData _theme(Brightness b, {bool softLilac = false}) {
    final dark = b == Brightness.dark;
    final bg = softLilac
        ? (dark ? const Color(0xFF1B1822) : const Color(0xFFFBF9FD))
        : dark ? const Color(0xFF191820) : const Color(0xFFF8F9FC);
    final surface = dark ? const Color(0xFF23212B) : Colors.white;
    final classicScheme = ColorScheme.fromSeed(seedColor: primary, brightness: b).copyWith(
      primary: dark ? primaryLight : primary,
      onPrimary: dark ? ink : Colors.white,
      secondary: accent,
      tertiary: rose,
      surface: surface,
      surfaceContainerHighest: dark ? const Color(0xFF37323F) : const Color(0xFFEEEBF8),
      surfaceContainerHigh: dark ? const Color(0xFF302C37) : const Color(0xFFF3F1FA),
      surfaceContainer: dark ? const Color(0xFF2C2932) : const Color(0xFFF8F9FC),
      surfaceContainerLow: dark ? const Color(0xFF26232D) : const Color(0xFFFFFFFF),
      onSurface: dark ? const Color(0xFFF3EFF5) : const Color(0xFF23212B),
      onSurfaceVariant: dark ? const Color(0xFFBDB5C7) : const Color(0xFF625D6C),
      outline: dark ? const Color(0xFF3A4060) : const Color(0xFFD5D9E4),
      outlineVariant: dark ? const Color(0xFF39353F) : const Color(0xFFE6E1E9),
    );
    final scheme = softLilac ? classicScheme.copyWith(
      primary: dark ? const Color(0xFFD4B8FA) : const Color(0xFF7045A9),
      surfaceContainer: bg,
      surfaceContainerHigh: dark ? const Color(0xFF322B3D) : const Color(0xFFF4EFF8),
      surfaceContainerHighest: dark ? const Color(0xFF3E344A) : const Color(0xFFEDE6F5),
      onSurface: dark ? const Color(0xFFF5EFFA) : const Color(0xFF27222D),
      onSurfaceVariant: dark ? const Color(0xFFC7BBCF) : const Color(0xFF64596C),
      outlineVariant: dark ? const Color(0xFF42394B) : const Color(0xFFE8E1EC),
    ) : classicScheme;
    final base = ThemeData(useMaterial3: true, colorScheme: scheme, brightness: b, fontFamily: font);
    final text = base.textTheme.apply(bodyColor: scheme.onSurface, displayColor: scheme.onSurface).copyWith(
          headlineSmall: base.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.6, color: scheme.onSurface),
          titleLarge: base.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.3, color: scheme.onSurface),
          titleMedium: base.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600, color: scheme.onSurface),
          bodyMedium: base.textTheme.bodyMedium?.copyWith(height: 1.43, color: scheme.onSurface),
        );
    final radius12 = BorderRadius.circular(12);
    return base.copyWith(
      scaffoldBackgroundColor: bg,
      textTheme: text,
      // screens slide in quickly (about a quarter of a second) — the app feels light and immediate
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: QuickSlideTransitionsBuilder(),
        TargetPlatform.windows: QuickSlideTransitionsBuilder(),
        TargetPlatform.linux: QuickSlideTransitionsBuilder(),
        TargetPlatform.macOS: QuickSlideTransitionsBuilder(),
      }),
      // a clean, quick ripple (the sparkle one is slower to draw)
      splashFactory: InkRipple.splashFactory,
      splashColor: primary.withValues(alpha: dark ? 0.16 : 0.10),
      highlightColor: primary.withValues(alpha: dark ? 0.08 : 0.05),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: dark ? primaryLight : primary,
        selectionColor: primary.withValues(alpha: dark ? 0.45 : 0.24),
        selectionHandleColor: dark ? primaryLight : primary,
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: dark ? primaryLight : primary,
        unselectedLabelColor: scheme.onSurfaceVariant,
        indicatorColor: dark ? primaryLight : primary,
        indicatorSize: TabBarIndicatorSize.label,
        dividerColor: Colors.transparent,
        labelStyle: const TextStyle(fontFamily: font, fontWeight: FontWeight.w700, fontSize: 14.5),
        unselectedLabelStyle: const TextStyle(fontFamily: font, fontWeight: FontWeight.w600, fontSize: 14.5),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(color: dark ? const Color(0xFF262B49) : ink, borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(fontFamily: font, color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w500),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        waitDuration: const Duration(milliseconds: 400),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thickness: const WidgetStatePropertyAll(3.5),
        radius: const Radius.circular(4),
        thumbColor: WidgetStatePropertyAll(scheme.onSurface.withValues(alpha: 0.22)),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: dark ? primaryLight : primary,
        inactiveTrackColor: scheme.outlineVariant,
        thumbColor: dark ? primaryLight : primary,
        overlayColor: primary.withValues(alpha: 0.14),
        trackHeight: 3.5,
      ),
      appBarTheme: AppBarTheme(
        toolbarHeight: softLilac ? 52 : null,
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        backgroundColor: bg,
        foregroundColor: scheme.onSurface,
        titleTextStyle: TextStyle(fontFamily: font, fontSize: 21, fontWeight: FontWeight.w700, color: scheme.onSurface, letterSpacing: -0.5),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: softLilac ? scheme.primary : primary,
        foregroundColor: softLilac ? scheme.onPrimary : Colors.white,
        elevation: 2,
        highlightElevation: 4,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(20))),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primary,
          foregroundColor: Colors.white,
          disabledBackgroundColor: scheme.onSurface.withAlpha(30),
          minimumSize: const Size(64, 48),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontFamily: font, fontWeight: FontWeight.w700, fontSize: 15, letterSpacing: 0.1),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          side: BorderSide(color: scheme.outline),
          textStyle: const TextStyle(fontFamily: font, fontWeight: FontWeight.w600),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: scheme.primary, textStyle: const TextStyle(fontFamily: font, fontWeight: FontWeight.w600)),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? (dark ? const Color(0xFF5A48C9) : primary) : Colors.transparent),
          foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : scheme.onSurface),
          side: WidgetStatePropertyAll(BorderSide(color: scheme.outlineVariant)),
          shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: radius12)),
          textStyle: const WidgetStatePropertyAll(TextStyle(fontFamily: font, fontWeight: FontWeight.w600)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest,
        hintStyle: TextStyle(color: scheme.onSurfaceVariant),
        labelStyle: TextStyle(color: scheme.onSurfaceVariant),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: scheme.primary, width: 1.6)),
        errorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: dark ? const Color(0xFFFF6369) : const Color(0xFFC62F35), width: 1.2)),
        focusedErrorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFFE5484D), width: 1.6)),
        disabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
        floatingLabelStyle: WidgetStateTextStyle.resolveWith(
          (st) => TextStyle(fontWeight: FontWeight.w600, color: st.contains(WidgetState.error) ? (dark ? const Color(0xFFFF6369) : const Color(0xFFC62F35)) : (st.contains(WidgetState.focused) ? scheme.primary : scheme.onSurfaceVariant)),
        ),
        prefixIconColor: WidgetStateColor.resolveWith((st) => st.contains(WidgetState.focused) ? scheme.primary : scheme.onSurfaceVariant),
        suffixIconColor: scheme.onSurfaceVariant,
        helperStyle: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
        counterStyle: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11.5),
        errorStyle: TextStyle(color: dark ? const Color(0xFFFF6369) : const Color(0xFFC62F35), fontSize: 12.5, fontWeight: FontWeight.w600),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: surface,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: BorderSide(color: scheme.outlineVariant.withValues(alpha: dark ? 0.7 : 0.6))),
      ),
      chipTheme: base.chipTheme.copyWith(
        shape: RoundedRectangleBorder(borderRadius: radius12),
        side: BorderSide.none,
        backgroundColor: scheme.surfaceContainerHighest,
        selectedColor: dark ? const Color(0xFF5A48C9) : primary,
        labelStyle: TextStyle(fontFamily: font, fontWeight: FontWeight.w600, color: scheme.onSurface),
        secondaryLabelStyle: const TextStyle(fontFamily: font, fontWeight: FontWeight.w700, color: Colors.white),
        checkmarkColor: Colors.white,
        showCheckmark: false,
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 68,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        backgroundColor: surface,
        indicatorColor: dark ? const Color(0xFF40364F) : const Color(0xFFECE7FF),
        indicatorShape: const StadiumBorder(),
        labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
              fontFamily: font,
              fontSize: 12,
              fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
              color: s.contains(WidgetState.selected) ? scheme.onSurface : scheme.onSurfaceVariant,
            )),
        iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(
              color: s.contains(WidgetState.selected) ? (dark ? primaryLight : primary) : scheme.onSurfaceVariant,
            )),
      ),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        iconColor: scheme.onSurfaceVariant,
        titleTextStyle: TextStyle(fontFamily: font, fontSize: 15.5, fontWeight: FontWeight.w600, color: scheme.onSurface),
        subtitleTextStyle: TextStyle(fontFamily: font, fontSize: 13.5, color: scheme.onSurfaceVariant),
      ),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant.withValues(alpha: 0.7), thickness: 0.8, space: 1),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        titleTextStyle: TextStyle(fontFamily: font, fontSize: 19, fontWeight: FontWeight.w800, color: scheme.onSurface),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: scheme.outlineVariant)),
        textStyle: TextStyle(fontFamily: font, fontSize: 14.5, color: scheme.onSurface),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: dark ? const Color(0xFF262B49) : ink,
        contentTextStyle: const TextStyle(fontFamily: font, color: Colors.white, fontWeight: FontWeight.w500),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      badgeTheme: const BadgeThemeData(backgroundColor: primary, textColor: Colors.white),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: scheme.primary),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : null),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? accent : null),
        trackOutlineColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.transparent : null),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? primary : null),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      ),
      radioTheme: RadioThemeData(fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? primary : scheme.onSurfaceVariant)),
    );
  }
}

/// The app's mark: a speech bubble folded from one sheet of paper, in a violet circle
/// (drawn, so no image asset is needed — same art as the app icon).
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 72});
  final double size;

  @override
  Widget build(BuildContext context) {
    // Align(1,1) keeps the mark square even inside a Column that stretches its children.
    return Align(
      widthFactor: 1,
      heightFactor: 1,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: [Color(0xFF8F72FF), Color(0xFF4E2FE0)], begin: Alignment(-0.7, -1), end: Alignment(0.7, 1)),
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: const Color(0xFF6D4AFF).withAlpha(70), blurRadius: size * 0.3, offset: Offset(0, size * 0.1))],
        ),
        child: CustomPaint(painter: _MarkPainter()),
      ),
    );
  }
}

/// The folded bubble: upper fold white, lower fold lilac, a mint "seal" dot (100-unit box).
class _MarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size s) {
    final k = s.shortestSide / 100;
    canvas.save();
    canvas.scale(k);
    Path poly(List<double> p) {
      final path = Path()..moveTo(p[0], p[1]);
      for (var i = 2; i < p.length; i += 2) {
        path.lineTo(p[i], p[i + 1]);
      }
      return path..close();
    }

    Paint paint(Color c) => Paint()
      ..color = c
      ..style = PaintingStyle.fill;
    Paint edge(Color c) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeJoin = StrokeJoin.round;
    final up = poly(const [27, 29, 73, 29, 73, 61]);
    final low = poly(const [27, 29, 73, 61, 49, 61, 32, 76, 36, 61, 27, 61]);
    canvas.drawPath(up, paint(Colors.white));
    canvas.drawPath(up, edge(Colors.white));
    canvas.drawPath(low, paint(const Color(0xFFD6CBFF)));
    canvas.drawPath(low, edge(const Color(0xFFD6CBFF)));
    canvas.drawCircle(const Offset(66, 36), 2.6, paint(const Color(0xFF5EF0D2)));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Soft dotted wallpaper behind chats.
class ChatWallpaper extends StatelessWidget {
  const ChatWallpaper({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return CustomPaint(
      painter: _DotsPainter(
        bg: dark ? const Color(0xFF0B0D17) : const Color(0xFFEEF1F7),
        dot: dark ? const Color(0xFF161A2C) : const Color(0xFFE1E5EE),
      ),
      child: child,
    );
  }
}

class _DotsPainter extends CustomPainter {
  _DotsPainter({required this.bg, required this.dot});
  final Color bg;
  final Color dot;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = bg);
    final p = Paint()..color = dot;
    const gap = 22.0;
    for (var y = 0.0, row = 0; y < size.height + gap; y += gap, row++) {
      for (var x = (row.isOdd ? gap / 2 : 0.0); x < size.width + gap; x += gap) {
        canvas.drawCircle(Offset(x, y), 1.6, p);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DotsPainter old) => old.bg != bg || old.dot != dot;
}


/// A quick page change: the new screen slides in from the right while the one below drifts a little
/// to the left (230 ms in, 200 ms back). Light and immediate, with no zoom or long fade.
class QuickSlideTransitionsBuilder extends PageTransitionsBuilder {
  const QuickSlideTransitionsBuilder();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 200);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 170);

  static final _in = Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero);
  static final _under = Tween<Offset>(begin: Offset.zero, end: const Offset(-0.22, 0));

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    final curve = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
    final under = CurvedAnimation(parent: secondaryAnimation, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
    return SlideTransition(
      position: _under.animate(under),
      child: SlideTransition(
        position: _in.animate(curve),
        child: DecoratedBox(
          // a faint edge shadow so the incoming screen reads as a sheet on top
          decoration: BoxDecoration(boxShadow: [
            BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 14, offset: const Offset(-2, 0)),
          ]),
          child: child,
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';

import 'brand.dart';
import 'look.dart';

/// "Cloud": a softer look for Hushavia, kept as a draft (not used by the app yet).
///
/// Same brand (violet, Jakarta type) but quieter: pearl backgrounds, borderless cards with rounder
/// corners, a gentler lilac accent, lighter headings, airy spacing, and screens that open with a short
/// glide + fade (150 ms) instead of a full slide.
///
/// To try it: in main.dart use `SoftTheme.light()` / `SoftTheme.dark()` in place of Brand.light() / dark().
class SoftTheme {
  SoftTheme._();

  static const lilac = Color(0xFF7A68F0); // a softer Hush Violet
  static const lilacLight = Color(0xFFB9ADFF);

  static final _light = _build(Brightness.light);
  static final _dark = _build(Brightness.dark);
  static ThemeData light() => _light;
  static ThemeData dark() => _dark;

  static ThemeData _build(Brightness b) {
    final dark = b == Brightness.dark;
    final base = dark ? Brand.dark() : Brand.light();
    final bg = dark ? const Color(0xFF15141B) : const Color(0xFFF5F4FA);
    final surface = dark ? const Color(0xFF1E1D26) : Colors.white;
    final raised = dark ? const Color(0xFF282633) : const Color(0xFFEFEDF7);
    final ink = dark ? const Color(0xFFEDEBF3) : const Color(0xFF2A2833);
    final soft = dark ? const Color(0xFFA9A5B8) : const Color(0xFF75717F);
    final accent = dark ? lilacLight : lilac;
    final tint = dark ? const Color(0xFF332D4D) : const Color(0xFFEDE9FE);
    final scheme = base.colorScheme.copyWith(
      primary: accent,
      onPrimary: dark ? const Color(0xFF1E1A33) : Colors.white,
      primaryContainer: tint,
      onPrimaryContainer: dark ? lilacLight : const Color(0xFF4A3CC0),
      surface: surface,
      surfaceContainerLowest: bg,
      surfaceContainerLow: surface,
      surfaceContainer: bg,
      surfaceContainerHigh: raised,
      surfaceContainerHighest: raised,
      onSurface: ink,
      onSurfaceVariant: soft,
      outline: dark ? const Color(0xFF35333F) : const Color(0xFFE1DEEA),
      outlineVariant: dark ? const Color(0xFF2B2934) : const Color(0xFFECEAF2),
    );
    const font = Brand.font;
    final r = BorderRadius.circular(18);
    final text = base.textTheme.apply(bodyColor: ink, displayColor: ink).copyWith(
          headlineSmall: base.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.4, color: ink),
          titleLarge: base.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600, letterSpacing: -0.2, color: ink),
          titleMedium: base.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600, color: ink),
          bodyMedium: base.textTheme.bodyMedium?.copyWith(height: 1.45, color: ink),
        );
    return base.copyWith(
      colorScheme: scheme,
      extensions: const [HushLook.soft],
      scaffoldBackgroundColor: bg,
      canvasColor: bg,
      textTheme: text,
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: SoftGlideTransitionsBuilder(),
        TargetPlatform.iOS: SoftGlideTransitionsBuilder(),
        TargetPlatform.windows: SoftGlideTransitionsBuilder(),
        TargetPlatform.linux: SoftGlideTransitionsBuilder(),
        TargetPlatform.macOS: SoftGlideTransitionsBuilder(),
      }),
      splashFactory: InkRipple.splashFactory,
      splashColor: lilac.withValues(alpha: dark ? 0.12 : 0.07),
      highlightColor: lilac.withValues(alpha: dark ? 0.06 : 0.035),
      appBarTheme: base.appBarTheme.copyWith(
        backgroundColor: bg,
        foregroundColor: ink,
        titleTextStyle: TextStyle(fontFamily: font, fontSize: 20, fontWeight: FontWeight.w600, color: ink, letterSpacing: -0.3),
      ),
      cardTheme: CardThemeData(elevation: 0, color: surface, margin: EdgeInsets.zero, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24))),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: accent,
        foregroundColor: scheme.onPrimary,
        elevation: 0,
        focusElevation: 0,
        hoverElevation: 0,
        highlightElevation: 0,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(22))),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: scheme.onPrimary,
          minimumSize: const Size(64, 50),
          shape: const StadiumBorder(),
          textStyle: const TextStyle(fontFamily: font, fontWeight: FontWeight.w600, fontSize: 15),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: const StadiumBorder(),
          side: BorderSide(color: scheme.outline),
          minimumSize: const Size(64, 48),
          textStyle: const TextStyle(fontFamily: font, fontWeight: FontWeight.w600),
        ),
      ),
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: accent, textStyle: const TextStyle(fontFamily: font, fontWeight: FontWeight.w600))),
      inputDecorationTheme: base.inputDecorationTheme.copyWith(
        fillColor: raised,
        border: OutlineInputBorder(borderRadius: r, borderSide: BorderSide.none),
        enabledBorder: OutlineInputBorder(borderRadius: r, borderSide: BorderSide.none),
        disabledBorder: OutlineInputBorder(borderRadius: r, borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(borderRadius: r, borderSide: BorderSide(color: accent.withValues(alpha: 0.7), width: 1.4)),
      ),
      chipTheme: base.chipTheme.copyWith(
        shape: const StadiumBorder(),
        backgroundColor: raised,
        selectedColor: tint,
        labelStyle: TextStyle(fontFamily: font, fontWeight: FontWeight.w600, color: ink),
        secondaryLabelStyle: TextStyle(fontFamily: font, fontWeight: FontWeight.w700, color: scheme.onPrimaryContainer),
      ),
      navigationBarTheme: base.navigationBarTheme.copyWith(
        height: 66,
        backgroundColor: surface,
        indicatorColor: tint,
        iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(color: s.contains(WidgetState.selected) ? accent : soft)),
        labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
              fontFamily: font,
              fontSize: 11.5,
              fontWeight: s.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w500,
              color: s.contains(WidgetState.selected) ? ink : soft,
            )),
      ),
      tabBarTheme: base.tabBarTheme.copyWith(labelColor: accent, indicatorColor: accent, unselectedLabelColor: soft),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 18),
        minVerticalPadding: 10,
        iconColor: soft,
        titleTextStyle: TextStyle(fontFamily: font, fontSize: 15.5, fontWeight: FontWeight.w500, color: ink),
        subtitleTextStyle: TextStyle(fontFamily: font, fontSize: 13.5, color: soft),
      ),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 0.6, space: 1),
      dialogTheme: base.dialogTheme.copyWith(
        backgroundColor: surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        titleTextStyle: TextStyle(fontFamily: font, fontSize: 19, fontWeight: FontWeight.w700, color: ink),
      ),
      bottomSheetTheme: base.bottomSheetTheme.copyWith(
        backgroundColor: surface,
        dragHandleColor: scheme.outline,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      ),
      popupMenuTheme: base.popupMenuTheme.copyWith(
        color: surface,
        elevation: 6,
        shadowColor: Colors.black.withValues(alpha: dark ? 0.5 : 0.12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      snackBarTheme: base.snackBarTheme.copyWith(
        backgroundColor: dark ? const Color(0xFF2E2C38) : const Color(0xFF2A2833),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : null),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? accent : null),
        trackOutlineColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.transparent : null),
      ),
      checkboxTheme: base.checkboxTheme.copyWith(
        fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? accent : null),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      ),
      radioTheme: RadioThemeData(fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? accent : soft)),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: accent),
      badgeTheme: BadgeThemeData(backgroundColor: accent, textColor: scheme.onPrimary),
      sliderTheme: base.sliderTheme.copyWith(activeTrackColor: accent, thumbColor: accent, inactiveTrackColor: scheme.outline),
      textSelectionTheme: TextSelectionThemeData(cursorColor: accent, selectionColor: accent.withValues(alpha: 0.28), selectionHandleColor: accent),
    );
  }
}

/// Screens open with a short glide and fade: the new screen comes in from 8% to the right while it
/// fades in (150 ms), the one below just dims a touch. Little movement, so it feels soft and instant,
/// and only two cheap layers are animated (no shadow, no full-width slide).
class SoftGlideTransitionsBuilder extends PageTransitionsBuilder {
  const SoftGlideTransitionsBuilder();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 150);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 130);

  static final _in = Tween<Offset>(begin: const Offset(0.08, 0), end: Offset.zero);
  static final _dim = Tween<double>(begin: 1, end: 0.94);

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    final curve = CurvedAnimation(parent: animation, curve: Curves.easeOutQuart, reverseCurve: Curves.easeInQuad);
    final under = CurvedAnimation(parent: secondaryAnimation, curve: Curves.easeOut);
    return FadeTransition(
      opacity: _dim.animate(under),
      child: FadeTransition(
        opacity: curve,
        child: SlideTransition(position: _in.animate(curve), child: child),
      ),
    );
  }
}

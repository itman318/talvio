import 'mascot.dart';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'avatar.dart';

import '../theme/brand.dart';
import '../theme/look.dart';

/// Shared "premium" building blocks: gradient buttons, grouped settings cards, empty states.

/// Main call-to-action button with the Aurora gradient and a soft glow.
class AuroraButton extends StatelessWidget {
  const AuroraButton({super.key, required this.label, required this.onPressed, this.icon, this.busy = false, this.height = 52});
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool busy;
  final double height;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !busy;
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 150),
      opacity: enabled || busy ? 1 : 0.5,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: Brand.aurora,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [BoxShadow(color: Brand.rose.withValues(alpha: 0.32), blurRadius: 18, offset: const Offset(0, 8))],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: enabled ? onPressed : null,
            child: SizedBox(
              height: height,
              width: double.infinity,
              child: Center(
                child: busy
                    ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                    : Row(mainAxisSize: MainAxisSize.min, children: [
                        if (icon != null) ...[Icon(icon, color: Colors.white, size: 20), const SizedBox(width: 8)],
                        Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15.5, letterSpacing: 0.1)),
                      ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Round gradient floating button.
class AuroraFab extends StatelessWidget {
  const AuroraFab({super.key, required this.icon, required this.onPressed, this.tooltip});
  final IconData icon;
  final VoidCallback onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final btn = DecoratedBox(
      decoration: BoxDecoration(
        gradient: Brand.aurora,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: Brand.rose.withValues(alpha: 0.4), blurRadius: 20, offset: const Offset(0, 8))],
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onPressed,
          child: SizedBox(width: 60, height: 60, child: Icon(icon, color: Colors.white, size: 26)),
        ),
      ),
    );
    return tooltip == null ? btn : Tooltip(message: tooltip!, child: btn);
  }
}

/// Gradient pill with a number (unread counters).
class CountBadge extends StatelessWidget {
  const CountBadge(this.count, {super.key, this.muted = false});
  final int count;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 22),
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 7),
      decoration: BoxDecoration(
        gradient: muted ? null : Brand.aurora,
        color: muted ? Brand.faint : null,
        borderRadius: BorderRadius.circular(11),
      ),
      // widthFactor 1: the pill hugs the number (never stretches to fill a ListTile)
      child: Center(
        widthFactor: 1,
        child: Text(count > 999 ? '999+' : '$count', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
      ),
    );
  }
}

/// A rounded card holding a group of settings rows (iOS-style inset grouped list).
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, this.title, required this.children});
  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final look = HushLook.of(context);
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      rows.add(children[i]);
      if (i < children.length - 1) rows.add(Divider(height: 1, thickness: 0.7, indent: 62, color: dark ? Colors.white.withValues(alpha: 0.06) : const Color(0xFFEDEFF5)));
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (title != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 8, 6, 8),
            child: look.capsHeaders
                ? Text(title!.toUpperCase(), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.8, color: Theme.of(context).colorScheme.onSurfaceVariant))
                : Text(_sentence(title!), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
        // a Material, so a tap shows its ripple on the card
        Material(
          color: Theme.of(context).colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(look.cardRadius),
            side: !look.cardBorder ? BorderSide.none : BorderSide(color: dark ? Colors.white.withValues(alpha: 0.08) : Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.5)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(children: rows),
        ),
      ]),
    );
  }
}

/// "YOUR ACCOUNT" / "Your account" → "Your account".
String _sentence(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1).toLowerCase();

/// One settings row: coloured rounded icon tile, title, optional subtitle and trailing text.
class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.danger = false,
    this.trailingWidget,
    this.maxSubtitleLines = 2,
  });
  final IconData icon;
  final Color color;
  final String title;
  final String? subtitle;
  final String? trailing;
  final VoidCallback? onTap;
  final bool danger;
  final Widget? trailingWidget;
  final int maxSubtitleLines;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 14, vertical: subtitle == null ? 12 : 10),
        // the row's own width, not the screen's: in a narrow pane (tablet, desktop, a dialog) a share of
        // the screen width was wider than the row and overflowed
        child: LayoutBuilder(builder: (context, box) => Row(children: [
          Container(
            width: 36,
            height: 36,
            // soft tinted tile with the coloured glyph: calmer than solid colour blocks, and cheap to draw
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(HushLook.of(context).roundIcons ? 18 : 11), color: color.withValues(alpha: Theme.of(context).brightness == Brightness.dark ? 0.20 : 0.12)),
            child: Icon(icon, color: color, size: 19),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500, letterSpacing: -0.1, color: danger ? scheme.error : scheme.onSurface)),
              if (subtitle != null)
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Text(subtitle!, maxLines: maxSubtitleLines, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
                ),
            ]),
          ),
          // the value on the right takes only the room it needs (at most ~40% of the row): the title used
          // to get only half the row and wrapped ("Last seen &\nonline") next to a short value
          if (trailing != null)
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * 0.38),
              child: Padding(padding: const EdgeInsets.only(left: 10), child: Text(trailing!, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.end, style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant))),
            ),
          if (trailingWidget != null) Padding(padding: const EdgeInsets.only(left: 8), child: trailingWidget!),
          if (onTap != null && !danger && trailingWidget == null) Icon(Icons.chevron_right_rounded, size: 21, color: scheme.onSurfaceVariant.withValues(alpha: 0.45)),
        ])),
      ),
    );
  }
}

/// Friendly empty screen with Tavi, our animated mascot.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, this.tali = 'think', this.pose, required this.title, this.subtitle, this.action, this.onAction});
  final String tali; // older name-based pick: hello | think | cool
  final TaviPose? pose;
  final String title;
  final String? subtitle;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          AppMascot(pose: pose ?? taviPoseByName(const {'hello': 'wave', 'think': 'think', 'cool': 'cool'}[tali]) ?? TaviPose.idle, size: 150),
          const SizedBox(height: 12),
          Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, letterSpacing: -0.3)),
          if (subtitle != null) ...[
            const SizedBox(height: 6),
            Text(subtitle!, textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, height: 1.4)),
          ],
          if (action != null && onAction != null) ...[
            const SizedBox(height: 20),
            SizedBox(width: 220, child: AuroraButton(label: action!, onPressed: onAction, height: 48)),
          ],
        ]),
      ),
    );
  }
}


/// Settings row with a switch on the right (the whole row toggles it).
class SettingsSwitchTile extends StatelessWidget {
  const SettingsSwitchTile({super.key, required this.icon, required this.color, required this.title, this.subtitle, required this.value, required this.onChanged});
  final IconData icon;
  final Color color;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => SettingsTile(
        icon: icon,
        color: color,
        title: title,
        subtitle: subtitle,
        onTap: onChanged == null ? null : () => onChanged!(!value),
        trailingWidget: Switch(value: value, onChanged: onChanged),
      );
}

/// Big profile header used by people, groups and channels: soft aurora backdrop (or the blurred photo),
/// ringed avatar (tap → full-screen photo), name with badges, a status line and equal-width action buttons.
class ProfileHero extends StatelessWidget {
  const ProfileHero({
    super.key,
    required this.id,
    required this.name,
    this.avatarUrl,
    this.status,
    this.statusColor,
    this.badges = const [],
    this.actions = const [],
    this.online = false,
    this.onAvatarTap,
    this.avatarBadge,
    this.topPadding = 0,
    this.glow = false,
  });
  final int id;
  final bool glow; // Hushavia Plus: glowing gradient ring
  final String name;
  final String? avatarUrl;
  final String? status;
  final Color? statusColor;
  final List<Widget> badges;
  final List<ProfileAction> actions;
  final bool online;
  final VoidCallback? onAvatarTap;
  final Widget? avatarBadge;
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = Theme.of(context).scaffoldBackgroundColor;
    final url = avatarUrl;
    const avatarSize = 108.0;
    final bannerH = topPadding + 150;
    final tones = gradientForId(id);
    // Cover banner: the person's own colours (or their photo, blurred), soft light blobs, rounded base.
    final banner = ClipRRect(
      borderRadius: const BorderRadius.vertical(bottom: Radius.circular(34)),
      child: Stack(fit: StackFit.expand, children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [tones[0], tones[1], Color.lerp(tones[1], const Color(0xFF151A2E), 0.45)!],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
        ),
        if (url != null)
          ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: 18, sigmaY: 18, tileMode: TileMode.decal),
            child: Opacity(
              opacity: 0.85,
              child: Image.network(url, fit: BoxFit.cover, cacheWidth: 48, filterQuality: FilterQuality.low, errorBuilder: (_, __, ___) => const SizedBox()),
            ),
          ),
        // darker base so the white avatar ring and buttons read well
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.black.withValues(alpha: 0.18), Colors.transparent, Colors.black.withValues(alpha: dark ? 0.35 : 0.18)],
            ),
          ),
        ),
      ]),
    );
    return Column(children: [
      SizedBox(
        height: bannerH + avatarSize / 2,
        child: Stack(clipBehavior: Clip.none, children: [
          Positioned(left: 0, right: 0, top: 0, height: bannerH, child: RepaintBoundary(child: banner)),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Center(
              child: GestureDetector(
                onTap: onAvatarTap ?? (url == null ? null : () => showPhotoViewer(context, url, tag: 'avatar-$id')),
                child: Stack(clipBehavior: Clip.none, children: [
                  Container(
                    padding: EdgeInsets.all(glow ? 3.5 : 4),
                    decoration: BoxDecoration(
                      color: glow ? null : bg,
                      gradient: glow ? const SweepGradient(colors: [Color(0xFFFFC94D), Color(0xFF8F72FF), Color(0xFF8E54E9), Color(0xFF3CC8FF), Color(0xFFFFC94D)]) : null,
                      borderRadius: BorderRadius.circular((avatarSize + 8) * (HushLook.of(context).roundAvatars ? 0.5 : 0.34)),
                      boxShadow: [
                        BoxShadow(color: Colors.black.withValues(alpha: dark ? 0.35 : 0.10), blurRadius: 18, offset: const Offset(0, 6)),
                        if (glow) BoxShadow(color: const Color(0xFF8F72FF).withValues(alpha: 0.55), blurRadius: 26, spreadRadius: 1),
                      ],
                    ),
                    child: Hero(tag: 'avatar-$id', child: Avatar(id: id, name: name, url: url, size: avatarSize)),
                  ),
                  if (online)
                    Positioned(
                      right: 2,
                      bottom: 2,
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(color: Brand.accent, shape: BoxShape.circle, border: Border.all(color: bg, width: 4)),
                      ),
                    ),
                  if (avatarBadge != null) Positioned(right: -4, bottom: -4, child: avatarBadge!),
                ]),
              ),
            ),
          ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        child: Column(children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Flexible(
              child: Text(name,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.6, height: 1.15)),
            ),
            ...badges.map((b) => Padding(padding: const EdgeInsets.only(left: 6), child: b)),
          ]),
          if (status != null) ...[
            const SizedBox(height: 7),
            online
                ? Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                    decoration: BoxDecoration(color: Brand.accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(width: 7, height: 7, decoration: const BoxDecoration(color: Brand.accent, shape: BoxShape.circle)),
                      const SizedBox(width: 6),
                      Text(status!, style: const TextStyle(color: Brand.accent, fontWeight: FontWeight.w700, fontSize: 13)),
                    ]),
                  )
                : Text(status!,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: statusColor ?? Theme.of(context).colorScheme.onSurfaceVariant, fontWeight: FontWeight.w600, fontSize: 13.5)),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 18),
            LayoutBuilder(builder: (context, box) {
              final columns = math.min(actions.length, math.max(1, (box.maxWidth / 78).floor()));
              final width = (box.maxWidth - (columns - 1) * 8) / columns;
              return Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
                for (final action in actions) SizedBox(width: width, child: action),
              ]);
            }),
          ],
        ]),
      ),
    ]);
  }
}

/// One of the round-cornered action buttons under a profile header.
class ProfileAction extends StatelessWidget {
  const ProfileAction({super.key, required this.icon, required this.label, required this.onTap, this.highlight = false});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Ink(
          height: 72,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            gradient: highlight ? Brand.aurora : null,
            color: highlight ? null : (dark ? Colors.white.withValues(alpha: 0.07) : Colors.white.withValues(alpha: 0.85)),
            border: highlight ? null : Border.all(color: dark ? Colors.white.withValues(alpha: 0.06) : Colors.white),
            boxShadow: [
              BoxShadow(
                color: highlight ? Brand.primary.withValues(alpha: 0.3) : Brand.ink.withValues(alpha: dark ? 0 : 0.06),
                blurRadius: 14,
                offset: const Offset(0, 5),
              ),
            ],
          ),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: highlight ? Colors.white.withValues(alpha: 0.2) : Brand.primary.withValues(alpha: dark ? 0.16 : 0.1),
              ),
              child: Icon(icon, color: highlight ? Colors.white : Brand.primary, size: 19),
            ),
            const SizedBox(height: 5),
            // five buttons in a row on a small phone: the label shrinks a little instead of being cut ("Messa…")
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label,
                    maxLines: 1,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: highlight ? Colors.white : Theme.of(context).colorScheme.onSurface)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Full-screen photo (pinch to zoom, tap or swipe down to close).
Future<void> showPhotoViewer(BuildContext context, String url, {String? tag}) {
  return Navigator.of(context).push(PageRouteBuilder<void>(
    opaque: false,
    barrierColor: Colors.black,
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (ctx, _, __) => Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(backgroundColor: Colors.transparent, foregroundColor: Colors.white),
      extendBodyBehindAppBar: true,
      body: GestureDetector(
        onTap: () => Navigator.pop(ctx),
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0).abs() > 300) Navigator.pop(ctx);
        },
        child: Center(
          child: InteractiveViewer(
            maxScale: 5,
            child: tag == null ? Image.network(url) : Hero(tag: tag, child: Image.network(url)),
          ),
        ),
      ),
    ),
    transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
  ));
}


/// Square shortcut tile (Settings → My Notes, QR code, Theme, Devices).
class QuickTile extends StatelessWidget {
  const QuickTile({super.key, required this.icon, required this.label, required this.color, required this.onTap});
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Ink(
          height: 78,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: dark ? Border.all(color: Colors.white.withValues(alpha: 0.05)) : null,
            boxShadow: dark ? null : [BoxShadow(color: Brand.ink.withValues(alpha: 0.05), blurRadius: 14, offset: const Offset(0, 4))],
          ),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(11),
                gradient: LinearGradient(colors: [Color.lerp(color, Colors.white, 0.2)!, color], begin: Alignment.topLeft, end: Alignment.bottomRight),
              ),
              child: Icon(icon, color: Colors.white, size: 19),
            ),
            const SizedBox(height: 6),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
          ]),
        ),
      ),
    );
  }
}

/// Round gradient icon used as the leading of list rows (New group, New channel…).
class GradientIcon extends StatelessWidget {
  const GradientIcon(this.icon, {super.key, this.color = Brand.primary, this.size = 44});
  final IconData icon;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(size * (HushLook.of(context).roundAvatars ? 0.5 : 0.34)),
          gradient: LinearGradient(colors: [Color.lerp(color, Colors.white, 0.2)!, color], begin: Alignment.topLeft, end: Alignment.bottomRight),
        ),
        child: Icon(icon, color: Colors.white, size: size * 0.48),
      );
}

/// Pulsing red dot while a voice message is recorded.
class RecordingDot extends StatefulWidget {
  const RecordingDot({super.key});

  @override
  State<RecordingDot> createState() => _RecordingDotState();
}

class _RecordingDotState extends State<RecordingDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: Tween(begin: 0.35, end: 1.0).animate(_c),
        child: Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            color: const Color(0xFFE5484D),
            shape: BoxShape.circle,
            boxShadow: [BoxShadow(color: const Color(0xFFE5484D).withValues(alpha: 0.5), blurRadius: 8)],
          ),
        ),
      );
}

/// Live-looking sound bars while recording.
class RecordingWave extends StatefulWidget {
  const RecordingWave({super.key, this.color = Brand.primary});
  final Color color;

  @override
  State<RecordingWave> createState() => _RecordingWaveState();
}

class _RecordingWaveState extends State<RecordingWave> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (_, box) {
      final n = (box.maxWidth / 6).floor().clamp(0, 40);
      return AnimatedBuilder(
        animation: _c,
        builder: (_, __) => Row(
          mainAxisAlignment: MainAxisAlignment.start,
          children: [
            for (var i = 0; i < n; i++)
              Container(
                width: 3,
                height: 6 + 16 * (0.5 + 0.5 * math.sin(_c.value * math.pi * 2 + i * 0.7)) * (0.55 + 0.45 * math.sin(i * 1.7).abs()),
                margin: const EdgeInsets.only(right: 3),
                decoration: BoxDecoration(color: widget.color.withValues(alpha: 0.75), borderRadius: BorderRadius.circular(2)),
              ),
          ],
        ),
      );
    });
  }
}

/// Three dots bouncing one after another ("typing…").
class TypingDots extends StatefulWidget {
  const TypingDots({super.key, this.color = Brand.primary, this.size = 4.5});
  final Color color;
  final double size;

  @override
  State<TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<TypingDots> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) => Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < 3; i++)
          Padding(
            padding: EdgeInsets.only(right: i < 2 ? widget.size * 0.6 : 0),
            child: Transform.translate(
              offset: Offset(0, -widget.size * 0.7 * _bounce((_c.value - i * 0.18) % 1)),
              child: Container(
                width: widget.size,
                height: widget.size,
                decoration: BoxDecoration(color: widget.color.withValues(alpha: 0.5 + 0.5 * _bounce((_c.value - i * 0.18) % 1)), shape: BoxShape.circle),
              ),
            ),
          ),
      ]),
    );
  }

  static double _bounce(double t) => t < 0.4 ? math.sin(math.pi * t / 0.4) : 0;
}


/// Bars of the voice being recorded right now (newest on the right).
class LiveWave extends StatelessWidget {
  const LiveWave({super.key, required this.levels, this.color = Brand.primary});
  final List<double> levels;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 28,
        child: CustomPaint(painter: _LiveWavePainter(List.of(levels), color), size: Size.infinite),
      );
}

class _LiveWavePainter extends CustomPainter {
  _LiveWavePainter(this.levels, this.color);
  final List<double> levels;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const w = 3.0;
    const gap = 2.5;
    final n = (size.width / (w + gap)).floor();
    final p = Paint()..color = color;
    final faint = Paint()..color = color.withValues(alpha: 0.25);
    for (var i = 0; i < n; i++) {
      final idx = levels.length - n + i;
      final v = idx >= 0 ? levels[idx] : 0.0;
      final h = math.max(3.0, size.height * (0.1 + 0.9 * v));
      final x = i * (w + gap);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, (size.height - h) / 2, w, h), const Radius.circular(1.5)),
        idx >= 0 ? p : faint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _LiveWavePainter old) => old.levels.length != levels.length || old.color != color;
}

/// Hushavia "glass": a frosted, slightly tinted panel with a faint aurora hairline around it.
/// Used for the floating chat header, the message bar and the pinned card.
class GlassPanel extends StatelessWidget {
  const GlassPanel({super.key, required this.child, this.radius = 24, this.padding = EdgeInsets.zero, this.ring = true, this.opacity});
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final bool ring;
  final double? opacity; // 0..1 tint strength

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    // No live blur here: blurring what scrolls behind the bar on every frame made chats slow on many phones.
    // A nearly solid tint looks the same and costs nothing.
    final tint = (opacity == null ? (dark ? 0.95 : 0.96) : (opacity! + 0.18)).clamp(0.0, 1.0);
    final inner = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: (dark ? const Color(0xFF151A2E) : Colors.white).withValues(alpha: tint),
        borderRadius: BorderRadius.circular(radius - (ring ? 1 : 0)),
      ),
      child: child,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: dark ? 0.35 : 0.08), blurRadius: 18, offset: const Offset(0, 6))],
      ),
      child: ring
          ? Container(
              padding: const EdgeInsets.all(1),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                gradient: LinearGradient(
                  colors: dark
                      ? [Colors.white.withValues(alpha: 0.16), const Color(0xFF8B5CF6).withValues(alpha: 0.22), Colors.white.withValues(alpha: 0.06)]
                      : [Colors.white, const Color(0xFF6D4AFF).withValues(alpha: 0.18), Colors.white.withValues(alpha: 0.7)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
              child: inner,
            )
          : inner,
    );
  }
}

/// Reports its child's height whenever it changes (for overlays that content scrolls under).
class MeasureHeight extends SingleChildRenderObjectWidget {
  const MeasureHeight({super.key, required this.onHeight, required super.child});
  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMeasure(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasure renderObject) => renderObject.onHeight = onHeight;
}

class _RenderMeasure extends RenderProxyBox {
  _RenderMeasure(this.onHeight);
  ValueChanged<double> onHeight;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (h != _last) {
      _last = h;
      WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(h));
    }
  }
}

/// Hushavia's signature card — the "ID card": deep ink, a fine violet-to-mint line along the top,
/// and a quiet glow in one corner. Used at the top of Profile, Settings and Edit profile.
/// Cheap to draw (gradients only, no blur).
class BrandHeaderCard extends StatelessWidget {
  const BrandHeaderCard({super.key, required this.child, this.padding = const EdgeInsets.all(18), this.plus = false, this.footer});
  final Widget child;
  final EdgeInsets padding;
  final bool plus; // Hushavia Plus: the line and glow turn gold
  final Widget? footer; // a strip along the bottom, under a hairline

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark ? const [Color(0xFF12152A), Color(0xFF1A1E3C), Color(0xFF29235F)] : const [Color(0xFF7A5CFF), Color(0xFF5E3FE6), Color(0xFF4A2FD0)],
          stops: [0, 0.55, 1],
        ),
        border: dark ? Border.all(color: Colors.white.withValues(alpha: 0.08)) : null,
        boxShadow: dark ? null : [BoxShadow(color: const Color(0xFF151A2E).withValues(alpha: 0.14), blurRadius: 18, offset: const Offset(0, 6))],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(children: [
        // the glow: violet (gold for Plus) in the top right corner
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(1.05, -1.15),
                radius: 1.05,
                colors: plus ? const [Color(0x66C9A45C), Color(0x00C9A45C)] : const [Color(0x807C5CFF), Color(0x007C5CFF)],
              ),
            ),
          ),
        ),
        const Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(gradient: RadialGradient(center: Alignment(-1.2, 1.3), radius: 0.8, colors: [Color(0x3312B89C), Color(0x0012B89C)])),
          ),
        ),
        // the signature line along the top edge
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: 3,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: plus ? const [Color(0xFFE6C987), Color(0xFFC9A45C), Color(0xFF7C5CFF)] : const [Color(0xFF7C5CFF), Color(0xFF6D4AFF), Color(0xFF12B89C)]),
            ),
          ),
        ),
        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(padding: padding, child: child),
          if (footer != null) ...[
            Container(height: 1, color: Colors.white.withValues(alpha: 0.09)),
            footer!,
          ],
        ]),
      ]),
    );
  }
}

/// A translucent white pill button for use on [BrandHeaderCard].
class HeaderChip extends StatelessWidget {
  const HeaderChip({super.key, required this.icon, required this.label, required this.onTap, this.solid = false});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool solid;

  @override
  Widget build(BuildContext context) {
    final fg = solid ? const Color(0xFF151A2E) : Colors.white;
    return Material(
      color: solid ? Colors.white : Colors.white.withValues(alpha: 0.10),
      shape: StadiumBorder(side: BorderSide(color: Colors.white.withValues(alpha: solid ? 0 : 0.18))),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, size: 17, color: fg),
            const SizedBox(width: 7),
            Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 13.5, fontWeight: FontWeight.w700))),
          ]),
        ),
      ),
    );
  }
}

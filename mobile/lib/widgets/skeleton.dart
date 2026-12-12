import 'package:flutter/material.dart';

/// Grey shapes in the layout of what is loading (a chat list, messages, a profile) instead of a
/// spinner. One gentle pulse drives the whole block, so it costs one animation, not one per shape.
class _Pulse extends StatefulWidget {
  const _Pulse({required this.child});
  final Widget child;

  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // with animations turned off on the phone the shapes stay still
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.stop();
      return Opacity(opacity: 0.7, child: widget.child);
    }
    if (!_c.isAnimating) _c.repeat(reverse: true);
    return FadeTransition(opacity: Tween(begin: 0.45, end: 1.0).animate(_c), child: widget.child);
  }
}

Color _shade(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? Colors.white.withValues(alpha: 0.08) : const Color(0xFF1E1A33).withValues(alpha: 0.07);

Widget _bar(BuildContext context, double w, double h, {double r = 6}) =>
    Container(width: w, height: h, decoration: BoxDecoration(color: _shade(context), borderRadius: BorderRadius.circular(r)));

/// Rows like the chat list: avatar, name, last message, time.
class ChatListSkeleton extends StatelessWidget {
  const ChatListSkeleton({super.key, this.rows = 9});
  final int rows;

  @override
  Widget build(BuildContext context) {
    const names = [120.0, 90.0, 150.0, 110.0, 80.0, 135.0, 100.0, 125.0, 95.0];
    const lines = [200.0, 160.0, 220.0, 140.0, 190.0, 170.0, 210.0, 150.0, 180.0];
    return _Pulse(
      child: ListView.builder(
        physics: const NeverScrollableScrollPhysics(),
        itemCount: rows,
        itemBuilder: (context, i) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(children: [
            _bar(context, 52, 52, r: 18),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [_bar(context, names[i % names.length], 13), const Spacer(), _bar(context, 34, 10)]),
                const SizedBox(height: 9),
                _bar(context, lines[i % lines.length], 11),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Bubbles like a conversation: some on the left, some on the right, different widths.
class MessagesSkeleton extends StatelessWidget {
  const MessagesSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    const shapes = [(false, 180.0, 38.0), (false, 240.0, 56.0), (true, 150.0, 38.0), (false, 210.0, 38.0), (true, 230.0, 56.0), (true, 120.0, 38.0), (false, 170.0, 38.0)];
    return _Pulse(
      child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
        for (final (mine, w, h) in shapes)
          Align(
            alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: w,
              height: h,
              margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(color: _shade(context), borderRadius: BorderRadius.circular(18)),
            ),
          ),
      ]),
    );
  }
}

/// A profile page: big avatar, name, a line, then a few rows.
class ProfileSkeleton extends StatelessWidget {
  const ProfileSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return _Pulse(
      child: ListView(physics: const NeverScrollableScrollPhysics(), padding: const EdgeInsets.all(16), children: [
        const SizedBox(height: 24),
        Center(child: _bar(context, 96, 96, r: 34)),
        const SizedBox(height: 16),
        Center(child: _bar(context, 160, 18)),
        const SizedBox(height: 10),
        Center(child: _bar(context, 110, 12)),
        const SizedBox(height: 28),
        for (var i = 0; i < 4; i++) ...[
          Row(children: [_bar(context, 36, 36, r: 12), const SizedBox(width: 12), Expanded(child: _bar(context, double.infinity, 14))]),
          const SizedBox(height: 18),
        ],
      ]),
    );
  }
}

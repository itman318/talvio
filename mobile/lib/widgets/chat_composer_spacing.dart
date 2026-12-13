import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The first sliver of the reversed chat. A growing composer can move the
/// newest messages out of its way, but it must not pull history out from
/// underneath someone who has scrolled away from the bottom.
class ChatComposerSpacing extends SliverToBoxAdapter {
  const ChatComposerSpacing({super.key, super.child});

  @override
  RenderSliverToBoxAdapter createRenderObject(BuildContext context) =>
      _RenderChatComposerSpacing();
}

class _RenderChatComposerSpacing extends RenderSliverToBoxAdapter {
  double? _previousExtent;

  @override
  void performLayout() {
    super.performLayout();
    final extent = geometry!.scrollExtent;
    final previous = _previousExtent;
    _previousExtent = extent;

    // The first sliver receives the full scroll offset. Keep the newest
    // messages attached to the composer near the bottom.
    if (previous == null || constraints.scrollOffset <= 24) return;
    final correction = math.max(extent - previous, -constraints.scrollOffset);
    if (correction.abs() > 0.5) {
      geometry = SliverGeometry(scrollOffsetCorrection: correction);
    }
  }
}

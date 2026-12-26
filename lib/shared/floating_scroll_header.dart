import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../core/theme.dart';

/// A floating, hide-on-scroll header in the same vertical scroll as the
/// content below it (the Pack Gear toolbar, the Den top bar).
///
/// Scrolling down slides it up out of view so the content takes the space;
/// any scroll up slides it back in with the finger, wherever the list is,
/// and at the very top it is always fully shown. When a scroll gesture ends
/// with it part-way, it settles in the direction of the last deliberate
/// movement (a twitch as the finger lifts doesn't count). It is sized to its
/// child (large text never clips it), overlays the content while revealed
/// mid-list (so nothing jumps), and stays fully shown while [keepVisible] is
/// set, e.g. while a search field has focus or a screen reader is on.
/// Horizontal scrolling inside it doesn't move it. Each notification from
/// [revealRequests] shows it again, e.g. when the user changes tab.
class FloatingScrollHeader extends StatefulWidget {
  const FloatingScrollHeader({
    super.key,
    required this.keepVisible,
    required this.child,
    this.revealRequests,
  });
  final bool keepVisible;
  final Widget child;
  final Listenable? revealRequests;

  @override
  State<FloatingScrollHeader> createState() => _FloatingScrollHeaderState();
}

class _FloatingScrollHeaderState extends State<FloatingScrollHeader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _settle = AnimationController(vsync: this);
  ScrollPosition? _position;

  @override
  void initState() {
    super.initState();
    widget.revealRequests?.addListener(_reveal);
  }

  @override
  void didUpdateWidget(FloatingScrollHeader old) {
    super.didUpdateWidget(old);
    if (old.revealRequests != widget.revealRequests) {
      old.revealRequests?.removeListener(_reveal);
      widget.revealRequests?.addListener(_reveal);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (position != _position) {
      _position?.isScrollingNotifier.removeListener(_scrollingChanged);
      _position = position?..isScrollingNotifier.addListener(_scrollingChanged);
    }
  }

  @override
  void dispose() {
    widget.revealRequests?.removeListener(_reveal);
    _position?.isScrollingNotifier.removeListener(_scrollingChanged);
    _settle.dispose();
    super.dispose();
  }

  void _scrollingChanged() {
    final render = context.findRenderObject();
    if (render is _RenderFloatingScrollHeader && _position != null) {
      render.scrollingChanged(_position!.isScrollingNotifier.value);
    }
  }

  void _reveal() {
    final render = context.findRenderObject();
    if (render is _RenderFloatingScrollHeader) render.reveal();
  }

  @override
  Widget build(BuildContext c) => _FloatingScrollHeaderSliver(
    settle: _settle,
    keepVisible: widget.keepVisible,
    // Coming back is a touch slower than leaving.
    revealDuration: TwonMotion.of(c, TwonMotion.base),
    hideDuration: TwonMotion.of(c, TwonMotion.fast),
    child: widget.child,
  );
}

class _FloatingScrollHeaderSliver extends SingleChildRenderObjectWidget {
  const _FloatingScrollHeaderSliver({
    required this.settle,
    required this.keepVisible,
    required this.revealDuration,
    required this.hideDuration,
    super.child,
  });
  final AnimationController settle;
  final bool keepVisible;
  final Duration revealDuration;
  final Duration hideDuration;

  @override
  _RenderFloatingScrollHeader createRenderObject(BuildContext c) =>
      _RenderFloatingScrollHeader(settle)
        ..keepVisible = keepVisible
        ..revealDuration = revealDuration
        ..hideDuration = hideDuration;

  @override
  void updateRenderObject(BuildContext c, _RenderFloatingScrollHeader r) => r
    ..keepVisible = keepVisible
    ..revealDuration = revealDuration
    ..hideDuration = hideDuration;
}

class _RenderFloatingScrollHeader extends RenderSliverSingleBoxAdapter {
  _RenderFloatingScrollHeader(this._settle);
  final AnimationController _settle;
  Duration revealDuration = TwonMotion.base;
  Duration hideDuration = TwonMotion.fast;
  Animation<double>? _settling;

  /// How much of the header is slid up out of view: 0 = fully shown,
  /// [_extent] = hidden just above the top edge.
  double _hidden = 0;
  double? _lastScrollOffset;
  bool _lastMovedDown = false;
  double _against = 0;

  /// Movement against the current direction must add up to this much before
  /// it counts, so a twitch as the finger lifts doesn't flip the settle.
  static const _turnSlop = 12.0;

  void _trackDirection(double delta) {
    if (delta == 0) return;
    if ((delta > 0) == _lastMovedDown) {
      _against = 0;
    } else if ((_against += delta.abs()) >= _turnSlop) {
      _lastMovedDown = delta > 0;
      _against = 0;
    }
  }

  bool get keepVisible => _keepVisible;
  bool _keepVisible = false;
  set keepVisible(bool value) {
    if (value == _keepVisible) return;
    _keepVisible = value;
    if (value) _show();
  }

  double get _extent => child?.size.height ?? 0;

  void _show() {
    _settle.stop();
    if (_hidden != 0) {
      _hidden = 0;
      markNeedsLayout();
    }
  }

  /// Shows a hidden or part-way header at once. Asked for on a change of
  /// tab, while this page is off screen (its tickers are muted then).
  void reveal() {
    _lastMovedDown = false;
    _against = 0;
    _show();
  }

  void _onSettle() {
    final value = _settling?.value;
    if (value != null && value != _hidden) {
      _hidden = value;
      markNeedsLayout();
    }
  }

  /// Called when a scroll starts (stop settling) or ends: then a part-way
  /// header settles fully in or out, in the direction of the last deliberate
  /// movement, once the final scroll position has been laid out.
  void scrollingChanged(bool scrolling) {
    _settle.stop();
    _settlePending = !scrolling;
    if (_settlePending) markNeedsLayout();
  }

  bool _settlePending = false;

  void _maybeSettle() {
    _settlePending = false;
    if (_keepVisible) return;
    final hide = _lastMovedDown;
    // Hiding never goes past where it would sit if it simply scrolled with
    // the list (near the top); revealing always brings it fully in.
    final target = hide ? math.min(_extent, _lastScrollOffset ?? 0) : 0.0;
    if (_hidden <= 0 || _hidden == target) return; // already settled
    final duration = hide ? hideDuration : revealDuration;
    if (duration == Duration.zero) {
      _hidden = target; // reduced motion: settle at once
      return;
    }
    _settle.duration = duration;
    _settling = _settle.drive(
      Tween<double>(
        begin: _hidden,
        end: target,
      ).chain(CurveTween(curve: TwonMotion.curve)),
    );
    _settle.forward(from: 0);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _settle.addListener(_onSettle);
  }

  @override
  void detach() {
    _settle
      ..stop()
      ..removeListener(_onSettle);
    super.detach();
  }

  @override
  void performLayout() {
    final offset = constraints.scrollOffset;
    child!.layout(constraints.asBoxConstraints(), parentUsesSize: true);
    final extent = _extent;
    final last = _lastScrollOffset;
    if (_keepVisible) {
      _hidden = 0;
    } else if (last == null) {
      _hidden = math.min(offset, extent);
    } else {
      final delta = offset - last; // > 0 while scrolling down
      _trackDirection(delta);
      _hidden = (_hidden + delta).clamp(0.0, math.min(offset, extent));
    }
    _lastScrollOffset = offset;
    if (_settlePending) _maybeSettle();

    final paintExtent = extent - _hidden;
    // Overlays the content while revealed mid-list, so it never jumps.
    final layoutExtent = math.max(0.0, extent - offset);
    final room = constraints.remainingPaintExtent;
    geometry = SliverGeometry(
      paintOrigin: math.min(constraints.overlap, 0.0),
      scrollExtent: extent,
      paintExtent: paintExtent.clamp(0.0, room),
      layoutExtent: layoutExtent.clamp(0.0, math.min(paintExtent, room)),
      maxPaintExtent: extent,
      hasVisualOverflow: true,
    );
  }

  @override
  double childMainAxisPosition(covariant RenderObject child) =>
      geometry == null ? 0 : math.min(0.0, geometry!.paintExtent - _extent);

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) =>
      applyPaintTransformForBoxChild(child as RenderBox, transform);

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child != null && geometry!.visible) {
      context.paintChild(
        child!,
        offset + Offset(0, childMainAxisPosition(child!)),
      );
    }
  }

  /// Focus or screen-reader navigation into the header slides it back in,
  /// rather than scrolling the content back to the top.
  @override
  void showOnScreen({
    RenderObject? descendant,
    Rect? rect,
    Duration duration = Duration.zero,
    Curve curve = Curves.ease,
  }) => _show();
}

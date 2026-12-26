import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// The shell's shared hide/reveal signal for its floating chrome (the Den top
/// bar and the bottom dock), fed by the Den feed's scroll notifications.
///
/// Reading forward (swiping up) past a small threshold hides; any deliberate
/// move back toward the start reveals, wherever the list is, and near the top
/// everything is always shown. Movements smaller than [turnSlop], overscroll
/// (iOS bounce) and programmatic scrolls are ignored. While [pinned] (a
/// screen reader is on, or a text field has focus) nothing hides.
class ImmersiveNavController extends ChangeNotifier {
  ImmersiveNavController() {
    FocusManager.instance.addListener(_focusChanged);
  }

  /// Movement in one direction must add up to this much before it counts.
  static const double turnSlop = 12;

  /// Within this distance of the start, everything stays shown.
  static const double topZone = 56;

  bool _shown = true;
  bool _screenReader = false;
  bool _typing = false;
  bool _gesture = false;
  double _run = 0;

  /// Bumped by [reveal]; the Den top bar slides back in on each bump.
  final ValueNotifier<int> revealRequests = ValueNotifier(0);

  bool get pinned => _screenReader || _typing;
  bool get visible => _shown || pinned;

  set screenReader(bool value) {
    if (value == _screenReader) return;
    _screenReader = value;
    notifyListeners();
  }

  void _focusChanged() {
    final focus = FocusManager.instance.primaryFocus?.context;
    final typing =
        focus != null &&
        focus.mounted &&
        (focus.widget is EditableText ||
            focus.findAncestorWidgetOfExactType<EditableText>() != null);
    if (typing == _typing) return;
    _typing = typing;
    notifyListeners();
  }

  void _set(bool shown) {
    _run = 0;
    if (shown == _shown) return;
    _shown = shown;
    notifyListeners();
  }

  /// Shows everything again, e.g. after a tab change.
  void reveal() {
    _set(true);
    revealRequests.value++;
  }

  /// Feed with the Den feed's scroll notifications. Never claims them.
  bool onScroll(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return false;
    if (n is ScrollStartNotification) {
      _gesture = n.dragDetails != null;
      _run = 0;
    } else if (n is ScrollEndNotification) {
      _gesture = false;
      _run = 0;
    } else if (n is ScrollUpdateNotification) {
      final m = n.metrics;
      if (m.pixels <= m.minScrollExtent + topZone) {
        _set(true);
        return false;
      }
      // A drag and the fling it leaves count; restored or programmatic
      // positions, and the bounce past either end, don't.
      if (!(_gesture || n.dragDetails != null) || m.outOfRange) return false;
      final delta = n.scrollDelta ?? 0;
      if (delta == 0) return false;
      final forward = delta > 0;
      // Only movement that would change the state builds up.
      if (forward != _shown) {
        _run = 0;
        return false;
      }
      _run += delta.abs();
      if (_run >= turnSlop) _set(!forward);
    } else if (n is UserScrollNotification &&
        n.direction == ScrollDirection.idle) {
      _run = 0;
    }
    return false;
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_focusChanged);
    revealRequests.dispose();
    super.dispose();
  }
}

/// Gives the shell's [ImmersiveNavController] and Den top bar to the pages
/// inside it.
class ImmersiveNav extends InheritedWidget {
  const ImmersiveNav({
    super.key,
    required this.controller,
    required this.topBar,
    required super.child,
  });
  final ImmersiveNavController controller;

  /// Builds the Den top bar (the shell's app bar, without the status bar).
  final WidgetBuilder topBar;

  static ImmersiveNav? maybeOf(BuildContext c) =>
      c.dependOnInheritedWidgetOfExactType<ImmersiveNav>();

  @override
  bool updateShouldNotify(ImmersiveNav old) =>
      controller != old.controller || topBar != old.topBar;
}

/// The bottom dock wrapper: slides down with a restrained fade to hide, back
/// up to show. Its own size never changes, so nothing behind it moves. The
/// pill animation inside is untouched.
class FloatingDock extends StatelessWidget {
  const FloatingDock({
    super.key,
    required this.controller,
    required this.child,
  });
  final ImmersiveNavController controller;
  final Widget child;

  static const Duration duration = Duration(milliseconds: 220);

  @override
  Widget build(BuildContext c) {
    final animate = !(MediaQuery.maybeDisableAnimationsOf(c) ?? false);
    final d = animate ? duration : Duration.zero;
    return ListenableBuilder(
      listenable: controller,
      builder: (c, child) {
        final shown = controller.visible;
        return IgnorePointer(
          ignoring: !shown,
          child: ExcludeFocus(
            excluding: !shown,
            child: ExcludeSemantics(
              excluding: !shown,
              child: AnimatedSlide(
                offset: shown ? Offset.zero : const Offset(0, 1),
                duration: d,
                curve: shown ? Curves.easeOutCubic : Curves.easeInCubic,
                child: AnimatedOpacity(
                  opacity: shown ? 1 : 0,
                  duration: d,
                  curve: shown ? Curves.easeOut : const Interval(.4, 1),
                  child: child,
                ),
              ),
            ),
          ),
        );
      },
      child: KeyedSubtree(key: const ValueKey('floating-dock'), child: child),
    );
  }
}

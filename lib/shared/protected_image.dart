import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../core/api.dart';
import '../core/protected_media.dart';

/// POST-4B: tells private images below it which post (or comments) to read
/// again when their link has expired.
class ProtectedMediaScope extends InheritedWidget {
  const ProtectedMediaScope({
    super.key,
    required this.source,
    required super.child,
  });
  final ProtectedMediaSource source;

  static ProtectedMediaSource? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ProtectedMediaScope>()?.source;

  @override
  bool updateShouldNotify(ProtectedMediaScope old) =>
      old.source.path != source.path;
}

enum _Phase { showing, renewing, unavailable, offline }

/// A private post image (POST-4B): memory only, for the signed-in account.
///
/// When the server refuses the link (expired, or access ended), the post is
/// read again once through the authenticated route; the new link is used only
/// if the server still gives one. Otherwise, or if the new link fails too, the
/// image is shown as unavailable: no loop, no further requests. When the file
/// cannot be reached (offline), a tap retries.
class ProtectedPostImage extends StatefulWidget {
  const ProtectedPostImage(
    this.url, {
    super.key,
    required this.height,
    this.width,
    this.fit = BoxFit.cover,
    this.cacheWidth,
    this.store,
    this.refresher,
    this.clock,
  });
  final String url;
  final double height;
  final double? width;
  final BoxFit fit;
  final int? cacheWidth;

  /// Tests only: defaults to the app-wide store and the repository's refresher.
  final ProtectedMediaStore? store;
  final ProtectedLinkRefresher? refresher;
  final DateTime Function()? clock;

  /// Renewals allowed per image (and per new link the screen supplies).
  static const maxRenewals = 1;

  @override
  State<ProtectedPostImage> createState() => _ProtectedPostImageState();
}

class _ProtectedPostImageState extends State<ProtectedPostImage> {
  late String url = widget.url;
  late PrivateLink? link = readPrivateLink(url);
  int renewals = 0;
  bool renewing = false;
  _Phase phase = _Phase.showing;

  ProtectedMediaStore get store => widget.store ?? protectedMedia;
  DateTime now() => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    store.addListener(_cleared);
    // A link already past its expiry (and not held) is renewed before any request.
    final l = link;
    if (l != null && l.expiredAt(now()) && !store.holds(l.identity)) {
      phase = _Phase.renewing;
      WidgetsBinding.instance.addPostFrameCallback((_) => _renew());
    }
  }

  @override
  void didUpdateWidget(ProtectedPostImage old) {
    super.didUpdateWidget(old);
    if (old.store != widget.store) {
      (old.store ?? protectedMedia).removeListener(_cleared);
      store.addListener(_cleared);
    }
    if (old.url == widget.url) return;
    // The screen read the post again: start over with its link.
    url = widget.url;
    link = readPrivateLink(url);
    renewals = 0;
    phase = _Phase.showing;
  }

  @override
  void dispose() {
    store.removeListener(_cleared);
    super.dispose();
  }

  /// Signed out, another account, or access may have ended: load again (the
  /// server re-checks), or drop the image if this account's link is not valid.
  void _cleared() {
    if (!mounted) return;
    setState(() {
      final l = link;
      if (l != null && l.viewer != store.account) phase = _Phase.unavailable;
    });
  }

  ProtectedMediaSource? _source() =>
      mounted ? ProtectedMediaScope.maybeOf(context) : null;

  ProtectedLinkRefresher _refresher() =>
      widget.refresher ??
      ProtectedLinkRefresher.of(context.read<AppRepository>());

  Future<void> _renew() async {
    final l = link;
    final source = _source();
    if (!mounted || renewing) return;
    if (l == null ||
        source == null ||
        renewals >= ProtectedPostImage.maxRenewals) {
      setState(() => phase = _Phase.unavailable);
      return;
    }
    renewing = true;
    renewals++;
    final asked = url;
    String? next;
    var unreachable = false;
    try {
      next = await _refresher().renew(source, l);
    } on ProtectedMediaUnreachable {
      unreachable = true;
      renewals--; // nothing was checked: a later retry may renew
    } catch (_) {
      next = null;
    }
    renewing = false;
    if (!mounted || asked != url) return;
    setState(() {
      if (unreachable) {
        phase = _Phase.offline;
      } else if (next == null) {
        phase = _Phase.unavailable;
      } else {
        url = next;
        link = readPrivateLink(next);
        phase = _Phase.showing;
      }
    });
  }

  void _failed(Object error) {
    if (!mounted || renewing) return;
    if (error is ProtectedMediaDiscarded) return; // a rebuild follows
    if (error is ProtectedMediaRefused) {
      _renew();
    } else {
      setState(() => phase = _Phase.offline);
    }
  }

  Widget _box(Widget child) => SizedBox(
    height: widget.height.isFinite ? widget.height : null,
    width: widget.width,
    child: Center(child: child),
  );

  @override
  Widget build(BuildContext context) {
    switch (phase) {
      case _Phase.renewing:
        return _box(const CircularProgressIndicator());
      case _Phase.unavailable:
        return _box(
          const Icon(
            Icons.hide_image_outlined,
            semanticLabel: 'Image unavailable',
          ),
        );
      case _Phase.offline:
        return Semantics(
          button: true,
          label: 'Image could not be loaded. Tap to retry.',
          child: InkWell(
            onTap: () {
              final l = link;
              final expired = l != null && l.expiredAt(now());
              setState(
                () => phase = expired ? _Phase.renewing : _Phase.showing,
              );
              if (expired) _renew();
            },
            child: _box(const ExcludeSemantics(child: Icon(Icons.refresh))),
          ),
        );
      case _Phase.showing:
        final l = link;
        return Image(
          // A new link needs a new resolve (the image itself is keyed by file).
          key: ValueKey(url),
          image: ProtectedImage(
            url,
            l?.identity ?? url,
            store.epoch,
            store,
            cacheWidth: widget.cacheWidth,
          ),
          height: widget.height,
          width: widget.width,
          fit: widget.fit,
          gaplessPlayback: true,
          frameBuilder: (_, child, frame, sync) => frame == null && !sync
              ? _box(const CircularProgressIndicator())
              : child,
          errorBuilder: (_, error, _) {
            WidgetsBinding.instance.addPostFrameCallback((_) => _failed(error));
            return _box(const CircularProgressIndicator());
          },
        );
    }
  }
}

/// A private video or file opened outside the app: an expired link is renewed
/// first (through the post), so the browser never receives a dead link.
Future<String?> currentPrivateLink(BuildContext context, String url) async {
  final link = readPrivateLink(url);
  if (link == null || !link.expiredAt(DateTime.now())) return url;
  final source = ProtectedMediaScope.maybeOf(context);
  if (source == null) return null;
  return ProtectedLinkRefresher.of(
    context.read<AppRepository>(),
  ).renew(source, link);
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:video_player/video_player.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../core/api.dart';
import '../core/post_media.dart';
import '../core/post_video.dart';
import '../core/protected_media.dart';
import 'protected_image.dart';

enum _Phase { idle, loading, ready, renewing, error, unavailable }

/// POST-4D: a local video's duration (null when the device cannot read it;
/// the server checks the file again whatever this says).
Future<Duration?> localVideoDuration(String path) async {
  final c = VideoPlayerController.file(File(path));
  try {
    await c.initialize();
    final d = c.value.duration;
    return d > Duration.zero ? d : null;
  } catch (_) {
    return null;
  } finally {
    unawaited(c.dispose());
  }
}

/// POST-4D: a post video played inside the app (no external browser).
///
/// - Nothing is downloaded until the member taps play (no autoplay, no
///   preloading while scrolling); only one video plays at a time.
/// - Play, pause, mute and seek; loading, buffering and error states.
/// - Paused when scrolled out of view or when the app goes to the background.
/// - A private video is streamed by the platform player from its signed link
///   (range requests, `Cache-Control: no-store` on the server). The link is
///   never handed to a browser; the player keeps it in memory only.
/// - Signing out or switching account (the protected-media store is cleared)
///   stops and drops the player at once. A link minted for another account is
///   never requested: the post is read again for the current one first.
/// - An expired or refused private link is renewed once through the post (the
///   server re-checks access: blocking, clan departure, removal); if no new
///   link is given, the video is shown as unavailable. No public fallback.
class PostVideo extends StatefulWidget {
  const PostVideo(
    this.url, {
    super.key,
    this.height = 190,
    this.width,
    this.store,
    this.refresher,
    this.clock,
  }) : file = null,
       onDuration = null;

  /// A local file (the composer's preview before publishing).
  const PostVideo.file(
    String this.file, {
    super.key,
    this.height = 190,
    this.width,
    this.onDuration,
  }) : url = '',
       store = null,
       refresher = null,
       clock = null;

  final String url;
  final String? file;
  final double height;
  final double? width;

  /// The local file's duration once read (composer checks).
  final ValueChanged<Duration>? onDuration;

  /// Tests only: defaults to the app-wide store and the repository's refresher.
  final ProtectedMediaStore? store;
  final ProtectedLinkRefresher? refresher;
  final DateTime Function()? clock;

  /// Automatic renewals per link the screen supplies (a tap may try again).
  static const maxRenewals = 1;

  @override
  State<PostVideo> createState() => _PostVideoState();
}

class _PostVideoState extends State<PostVideo> with WidgetsBindingObserver {
  late String url = widget.url;
  VideoPlayerController? controller;
  _Phase phase = _Phase.idle;
  int renewals = 0;
  int _generation = 0;
  Duration _position = Duration.zero;
  bool _muted = false;
  final _key = UniqueKey();

  ProtectedMediaStore get store => widget.store ?? protectedMedia;
  DateTime now() => (widget.clock ?? DateTime.now)();
  bool get _local => widget.file != null;
  PrivateLink? get _link => _local ? null : readPrivateLink(url);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!_local) store.addListener(_sessionChanged);
  }

  @override
  void didUpdateWidget(PostVideo old) {
    super.didUpdateWidget(old);
    if (!_local && old.store != widget.store) {
      (old.store ?? protectedMedia).removeListener(_sessionChanged);
      store.addListener(_sessionChanged);
    }
    if (old.url != widget.url || old.file != widget.file) {
      // The screen read the post again: start over with its link.
      _drop();
      url = widget.url;
      renewals = 0;
      phase = _Phase.idle;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (!_local) store.removeListener(_sessionChanged);
    _drop();
    super.dispose();
  }

  /// Stops and releases the player (no further requests).
  void _drop() {
    _generation++;
    final c = controller;
    controller = null;
    VideoPlaybackCoordinator.instance.release(this);
    if (c != null) {
      c.removeListener(_changed);
      unawaited(c.dispose());
    }
  }

  /// Signed out, another account, or access may have ended: the player stops
  /// now; playing again asks the server again.
  void _sessionChanged() {
    if (!mounted) return;
    final playing =
        controller != null ||
        phase == _Phase.loading ||
        phase == _Phase.renewing;
    if (!playing && phase != _Phase.ready) return;
    _drop();
    setState(() {
      phase = _Phase.idle;
      _position = Duration.zero;
      renewals = 0;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _pause();
  }

  void _pause() {
    final c = controller;
    if (c != null && c.value.isPlaying) unawaited(c.pause());
    VideoPlaybackCoordinator.instance.release(this);
  }

  void _play() {
    final c = controller;
    if (c == null) return;
    VideoPlaybackCoordinator.instance.claim(this, _pause);
    unawaited(c.play());
  }

  Future<void> _start({bool play = true}) async {
    if (phase == _Phase.loading || phase == _Phase.renewing) return;
    // A link expired, or minted for another sign-in, is never requested: the post is
    // read again for this account (the refresher accepts only a link for this account).
    final l = _link;
    if (l != null && (l.viewer != store.account || l.expiredAt(now()))) {
      await _renew(play: play);
      return;
    }
    _drop();
    final generation = _generation;
    final c = _local
        ? VideoPlayerController.file(File(widget.file!))
        : VideoPlayerController.networkUrl(
            Uri.parse(postMediaUrl(url)),
            videoPlayerOptions: VideoPlayerOptions(),
          );
    setState(() => phase = _Phase.loading);
    try {
      await c.initialize();
      if (!mounted || generation != _generation) {
        unawaited(c.dispose());
        return;
      }
      controller = c;
      c.addListener(_changed);
      await c.setVolume(_muted ? 0 : 1);
      widget.onDuration?.call(c.value.duration);
      if (_position > Duration.zero) await c.seekTo(_position);
      if (!mounted || generation != _generation) return;
      setState(() => phase = _Phase.ready);
      if (play) _play();
    } catch (_) {
      if (identical(controller, c)) controller = null;
      unawaited(c.dispose());
      if (!mounted || generation != _generation) return;
      await _failed(play: play);
    }
  }

  void _changed() {
    final c = controller;
    if (!mounted || c == null) return;
    if (c.value.hasError) {
      _position = c.value.position;
      _drop();
      unawaited(_failed(play: true));
      return;
    }
    _position = c.value.position;
    if (!c.value.isPlaying) VideoPlaybackCoordinator.instance.release(this);
    setState(() {});
  }

  /// The player could not load or continue: a private link is renewed once
  /// (the server decides whether access remains); otherwise the member may retry.
  Future<void> _failed({required bool play}) async {
    if (_link != null && renewals < PostVideo.maxRenewals) {
      await _renew(play: play);
      return;
    }
    if (mounted) {
      setState(() => phase = _link != null ? _Phase.unavailable : _Phase.error);
    }
  }

  Future<void> _renew({required bool play}) async {
    final l = _link;
    final source = mounted ? ProtectedMediaScope.maybeOf(context) : null;
    if (l == null ||
        source == null ||
        l.staffGrant ||
        renewals >= PostVideo.maxRenewals) {
      if (mounted) setState(() => phase = _Phase.unavailable);
      return;
    }
    renewals++;
    final generation = ++_generation;
    setState(() => phase = _Phase.renewing);
    String? next;
    var unreachable = false;
    try {
      next =
          await (widget.refresher ??
                  ProtectedLinkRefresher.of(context.read<AppRepository>()))
              .renew(source, l);
    } on ProtectedMediaUnreachable {
      unreachable = true;
    } catch (_) {
      next = null;
    }
    if (!mounted || generation != _generation) return;
    if (next == null) {
      setState(() => phase = unreachable ? _Phase.error : _Phase.unavailable);
      return;
    }
    url = next;
    phase = _Phase.idle;
    await _start(play: play);
  }

  /// A tap after a failure: start again (one renewal allowed again).
  void _retry() {
    renewals = 0;
    phase = _Phase.idle;
    unawaited(_start());
  }

  void _toggle() {
    final c = controller;
    if (c == null) {
      unawaited(_start());
    } else if (c.value.isPlaying) {
      _pause();
      setState(() {});
    } else {
      // A link that expired while paused is renewed before the next request.
      final l = _link;
      if (l != null && l.expiredAt(now())) {
        _position = c.value.position;
        _drop();
        unawaited(_renew(play: true));
      } else {
        _play();
      }
      setState(() {});
    }
  }

  void _toggleMute() {
    _muted = !_muted;
    unawaited(controller?.setVolume(_muted ? 0 : 1));
    setState(() {});
  }

  void _visibility(VisibilityInfo info) {
    if (info.visibleFraction < 0.25) _pause();
  }

  static String _time(Duration d) {
    final s = d.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = controller;
    final Widget body;
    switch (phase) {
      case _Phase.ready when c != null:
        body = _player(context, c);
      case _Phase.loading || _Phase.renewing:
        body = _box(
          context,
          const CircularProgressIndicator(),
          label: 'Loading video',
        );
      case _Phase.unavailable:
        body = _box(
          context,
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.videocam_off_outlined,
                size: 36,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 6),
              const Text('This video is unavailable.'),
              TextButton(onPressed: _retry, child: const Text('Try again')),
            ],
          ),
        );
      case _Phase.error:
        body = _box(
          context,
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                size: 36,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 6),
              const Text('Could not play this video.'),
              TextButton(onPressed: _retry, child: const Text('Try again')),
            ],
          ),
        );
      default:
        body = Semantics(
          button: true,
          label: 'Play video',
          child: Material(
            color: scheme.surfaceContainer,
            child: InkWell(
              key: const ValueKey('post-video-start'),
              onTap: () => unawaited(_start()),
              child: _sized(
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.play_circle_outline, size: 40),
                      const SizedBox(height: 4),
                      ExcludeSemantics(
                        child: Text(_local ? 'Preview video' : 'Play video'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
    }
    // Only a player pauses when scrolled away (an idle tile costs nothing while scrolling).
    return c == null
        ? body
        : VisibilityDetector(
            key: _key,
            onVisibilityChanged: _visibility,
            child: body,
          );
  }

  Widget _sized(Widget child) => SizedBox(
    height: widget.height.isFinite ? widget.height : null,
    width: widget.width,
    child: child,
  );

  Widget _box(BuildContext context, Widget child, {String? label}) => Semantics(
    label: label,
    liveRegion: label != null,
    child: Container(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: _sized(Center(child: child)),
    ),
  );

  Widget _player(BuildContext context, VideoPlayerController c) {
    final v = c.value;
    final total = v.duration;
    final position = v.position > total ? total : v.position;
    final ratio = v.aspectRatio > 0 ? v.aspectRatio : 16 / 9;
    const fg = Colors.white;
    return ColoredBox(
      color: Colors.black,
      child: _sized(
        Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: ratio,
                child: ExcludeSemantics(child: VideoPlayer(c)),
              ),
            ),
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _toggle,
              ),
            ),
            if (v.isBuffering)
              Center(
                child: Semantics(
                  label: 'Buffering',
                  child: const CircularProgressIndicator(color: fg),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                color: Colors.black54,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                // Narrow previews (the composer's, small grid tiles) keep play and mute only.
                child: LayoutBuilder(
                  builder: (context, box) {
                    final compact = box.maxWidth < 260;
                    return Row(
                      mainAxisAlignment: compact
                          ? MainAxisAlignment.spaceBetween
                          : MainAxisAlignment.start,
                      children: [
                        IconButton(
                          key: const ValueKey('post-video-play-pause'),
                          tooltip: v.isPlaying ? 'Pause video' : 'Play video',
                          color: fg,
                          onPressed: _toggle,
                          icon: Icon(
                            v.isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                        ),
                        if (!compact)
                          Expanded(
                            child: Semantics(
                              label: 'Video position',
                              child: SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  trackHeight: 3,
                                  thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 6,
                                  ),
                                ),
                                child: Slider(
                                  key: const ValueKey('post-video-seek'),
                                  activeColor: fg,
                                  inactiveColor: Colors.white38,
                                  min: 0,
                                  max: total.inMilliseconds > 0
                                      ? total.inMilliseconds.toDouble()
                                      : 1,
                                  value: total.inMilliseconds > 0
                                      ? position.inMilliseconds.toDouble()
                                      : 0,
                                  onChanged: total.inMilliseconds > 0
                                      ? (ms) => unawaited(
                                          c.seekTo(
                                            Duration(milliseconds: ms.round()),
                                          ),
                                        )
                                      : null,
                                ),
                              ),
                            ),
                          ),
                        if (!compact)
                          Text(
                            '${_time(position)} / ${_time(total)}',
                            style: const TextStyle(color: fg, fontSize: 11),
                          ),
                        IconButton(
                          key: const ValueKey('post-video-mute'),
                          tooltip: _muted ? 'Unmute video' : 'Mute video',
                          color: fg,
                          onPressed: _toggleMute,
                          icon: Icon(
                            _muted
                                ? Icons.volume_off_rounded
                                : Icons.volume_up_rounded,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

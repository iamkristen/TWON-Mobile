import '../core/post_media.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:intl/intl.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/collection_cubit.dart';
import '../core/responsive_media.dart';
import '../core/theme.dart';
import 'brand_logo.dart';
import 'brand_motion.dart';
import 'protected_image.dart';
import 'post_video.dart';
import '../core/post_video.dart';

AppRepository repository(BuildContext context) => context.read<AppRepository>();
String dateLabel(String value) {
  final d = DateTime.tryParse(value);
  return d == null ? value : DateFormat.yMMMd().format(d.toLocal());
}

String money(int amount, String currency) => NumberFormat.simpleCurrency(
  name: currency.toUpperCase(),
).format(amount / 100);
Future<void> openUrl(String value) async {
  final uri = Uri.tryParse(value);
  if (uri == null || !['http', 'https'].contains(uri.scheme)) {
    throw const AppFailure('This link is unavailable.');
  }
  if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
    throw const AppFailure('Could not open this link.');
  }
}

void notice(BuildContext context, String message) => ScaffoldMessenger.of(
  context,
).showSnackBar(SnackBar(content: Text(message)));
Future<bool> confirm(BuildContext context, String title, String message) =>
    showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    ).then((value) => value ?? false);

/// MX-1a: an absolute http(s) link that [BrandImage] shows as an image (not
/// empty, a video, another file, or a private post-media link).
bool isDisplayableImageUrl(String url) {
  final uri = Uri.tryParse(url);
  return uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty &&
      !isVideoMedia(url) &&
      !isNonImageMedia(url) &&
      !isPrivatePostMediaLink(url);
}

class BrandImage extends StatelessWidget {
  const BrandImage(
    this.url, {
    super.key,
    this.height = 190,
    this.width,
    this.fit = BoxFit.cover,
    this.onImageResult,
    this.fallback,
  });
  final String url;
  final double height;
  final double? width;
  final BoxFit fit;

  /// MX-1a: when set, called once after a frame with true when the image
  /// shown (the sized variant, or the main image it falls back to) has been
  /// decoded, and false when it cannot be shown: a final load failure, or a
  /// URL that is not a displayable image (see [isDisplayableImageUrl]), which
  /// then shows the empty placeholder and is never fetched or played. When
  /// null (every other caller) the widget is unchanged.
  final ValueChanged<bool>? onImageResult;

  /// Shown instead of the broken-image icon when the image can't be loaded.
  final Widget? fallback;
  @override
  Widget build(BuildContext context) {
    final onResult = onImageResult;
    if (onResult == null) return _image(context);
    if (!isDisplayableImageUrl(url)) {
      return _ImageResultListener(
        urls: const [],
        cacheWidth: null,
        onResult: onResult,
        child: _image(context, empty: true),
      );
    }
    final sized = _sizedUrl(context);
    return _ImageResultListener(
      urls: [sized, if (sized != _src) _src],
      cacheWidth: decodeWidth(
        width ?? MediaQuery.maybeOf(context)?.size.width ?? 0,
        MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1,
        cover: fit == BoxFit.cover,
      ),
      onResult: onResult,
      child: _image(context),
    );
  }

  Widget _image(BuildContext context, {bool empty = false}) => ClipRRect(
    borderRadius: BorderRadius.circular(16),
    child: empty || url.isEmpty
        ? Container(
            height: height,
            width: width,
            color: Theme.of(context).colorScheme.surfaceContainer,
            child: const Icon(Icons.landscape_outlined, size: 40),
          )
        // POST-4D: videos play inside the app (never in an external browser).
        : isVideoMedia(url)
        ? PostVideo(url, height: height, width: width)
        : isNonImageMedia(_src)
        ? _MediaLinkTile(url: _src, height: height, width: width)
        : _network(context, _sizedUrl(context)),
  );

  /// POST-3: a private post-media link is opened from the API origin.
  String get _src => postMediaUrl(url);

  /// Task 04: a stored variant sized for the displayed width (responsive
  /// uploads only; other URLs are used as they are).
  String _sizedUrl(BuildContext context) {
    final media = MediaQuery.maybeOf(context);
    final logicalWidth = width ?? media?.size.width ?? 0;
    return responsiveImageUrl(
      _src,
      logicalWidth * (media?.devicePixelRatio ?? 1),
    );
  }

  Widget _network(BuildContext context, String imageUrl) =>
      // POST-4B (F1): private post media are never written to the disk cache.
      isPrivatePostMediaLink(url)
      ? ProtectedPostImage(
          imageUrl,
          height: height,
          width: width,
          fit: fit,
          cacheWidth: decodeWidth(
            width ?? MediaQuery.maybeOf(context)?.size.width ?? 0,
            MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1,
            cover: fit == BoxFit.cover,
          ),
        )
      : CachedNetworkImage(
          imageUrl: imageUrl,
          height: height,
          width: width,
          fit: fit,
          // Task 14: decode near the displayed size, not the stored 2048 px.
          memCacheWidth: decodeWidth(
            width ?? MediaQuery.maybeOf(context)?.size.width ?? 0,
            MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1,
            cover: fit == BoxFit.cover,
          ),
          placeholder: (_, _) => SizedBox(
            height: height,
            child: const Center(child: CircularProgressIndicator()),
          ),
          // A variant that cannot be loaded falls back to the main image.
          errorWidget: (_, _, _) => imageUrl != _src
              ? _network(context, _src)
              : fallback ??
                    SizedBox(
                      height: height,
                      child: const Center(
                        child: Icon(Icons.broken_image_outlined),
                      ),
                    ),
        );
}

/// MX-1a: reports whether [BrandImage]'s image decoded. It listens to the same
/// image (same provider and decode size, so the same cache entry) that
/// `CachedNetworkImage` shows, trying each URL in order as that widget falls
/// back, and reports once per set of URLs. A replaced image cancels the old
/// report, and nothing is reported after disposal. It does not change layout.
class _ImageResultListener extends StatefulWidget {
  const _ImageResultListener({
    required this.urls,
    required this.cacheWidth,
    required this.onResult,
    required this.child,
  });
  final List<String> urls;
  final int? cacheWidth;
  final ValueChanged<bool> onResult;
  final Widget child;
  @override
  State<_ImageResultListener> createState() => _ImageResultListenerState();
}

class _ImageResultListenerState extends State<_ImageResultListener> {
  ImageStream? _stream;
  ImageStreamListener? _listener;
  var _index = 0;
  var _generation = 0;
  var _settled = false;
  var _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _resolve();
    }
  }

  @override
  void didUpdateWidget(_ImageResultListener old) {
    super.didUpdateWidget(old);
    if (!listEquals(old.urls, widget.urls) || old.cacheWidth != widget.cacheWidth) {
      _stop();
      _generation++;
      _index = 0;
      _settled = false;
      _resolve();
    }
  }

  void _resolve() {
    final generation = _generation;
    if (_index >= widget.urls.length) return _finish(generation, false);
    final provider = ResizeImage.resizeIfNeeded(
      widget.cacheWidth,
      null,
      CachedNetworkImageProvider(widget.urls[_index]),
    );
    final listener = ImageStreamListener(
      (_, _) => _finish(generation, true),
      onError: (_, _) => _failed(generation),
    );
    _stream = provider.resolve(createLocalImageConfiguration(context))
      ..addListener(listener);
    _listener = listener;
  }

  void _failed(int generation) {
    if (!mounted || generation != _generation || _settled) return;
    _stop();
    _index++;
    _resolve();
  }

  void _finish(int generation, bool loaded) {
    if (!mounted || generation != _generation || _settled) return;
    _settled = true;
    _stop();
    // Never during a build: the owner may rebuild in response.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _generation) widget.onResult(loaded);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _stop() {
    final listener = _listener;
    if (listener != null) _stream?.removeListener(listener);
    _stream = null;
    _listener = null;
  }

  @override
  void dispose() {
    _stop();
    _generation++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Task 14: audio and documents are not loaded inline; a labelled tile opens
/// them on demand (nothing is downloaded while scrolling). POST-4D: videos are
/// played in the app by [PostVideo] and never reach this tile.
class _MediaLinkTile extends StatelessWidget {
  const _MediaLinkTile({required this.url, required this.height, this.width});
  final String url;
  final double height;
  final double? width;
  @override
  Widget build(BuildContext context) {
    final video = RegExp(
      r'\.(mp4|mov|webm)$',
      caseSensitive: false,
    ).hasMatch(Uri.tryParse(url)?.path ?? url);
    final label = video ? 'Play video' : 'Open file';
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: InkWell(
          onTap: () async {
            try {
              // POST-4B (F6): an expired private link is renewed first.
              final current = await currentPrivateLink(context, url);
              if (current == null) {
                throw const AppFailure('This file is no longer available.');
              }
              await openUrl(current);
            } catch (error) {
              if (context.mounted) notice(context, error.toString());
            }
          },
          child: SizedBox(
            height: height.isFinite ? height : null,
            width: width,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    video
                        ? Icons.play_circle_outline
                        : Icons.insert_drive_file_outlined,
                    size: 40,
                  ),
                  const SizedBox(height: 4),
                  ExcludeSemantics(child: Text(label)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class MemberAvatar extends StatelessWidget {
  const MemberAvatar(this.person, {super.key, this.radius = 22});
  final Json person;
  final double radius;
  @override
  Widget build(BuildContext context) {
    final url = person['avatar']?.toString() ?? '';
    final name =
        person['fullName']?.toString() ??
        person['handle']?.toString() ??
        'Pack';
    return CircleAvatar(
      radius: radius,
      backgroundColor: Theme.of(context).colorScheme.primaryContainer,
      child: url.isEmpty
          ? Text(name.isEmpty ? 'P' : name.substring(0, 1).toUpperCase())
          : ClipOval(
              child: BrandImage(url, height: radius * 2, width: radius * 2),
            ),
    );
  }
}

class ErrorPanel extends StatelessWidget {
  const ErrorPanel(this.message, {super.key, this.retry});
  final String message;
  final VoidCallback? retry;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(24),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Theme.of(context).colorScheme.primary.withValues(alpha: .1),
            border: Border.all(
              color: TwonPalette.moonBlue.withValues(alpha: .25),
            ),
          ),
          child: Icon(
            Icons.cloud_off_outlined,
            size: 30,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
        const SizedBox(height: 14),
        Text(
          message,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyLarge,
        ),
        if (retry != null) ...[
          const SizedBox(height: 14),
          FilledButton.icon(
            style: TwonButtonStyles.secondary(),
            onPressed: retry,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Try again'),
          ),
        ],
      ],
    ),
  );
}

class CollectionView extends StatelessWidget {
  const CollectionView({
    super.key,
    required this.path,
    required this.builder,
    this.query = const {},
    this.header,
    this.empty = 'Nothing here yet.',
    this.reverse = false,
    this.emptyAsset,
    this.reload,
    this.columns,
    this.onRefresh,
    this.loading,
  });
  final String path, empty;

  /// Shown while the first page loads (default: the moon loader), e.g. post skeletons.
  final Widget? loading;

  /// Also run on pull-to-refresh, beside reloading the first page (e.g. a page header's data).
  final Future<void> Function()? onRefresh;
  final Json query;
  final Widget Function(BuildContext, Entity, VoidCallback) builder;
  final Widget? header;
  final bool reverse;
  final String? emptyAsset;

  /// Optional grid: the number of cards per row for the list's content width.
  /// Rows are built lazily inside the same list, so paging, retry and refresh
  /// behave exactly as for a plain list; cards in a row share one height.
  final int Function(double width)? columns;
  static const _gridGap = 12.0;

  /// Reloads the list from the first page whenever it notifies (N1-D).
  final Listenable? reload;
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (c) => CollectionCubit(repository(c), path, query: query)..load(),
    child: _ReloadOn(
      signal: reload,
      child: BlocBuilder<CollectionCubit, CollectionState>(
        builder: (c, state) {
          final cubit = c.read<CollectionCubit>();
          final items = state.items;
          // A failed later page keeps what is loaded; its retry asks for that page again.
          final pageError = state.error != null && items.isNotEmpty;
          final before = <Widget>[
            ?header,
            if (state.loading)
              loading ??
                  const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: MoonPulseLoader()),
                  ),
            if (state.error != null && !pageError)
              ErrorPanel(state.error!, retry: () => cubit.load()),
            if (!state.loading && state.loaded && items.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: emptyAsset == null
                    ? Text(
                        empty,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Theme.of(c).colorScheme.onSurfaceVariant,
                        ),
                      )
                    : BrandEmptyState(
                        asset: emptyAsset!,
                        title: empty,
                        message: '',
                      ),
              ),
          ];
          final after = <Widget>[
            if (pageError)
              ErrorPanel(
                state.error!,
                retry: () => cubit.load(more: state.cursor != null),
              ),
            // Also the way on after the bounded auto-loading, or when the list is too short to scroll.
            if (state.cursor != null && !pageError)
              OutlinedButton(
                onPressed: state.loadingMore
                    ? null
                    : () => cubit.load(more: true),
                child: Text(state.loadingMore ? 'Loading…' : 'Load more'),
              ),
          ];
          return RefreshIndicator(
            onRefresh: () => Future.wait([
              cubit.load(),
              if (onRefresh != null) onRefresh!(),
            ]),
            child: NotificationListener<ScrollNotification>(
              // Infinite scroll: the next page ~500 px before the end, a bounded number of times
              // (CollectionCubit.canAutoLoad: one request at a time, none after a failure).
              onNotification: (n) {
                if (n.metrics.axis == Axis.vertical &&
                    n.metrics.extentAfter < 500 &&
                    cubit.canAutoLoad) {
                  cubit.load(more: true);
                }
                return false;
              },
              child: LayoutBuilder(
                builder: (c, box) {
                  Widget entry(BuildContext c, Entity e) => SubtleEntry(
                    key: ValueKey(e.id),
                    child: builder(c, e, () => cubit.load()),
                  );
                  // 16 px list padding on each side.
                  final perRow = columns == null
                      ? 1
                      : columns!(box.maxWidth - 32).clamp(1, 6);
                  final rows = columns == null
                      ? items.length
                      : (items.length / perRow).ceil();
                  return ListView.builder(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.all(16),
                    physics: const AlwaysScrollableScrollPhysics(),
                    reverse: reverse,
                    itemCount: before.length + rows + after.length,
                    itemBuilder: (c, i) {
                      if (i < before.length) return before[i];
                      final at = i - before.length;
                      if (at >= rows) return after[at - rows];
                      if (columns == null) return entry(c, items[at]);
                      final first = at * perRow;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: _gridGap),
                        child: IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var j = 0; j < perRow; j++) ...[
                                if (j > 0) const SizedBox(width: _gridGap),
                                Expanded(
                                  child: first + j < items.length
                                      ? entry(c, items[first + j])
                                      : const SizedBox.shrink(),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          );
        },
      ),
    ),
  );
}

/// Calls `CollectionCubit.load()` (first page) each time [signal] notifies.
class _ReloadOn extends StatefulWidget {
  const _ReloadOn({required this.signal, required this.child});
  final Listenable? signal;
  final Widget child;
  @override
  State<_ReloadOn> createState() => _ReloadOnState();
}

class _ReloadOnState extends State<_ReloadOn> {
  void _reload() {
    if (mounted) context.read<CollectionCubit>().load();
  }

  @override
  void initState() {
    super.initState();
    widget.signal?.addListener(_reload);
  }

  @override
  void didUpdateWidget(_ReloadOn old) {
    super.didUpdateWidget(old);
    if (old.signal != widget.signal) {
      old.signal?.removeListener(_reload);
      widget.signal?.addListener(_reload);
    }
  }

  @override
  void dispose() {
    widget.signal?.removeListener(_reload);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class DetailView extends StatelessWidget {
  const DetailView({
    super.key,
    required this.path,
    required this.builder,
    this.onRefresh,
  });
  final String path;
  final Widget Function(BuildContext, Entity, VoidCallback) builder;

  /// Also run on pull-to-refresh (e.g. re-reading related state beside the item).
  final VoidCallback? onRefresh;
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (c) => DetailCubit(repository(c), path)..load(cached: true),
    child: BlocBuilder<DetailCubit, DetailState>(
      builder: (c, state) {
        Future<void> refresh() {
          onRefresh?.call();
          return c.read<DetailCubit>().load();
        }

        if (state.item == null) {
          return state.loading
              ? const Center(child: MoonPulseLoader())
              : ErrorPanel(state.error ?? 'Not found.', retry: refresh);
        }
        return RefreshIndicator(
          onRefresh: refresh,
          child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(16),
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              if (state.error != null) ErrorPanel(state.error!, retry: refresh),
              builder(c, state.item!, refresh),
            ],
          ),
        );
      },
    ),
  );
}

class ActionButton extends StatelessWidget {
  const ActionButton({
    super.key,
    required this.label,
    required this.action,
    this.onSuccess,
    this.icon,
    this.confirmation,
    this.enabled = true,
    this.tonal = false,
    this.semanticLabel,
  });
  final String label;

  /// Spoken name when [label] alone is ambiguous (e.g. "Unblock Maya").
  final String? semanticLabel;
  final Future<dynamic> Function() action;
  final void Function(dynamic)? onSuccess;
  final IconData? icon;
  final String? confirmation;
  final bool enabled, tonal;
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => MutationCubit(),
    child: BlocConsumer<MutationCubit, MutationState>(
      listener: (c, s) {
        if (s.error != null) notice(c, s.error!);
        if (s.success) onSuccess?.call(s.result);
      },
      builder: (c, s) {
        Future<void> run() async {
          if (confirmation != null && !await confirm(c, label, confirmation!)) {
            return;
          }
          if (!c.mounted) return;
          await c.read<MutationCubit>().run(action);
        }

        final content = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (s.busy)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else if (icon != null)
              Icon(icon, size: 18),
            if (s.busy || icon != null) const SizedBox(width: 8),
            Flexible(child: Text(label, semanticsLabel: semanticLabel)),
          ],
        );
        return tonal
            ? FilledButton.tonal(
                style: TwonButtonStyles.secondary(),
                onPressed: enabled && !s.busy ? run : null,
                child: content,
              )
            : FilledButton(
                onPressed: enabled && !s.busy ? run : null,
                child: content,
              );
      },
    ),
  );
}

class PageHeading extends StatelessWidget {
  const PageHeading(this.title, this.description, {super.key});
  final String title, description;
  @override
  Widget build(BuildContext c) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // A11Y-FINAL (R6): the page's title is announced as a heading, so screen
        // reader users can jump to it (it was read as plain text).
        // `container` gives the title its own node: without it the header flag
        // landed on the enclosing group, so on the Clan page the name, member
        // count, description and even the Join/Report buttons became one heading.
        Semantics(
          container: true,
          header: true,
          child: Text(
            title,
            style: Theme.of(c).textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: -.5,
            ),
          ),
        ),
        if (description.isNotEmpty) const SizedBox(height: 6),
        // Its own node too, so it is read after the heading, not folded into
        // the surrounding group (which is spoken before its children).
        if (description.isNotEmpty)
          Semantics(
            container: true,
            child: Text(
              description,
              style: Theme.of(c).textTheme.bodyMedium?.copyWith(
                color: Theme.of(c).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    ),
  );
}

class SubtleEntry extends StatelessWidget {
  const SubtleEntry({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext c) => MediaQuery.of(c).disableAnimations
      ? child
      : child
            .animate()
            .fadeIn(duration: 180.ms)
            .moveY(begin: 5, end: 0, duration: 180.ms);
}

class ResourcePanel extends StatelessWidget {
  const ResourcePanel({
    super.key,
    required this.path,
    required this.builder,
    this.compact = false,
  });
  final bool compact;
  final String path;
  final Widget Function(BuildContext, Entity, VoidCallback) builder;
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (c) => DetailCubit(repository(c), path)..load(cached: true),
    child: BlocBuilder<DetailCubit, DetailState>(
      builder: (c, s) {
        if (s.item == null) {
          if (compact) {
            return s.loading
                ? const SizedBox(
                    width: 48,
                    height: 48,
                    child: Center(
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                : IconButton(
                    tooltip: 'Retry gathering permissions',
                    onPressed: () => c.read<DetailCubit>().load(),
                    icon: const Icon(Icons.cloud_off_outlined),
                  );
          }

          return s.loading
              ? const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                )
              : ErrorPanel(
                  s.error ?? 'Unavailable.',
                  retry: () => c.read<DetailCubit>().load(),
                );
        }
        return builder(c, s.item!, () => c.read<DetailCubit>().load());
      },
    ),
  );
}

/// App bar and menu lockup: the official logo beside the TWON name, in a
/// [width] x [width] * .34 box (scaled down, never stretched, if narrower).
class BrandWordmark extends StatelessWidget {
  const BrandWordmark({super.key, this.width = 112});
  final double width;
  @override
  Widget build(BuildContext c) {
    final dark = Theme.of(c).brightness == Brightness.dark;
    final height = width * .34;
    return Semantics(
      label: 'The Wolves of Nepal',
      image: true,
      child: ExcludeSemantics(
        child: SizedBox(
          width: width,
          height: height,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                BrandLogo(size: height),
                SizedBox(width: height * .22),
                Text(
                  'TWON',
                  style: TextStyle(
                    fontFamily: 'Inter',
                    fontWeight: FontWeight.w800,
                    fontSize: height * .52,
                    height: 1,
                    letterSpacing: height * .06,
                    color: dark ? TwonPalette.moonlight : TwonPalette.midnight,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Branded empty state: approved TWON wolf art (decorative, hidden from
/// screen readers) over a single soft moonlight halo, then the message.
class BrandEmptyState extends StatelessWidget {
  const BrandEmptyState({
    super.key,
    required this.asset,
    required this.title,
    required this.message,
    this.action,
  });
  final String asset, title, message;
  final Widget? action;
  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final dark = Theme.of(c).brightness == Brightness.dark;
    return Center(
      child: StealthEntrance(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        (dark ? TwonPalette.moonlight : TwonPalette.moonBlue)
                            .withValues(alpha: dark ? .12 : .2),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: SvgPicture.asset(
                      'assets/illustrations/$asset.svg',
                      height: 150,
                      excludeFromSemantics: true,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Semantics(
                header: true,
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: Theme.of(c).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (message.isNotEmpty) const SizedBox(height: 8),
              if (message.isNotEmpty)
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              if (action != null) ...[const SizedBox(height: 16), action!],
            ],
          ),
        ),
      ),
    );
  }
}

/// List row surface for unread-aware items (chats, signals): a soft tint and
/// a crimson edge when unread, a plain surface once read. Announces "Unread",
/// unless [announce] is false because the row's own label already says it.
class UnreadSurface extends StatelessWidget {
  const UnreadSurface({
    super.key,
    required this.unread,
    required this.child,
    this.announce = true,
  });
  final bool unread;
  final Widget child;
  final bool announce;
  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final dark = Theme.of(c).brightness == Brightness.dark;
    final tint = unread
        ? (dark
              ? TwonPalette.moonBlue.withValues(alpha: .1)
              : scheme.primary.withValues(alpha: .05))
        : Colors.transparent;
    return Semantics(
      value: unread && announce ? 'Unread' : null,
      child: AnimatedContainer(
        duration: TwonMotion.of(c, TwonMotion.base),
        curve: TwonMotion.curve,
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: tint,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: unread
                ? scheme.primary.withValues(alpha: .22)
                : scheme.outlineVariant.withValues(alpha: .35),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        // Its own Material, so ListTile ink and hover paint above the tint.
        child: Stack(
          children: [
            Material(type: MaterialType.transparency, child: child),
            if (unread)
              Positioned(
                left: 0,
                top: 12,
                bottom: 12,
                child: Container(
                  width: 3,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: const BorderRadius.horizontal(
                      right: Radius.circular(3),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Compact crimson count (unread chats, signals). Decorative: the row says it.
class CountPill extends StatelessWidget {
  const CountPill(this.count, {super.key});
  final int count;
  @override
  Widget build(BuildContext c) => ExcludeSemantics(
    child: Container(
      constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: Theme.of(c).brightness == Brightness.dark
            ? TwonPalette.crimson
            : Theme.of(c).colorScheme.primary,
        borderRadius: BorderRadius.circular(10),
      ),
      // Sized to its label (never stretched by the parent), centred within the 20 px minimum.
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(
          count > 99 ? '99+' : '$count',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w800,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ),
    ),
  );
}

/// Short relative time for lists: "now", "5m", "3h", "2d", then a date.
String shortTimeLabel(String value, {DateTime? now}) {
  final d = DateTime.tryParse(value)?.toLocal();
  if (d == null) return '';
  final diff = (now ?? DateTime.now()).difference(d);
  if (diff.inMinutes < 1) return 'now';
  if (diff.inHours < 1) return '${diff.inMinutes}m';
  if (diff.inDays < 1) return '${diff.inHours}h';
  if (diff.inDays < 7) return '${diff.inDays}d';
  return DateFormat.MMMd().format(d);
}

class SwipeReply extends StatefulWidget {
  const SwipeReply({
    super.key,
    required this.child,
    required this.onReply,
    this.enabled = true,
  });
  final Widget child;
  final VoidCallback onReply;
  final bool enabled;
  @override
  State<SwipeReply> createState() => _SwipeReplyState();
}

class _SwipeReplyState extends State<SwipeReply> {
  double distance = 0;
  bool dragging = false;
  void finish({bool cancelled = false}) {
    if (!cancelled && distance >= 56) {
      HapticFeedback.selectionClick();
      widget.onReply();
    }
    setState(() {
      distance = 0;
      dragging = false;
    });
  }

  @override
  Widget build(BuildContext c) => Semantics(
    customSemanticsActions: widget.enabled
        ? {const CustomSemanticsAction(label: 'Reply'): widget.onReply}
        : null,
    child: GestureDetector(
      onHorizontalDragStart: widget.enabled
          ? (_) => setState(() => dragging = true)
          : null,
      onHorizontalDragUpdate: widget.enabled
          ? (d) =>
                setState(() => distance = (distance + d.delta.dx).clamp(0, 80))
          : null,
      onHorizontalDragEnd: widget.enabled ? (_) => finish() : null,
      onHorizontalDragCancel: widget.enabled
          ? () => finish(cancelled: true)
          : null,
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          if (distance > 4)
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Icon(
                Icons.reply_rounded,
                color: distance >= 56
                    ? Theme.of(c).colorScheme.primary
                    : Theme.of(c).colorScheme.onSurfaceVariant,
              ),
            ),
          AnimatedContainer(
            duration: dragging || MediaQuery.disableAnimationsOf(c)
                ? Duration.zero
                : const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            transform: Matrix4.translationValues(distance, 0, 0),
            child: widget.child,
          ),
        ],
      ),
    ),
  );
}

class WolfLandscape extends StatelessWidget {
  const WolfLandscape({super.key});
  @override
  Widget build(BuildContext c) => ClipRRect(
    borderRadius: BorderRadius.circular(24),
    child: DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [TwonPalette.navyRaised, TwonPalette.navy, Color(0xff3a1222)],
        ),
      ),
      child: Stack(
        children: [
          Positioned.fill(child: CustomPaint(painter: _TerritoryPainter())),
          Positioned(
            right: 8,
            bottom: -10,
            child: ExcludeSemantics(
              child: SvgPicture.asset(
                'assets/illustrations/no-clan-found.svg',
                width: 185,
                height: 185,
              ),
            ),
          ),
          const Positioned(
            left: 20,
            top: 20,
            child: Icon(
              Icons.nightlight_round,
              color: Color(0xffffc6d1),
              size: 24,
            ),
          ),
        ],
      ),
    ),
  );
}

class _TerritoryPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xff7c8fac).withValues(alpha: .18);
    final back = Path()
      ..moveTo(0, size.height * .86)
      ..lineTo(size.width * .28, size.height * .34)
      ..lineTo(size.width * .48, size.height * .74)
      ..lineTo(size.width * .68, size.height * .42)
      ..lineTo(size.width, size.height * .86)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(back, paint);
    paint.color = const Color(0xff0c172d).withValues(alpha: .45);
    final front = Path()
      ..moveTo(0, size.height)
      ..lineTo(size.width * .16, size.height * .70)
      ..lineTo(size.width * .36, size.height * .91)
      ..lineTo(size.width * .57, size.height * .58)
      ..lineTo(size.width * .88, size.height)
      ..close();
    canvas.drawPath(front, paint);
    paint.color = const Color(0xffe9efff).withValues(alpha: .45);
    for (final point in [
      const Offset(.23, .15),
      const Offset(.4, .26),
      const Offset(.58, .12),
      const Offset(.79, .24),
    ]) {
      canvas.drawCircle(
        Offset(point.dx * size.width, point.dy * size.height),
        1.3,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _TerritoryPainter oldDelegate) => false;
}

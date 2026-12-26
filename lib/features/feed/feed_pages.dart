import '../../core/post_media.dart';
import '../../core/post_video.dart';
import '../../shared/post_video.dart';
import 'dart:async';
import 'dart:io';
import 'package:dio/dio.dart' show CancelToken;
import 'package:file_picker/file_picker.dart';
import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';
import 'package:visibility_detector/visibility_detector.dart';
import '../../core/ad_tracking.dart';
import '../../core/models.dart';
import '../../core/env_config.dart';
import '../../core/collection_cubit.dart';
import '../../core/theme.dart';
import '../../shared/floating_scroll_header.dart';
import '../../shared/immersive_nav.dart';
import '../../shared/widgets.dart';
import '../../shared/protected_image.dart';
import '../../core/protected_media.dart';
import '../../shared/forms.dart';
import '../auth/auth_cubit.dart';
import '../account/account_pages.dart';
import 'post_composer_support.dart';
import 'post_limits.dart';
import 'post_moderation.dart';
import 'post_engagement_cubit.dart';
import 'post_drafts.dart';
import 'post_type_badge.dart';
import 'comment_gif_picker.dart';
import 'feed_shimmer.dart';
import '../clans/clan_attribution.dart';

const postTypes = ['general', 'housing', 'visa', 'fraud', 'scam', 'help'];

String postTypeLabel(String value) => postTypeDisplayLabel(value);
IconData postTypeIcon(String value) => switch (value) {
  'housing' => Icons.home_outlined,
  'visa' => Icons.badge_outlined,
  'fraud' => Icons.gpp_maybe_outlined,
  'scam' => Icons.report_outlined,
  'help' => Icons.volunteer_activism_outlined,
  _ => Icons.chat_bubble_outline_rounded,
};

/// A11Y-FINAL (V1): the Everyone / Following switch. At large text sizes (up to
/// the largest iOS accessibility size) a label no longer fits half the width,
/// and side by side it was broken mid-word and clipped by the rounded ends. When
/// either label would not fit its half, the two segments are stacked instead,
/// each full width. Normal text sizes keep the side-by-side switch unchanged.
/// As a last resort a label is scaled down rather than broken mid-word.
class FeedViewToggle extends StatelessWidget {
  const FeedViewToggle({
    super.key,
    required this.following,
    required this.onChanged,
  });
  final bool following;
  final ValueChanged<bool> onChanged;
  static const labels = ['Everyone', 'Following'];

  /// Horizontal space a segment needs around its label: Material 3's 12 dp
  /// padding on each side, the 1 dp outline, and a little slack.
  @visibleForTesting
  static const double segmentChrome = 32;

  /// Whether the labels need the stacked layout at [width].
  @visibleForTesting
  static bool stacks(double width, TextStyle? style, TextScaler scaler) {
    // Normal and smaller text keep the side-by-side switch exactly as before.
    if (scaler.scale(1) <= 1) return false;
    final half = width / 2;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final need = painter.width + segmentChrome;
      painter.dispose();
      if (need > half) return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext c) {
    final style = Theme.of(c).textTheme.labelLarge;
    final scaler = MediaQuery.textScalerOf(c);
    return LayoutBuilder(
      builder: (c, box) {
        final stacked = stacks(box.maxWidth, style, scaler);
        Widget label(String text) => FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(text, maxLines: 1, softWrap: false),
        );
        final toggle = SegmentedButton<bool>(
          key: const Key('feed-view'),
          direction: stacked ? Axis.vertical : Axis.horizontal,
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: false, label: label(labels[0])),
            ButtonSegment(value: true, label: label(labels[1])),
          ],
          selected: {following},
          onSelectionChanged: (v) => onChanged(v.first),
        );
        // Stacked segments span the width (expandedInsets would stretch the
        // vertical axis instead, which a scrolling feed cannot give).
        return stacked
            ? SizedBox(width: box.maxWidth, child: toggle)
            : toggle;
      },
    );
  }
}

class FeedPage extends StatefulWidget {
  const FeedPage({super.key, this.clanId});
  final String? clanId;
  @override
  State<FeedPage> createState() => _FeedPageState();
}

class _FeedPageState extends State<FeedPage> {
  /// POST-4E (D-P11 a): everyone's posts or posts by members you follow; both newest first.
  bool following = false;
  @override
  Widget build(BuildContext c) => BlocProvider(
    key: ValueKey(following),
    create: (d) => CollectionCubit(
      repository(d),
      // The server decides what the following feed may show (never filtered here).
      following ? 'posts/following' : 'posts',
      query: {if (widget.clanId != null) 'clanId': widget.clanId},
    )..load(cached: !following),
    child: FeedTimeline(
      clanId: widget.clanId,
      following: following,
      onFollowing: widget.clanId == null
          ? (v) => setState(() => following = v)
          : null,
    ),
  );
}

class FeedTimeline extends StatefulWidget {
  const FeedTimeline({super.key, this.clanId, this.following = false, this.onFollowing});
  final String? clanId;
  /// POST-4E: the home feed's Everyone / Following choice (null: no choice, e.g. a clan feed).
  final bool following;
  final ValueChanged<bool>? onFollowing;
  @override
  State<FeedTimeline> createState() => _FeedTimelineState();
}

class _FeedTimelineState extends State<FeedTimeline> {
  final scroll = ScrollController();
  @override
  void initState() {
    super.initState();
    scroll.addListener(_nextPage);
  }

  /// Prefetch the next page ~500 px before the end, a bounded number of times.
  void _nextPage() {
    if (scroll.hasClients && scroll.position.extentAfter < 500) {
      final cubit = context.read<CollectionCubit>();
      if (cubit.canAutoLoad) cubit.load(more: true);
    }
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  Future<void> compose({bool photos = false}) async {
    final uri = Uri(
      path: '/posts/new',
      queryParameters: {
        if (widget.clanId != null) 'clan': widget.clanId!,
        if (photos) 'photos': 'true',
      },
    );
    final published = await context.push<bool>(uri.toString());
    if (mounted && published == true) {
      await context.read<CollectionCubit>().load();
    }
  }

  @override
  Widget build(BuildContext c) => BlocConsumer<CollectionCubit, CollectionState>(
    listener: (_, state) {
      if (!state.loading && !state.loadingMore && state.error == null && state.cursor != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _nextPage(); });
      }
    },
    builder: (d, s) {
      final cubit = d.read<CollectionCubit>();
      // Den (the home feed in the app shell) is immersive: the shell's top bar
      // floats in this scroll, hiding while reading on and returning on any
      // scroll back, and the feed runs behind the floating dock.
      final immersive = widget.clanId == null ? ImmersiveNav.maybeOf(c) : null;
      final nav = immersive?.controller;
      final refresh = RefreshIndicator(
        onRefresh: () => cubit.load(),
        edgeOffset: immersive == null ? 0 : _topBarHeight,
        child: CustomScrollView(
          key: PageStorageKey('feed:${widget.clanId ?? (widget.following ? 'following' : 'home')}'),
          controller: scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (immersive != null)
              ListenableBuilder(
                listenable: nav!,
                builder: (c, _) => FloatingScrollHeader(
                  key: const ValueKey('den-top-bar'),
                  keepVisible: nav.pinned,
                  revealRequests: nav.revealRequests,
                  child: SizedBox(
                    height: _topBarHeight,
                    child: immersive.topBar(c),
                  ),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FeedComposer(
                      onCompose: () => compose(),
                      onPhotos: () => compose(photos: true),
                    ),
                    const SizedBox(height: 12),
                    if (widget.onFollowing != null) ...[
                      FeedViewToggle(
                        following: widget.following,
                        onChanged: widget.onFollowing!,
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (s.loading && s.items.isNotEmpty)
                      const LinearProgressIndicator(),
                  ],
                ),
              ),
            ),
            if (s.loading && s.items.isEmpty)
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverList.list(
                  children: const [FeedSkeleton(), FeedSkeleton()],
                ),
              )
            else if (s.items.isEmpty && s.error != null)
              SliverFillRemaining(
                hasScrollBody: false,
                child: ErrorPanel(s.error!, retry: () => cubit.load()),
              )
            else if (s.items.isEmpty && widget.following)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: BrandEmptyState(
                  asset: 'empty-feed',
                  title: 'Nothing from your pack yet.',
                  message: 'Follow members to see their latest posts here, newest first.',
                ),
              )
            else if (s.items.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: BrandEmptyState(
                  asset: 'empty-feed',
                  title: 'Every pack starts with a howl.',
                  message: 'Share a story or ask your first question.',
                  action: TextButton(
                    onPressed: () => compose(),
                    child: const Text('What’s on your mind?'),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverList.builder(
                  itemCount: s.items.length,
                  itemBuilder: (d, index) => Column(
                    children: [
                      PostCard(
                        key: ValueKey(s.items[index].id),
                        post: s.items[index],
                        refresh: () => cubit.load(),
                        onChanged: cubit.replace,
                        showClanAttribution: widget.clanId == null,
                      ),
                      if (widget.clanId == null && index == 5)
                        const SponsoredSlot(),
                    ],
                  ),
                ),
              ),
            SliverPadding(
              // Clear of the floating dock (its height is in the bottom
              // padding), so the last post's actions can be reached.
              padding: EdgeInsets.fromLTRB(
                16,
                0,
                16,
                24 + MediaQuery.paddingOf(c).bottom,
              ),
              sliver: SliverToBoxAdapter(
                child: Column(
                  children: [
                    if (s.error != null && s.items.isNotEmpty)
                      ErrorPanel(
                        s.error!,
                        retry: () => cubit.load(more: s.cursor != null),
                      ),
                    if (s.loadingMore)
                      const FeedSkeleton(),
                    if (s.cursor != null && !s.loadingMore && s.error == null)
                      TextButton(
                        onPressed: () => cubit.load(more: true),
                        child: const Text('More from your pack'),
                      ),
                    if (s.loaded && s.items.isNotEmpty && s.cursor == null)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.check_circle_outline,
                              size: 18,
                              color: Theme.of(c).colorScheme.primary,
                            ),
                            const SizedBox(width: 8),
                            const Text('You’re all caught up.'),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
      if (nav == null) return refresh;
      return NotificationListener<ScrollNotification>(
        onNotification: nav.onScroll,
        child: refresh,
      );
    },
  );
}

/// The Den top bar's height: the shell's toolbar and its 1 dp divider.
const double _topBarHeight = kToolbarHeight + 1;

class FeedComposer extends StatelessWidget {
  const FeedComposer({
    super.key,
    required this.onCompose,
    required this.onPhotos,
  });
  final Future<void> Function() onCompose, onPhotos;
  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final user = c.watch<AuthCubit>().state.user ?? {};
    final placeholder = Theme.of(c).brightness == Brightness.dark
        ? const Color(0xFFA9B9D0)
        : const Color(0xFF52647E);
    final outline = Theme.of(c).brightness == Brightness.dark
        ? const Color(0xFF465572)
        : const Color(0xFFA0AEC3);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: outline.withValues(alpha: .75)),
      ),
      child: Row(
        children: [
          Semantics(
            label: 'Your profile',
            button: true,
            child: InkWell(
              borderRadius: BorderRadius.circular(24),
              onTap: () => c.push('/profile'),
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: .65),
                    width: 1.5,
                  ),
                ),
                child: MemberAvatar(user, radius: 20),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Material(
              color: scheme.surfaceContainer.withValues(alpha: .55),
              borderRadius: BorderRadius.circular(28),
              child: Row(
                children: [
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(28),
                      onTap: onCompose,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 18, 4, 18),
                        child: Text(
                          'What’s on your mind?',
                          style: TextStyle(
                            color: placeholder,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Add photos',
                    onPressed: onPhotos,
                    icon: Icon(
                      Icons.photo_library_outlined,
                      color: placeholder,
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class FeedSkeleton extends StatelessWidget {
  const FeedSkeleton({super.key});
  @override
  Widget build(BuildContext c) {
    final color = Theme.of(c).colorScheme.surfaceContainer;
    return Semantics(
      label: 'Loading posts',
      child: Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Theme.of(c).colorScheme.surface,
          borderRadius: BorderRadius.circular(24),
        ),
        child: FeedShimmer(
          child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(backgroundColor: color),
                const SizedBox(width: 12),
                Container(width: 140, height: 14, color: color),
              ],
            ),
            const SizedBox(height: 24),
            Container(height: 12, color: color),
            const SizedBox(height: 10),
            Container(width: 180, height: 12, color: color),
            const SizedBox(height: 24),
            Container(
              height: 180,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ],
          ),
        ),
      ),
    );
  }
}

class AnonymousWolfAvatar extends StatelessWidget {
  const AnonymousWolfAvatar({super.key, this.radius = 22});
  final double radius;
  @override
  Widget build(BuildContext context) => ClipOval(
    child: Image.asset(
      'assets/branding/anonymous-wolf.png',
      width: radius * 2,
      height: radius * 2,
      fit: BoxFit.cover,
      excludeFromSemantics: true,
    ),
  );
}

class PostCard extends StatefulWidget {
  const PostCard({
    super.key,
    required this.post,
    required this.refresh,
    this.onChanged,
    this.showClanAttribution = false,
  });
  final Entity post;
  final VoidCallback refresh;
  final void Function(Entity)? onChanged;

  /// Den: a "Posted in [clan]" row under the header (never for anonymous posts, and not
  /// inside the clan's own feed, which leaves this off).
  final bool showClanAttribution;
  @override
  State<PostCard> createState() => _PostCardState();
}

class _PostCardState extends State<PostCard> {
  bool expanded = false;
  Entity get post => context.read<PostEngagementCubit>().resolve(widget.post);
  bool get liking => context.read<PostEngagementCubit>().state.busy.contains(post.id);
  bool get liked => post.strings('likes').contains(context.read<AuthCubit>().userId);

  Future<void> like({bool onlyLike = false}) async {
    try {
      await context.read<PostEngagementCubit>().toggleLike(
        post, context.read<AuthCubit>().userId, onlyLike: onlyLike,
      );
      if (!mounted) return;
      widget.onChanged?.call(post);
      HapticFeedback.selectionClick();
    } catch (error) {
      if (mounted) notice(context, error.toString());
    }
  }

  /// POST-4E: saved posts are the member's own (nobody else learns of them).
  Future<void> bookmark() async {
    final engagement = context.read<PostEngagementCubit>();
    if (engagement.state.busy.contains('bookmark:${post.id}')) return;
    final saving = !post.flag('bookmarked');
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await engagement.toggleBookmark(post);
      if (mounted) widget.onChanged?.call(post);
      HapticFeedback.selectionClick();
      // Subtle confirmation of the server-confirmed result (also when the card
      // has left the Saved list meanwhile).
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          key: const ValueKey('bookmark-confirmation'),
          duration: const Duration(seconds: 2),
          content: Text(saving ? 'Post saved' : 'Removed from saved posts'),
        ));
    } catch (error) {
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          key: const ValueKey('bookmark-error'),
          content: Text(bookmarkFailureCopy(error, saving: saving)),
        ));
    }
  }

  Future<void> comments() async {
    final id = post.id;
    await showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      enableDrag: true,
      isDismissible: true,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheet) => AnimatedPadding(
        duration: MediaQuery.disableAnimationsOf(sheet)
            ? Duration.zero : const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
        child: DraggableScrollableSheet(
          initialChildSize: .78,
          minChildSize: .3,
          maxChildSize: .95,
          expand: false,
          snap: true,
          snapSizes: const [.78],
          shouldCloseOnMinExtent: true,
          builder: (_, scrollController) => CommentsPane(id, scrollController: scrollController, visibility: post.text('visibility', 'public'), anonymous: post.flag('isAnonymous')),
        ),
      ),
    );
  }

  Future<void> share() async {
    // POST-3: a clan-only post never leaves its clan (no repost; the link opens for members only).
    final clanOnly = post.text('visibility') == 'clan';
    await showModalBottomSheet(
      context: context,
      useSafeArea: true,
      builder: (sheet) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.ios_share_rounded),
              title: const Text('Send to someone'),
              subtitle: Text(clanOnly ? 'Only current clan members can open it' : 'Share a link to this post'),
              onTap: () async {
                Navigator.pop(sheet);
                final engagement = context.read<PostEngagementCubit>();
                final id = post.id;
                final result = await SharePlus.instance.share(
                  ShareParams(
                    text: '${AppConfig.websiteUrl}/feed?post=${post.id}',
                  ),
                );
                if (result.status == ShareResultStatus.success && !clanOnly) {
                  try { await engagement.recordShare(id); } catch (_) {
                    if (mounted) notice(context, 'Shared, but the share count could not update.');
                  }
                }
              },
            ),
            if (!clanOnly) ListTile(
              leading: const Icon(Icons.repeat_rounded),
              title: const Text('Share with your pack'),
              subtitle: const Text('Add a thought and repost'),
              onTap: () {
                Navigator.pop(sheet);
                // POST-2 (POST-12): one id per share; a retry is stored once.
                final shareId = RequestIdSlot();
                showModalBottomSheet(
                  context: context,
                  isScrollControlled: true,
                  useSafeArea: true,
                  builder: (d) => SizedBox(
                    height: MediaQuery.sizeOf(d).height * .75,
                    child: FeatureForm(
                      title: 'Share with your pack',
                      fields: const [
                        FieldSpec(
                          'body',
                          'Add a thought',
                          kind: FieldKind.multiline,
                          required: false,
                        ),
                      ],
                      submit: (v) {
                        final limit = postLimitError('${v['body'] ?? ''}');
                        if (limit != null) throw AppFailure(limit);
                        return repository(context).request(
                          'posts/${post.id}/share',
                          method: 'POST',
                          body: {...v, 'clientRequestId': shareId.idFor([post.id, v])},
                        );
                      },
                      onSuccess: (_) {
                        context.read<PostEngagementCubit>().refresh(post.id).catchError((Object _) {});
                        Navigator.pop(d);
                        widget.refresh();
                      },
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> option(String value) async {
    if (value == 'report') {
      await showReport(context, 'post', post.id);
    } else if (value == 'edit') {
      await context.push('/posts/${post.id}/edit', extra: post.data);
      if (mounted) widget.refresh();
    } else if (value == 'delete') {
      if (!await confirm(
        context,
        'Delete post?',
        'This post and its comments will be removed.',
      )) {
        return;
      }
      if (!mounted) return;
      try {
        await repository(context).request('posts/${post.id}', method: 'DELETE');
        if (mounted) widget.refresh();
      } catch (error) {
        if (mounted) notice(context, error.toString());
      }
    }
  }

  @override
  Widget build(BuildContext c) {
    c.watch<PostEngagementCubit>();
    final scheme = Theme.of(c).colorScheme;
    final author = post.object('authorId');
    final anonymous = post.flag('isAnonymous');
    final own = entityId(post.data['authorId']) == c.read<AuthCubit>().userId;
    final body = post.text('body');
    final clanId = widget.showClanAttribution && !anonymous ? entityId(post.data['clanId']).trim() : '';
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: .35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 6, 0),
            child: Row(
              children: [
                anonymous
                    ? const AnonymousWolfAvatar(radius: 22)
                    : MemberAvatar(author, radius: 22),
                const SizedBox(width: 11),
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: anonymous || author['handle'] == null
                        ? null
                        : () => c.push('/members/${author['handle']}'),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          anonymous
                              ? 'Anonymous Wolf'
                              : author['fullName']?.toString() ?? 'Pack member',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 3),
                        // TAG-1: a Wrap, not a Row, so when the line is too
                        // narrow the category badge moves whole onto the next
                        // line instead of being squeezed until its label breaks
                        // mid-word. When it fits, it is the same single line.
                        Wrap(
                          key: const ValueKey('post-meta'),
                          crossAxisAlignment: WrapCrossAlignment.center,
                          runSpacing: 4,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    relativePostTime(post.text('createdAt')),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                                const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 5),
                                  child: Text('·'),
                                ),
                                Icon(
                                  post.text('visibility') == 'private'
                                      ? Icons.lock_outline_rounded
                                      : post.text('visibility') == 'clan'
                                      ? Icons.groups_outlined
                                      : Icons.public_rounded,
                                  size: 12,
                                  color: scheme.onSurfaceVariant,
                                  semanticLabel: postVisibilityLabel(post.text('visibility')),
                                ),
                                const SizedBox(width: 6),
                              ],
                            ),
                            PostTypeBadge(post.text('type', 'general')),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Post options',
                  onSelected: option,
                  itemBuilder: (_) => [
                    if (own) ...[
                      const PopupMenuItem(
                        value: 'edit',
                        child: Text('Edit post'),
                      ),
                      const PopupMenuItem(
                        value: 'delete',
                        child: Text('Delete post'),
                      ),
                    ] else
                      const PopupMenuItem(
                        value: 'report',
                        child: Text('Report post'),
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (clanId.isNotEmpty) ClanAttributionRow(clanId, key: ValueKey('clan-row-$clanId')),
          Padding(
            padding: EdgeInsets.fromLTRB(16, clanId.isNotEmpty ? 6 : 14, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // POST-2: only the author receives this mark (nobody else sees the post).
                if (post.object('removedByModeration').isNotEmpty)
                  RemovedNotice(post.object('removedByModeration'), kind: 'post'),
                SocialPostText(
                  text: expanded || body.length <= 280
                      ? body
                      : '${body.substring(0, 280).trimRight()}…',
                  mentions: post.rows('mentionDisplay'),
                  style: Theme.of(
                    c,
                  ).textTheme.bodyLarge?.copyWith(height: 1.5, fontSize: 15),
                ),
                if (body.length > 280)
                  TextButton(
                    onPressed: () => setState(() => expanded = !expanded),
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(48, 40),
                    ),
                    child: Text(expanded ? 'Show less' : 'Read more'),
                  ),
                if (post.text('type') != 'general' &&
                    post.text('type').isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      '#${post.text('type')}',
                      style: TextStyle(
                        color: scheme.primary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                if (post.data['sharedPostId'] is Map)
                  Container(
                    margin: const EdgeInsets.only(top: 12),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainer,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Shared with the pack',
                          style: Theme.of(c).textTheme.labelSmall,
                        ),
                        const SizedBox(height: 8),
                        SocialPostText(
                          text: asJson(post.data['sharedPostId'])['body']?.toString() ?? 'Shared post',
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (post.strings('media').isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
              child: GestureDetector(
                onDoubleTap: () => like(onlyLike: true),
                // POST-4B: private images renew expired links from this post.
                child: ProtectedMediaScope(
                  source: ProtectedMediaSource.post(post.id),
                  child: PostMediaGallery(urls: post.strings('media')),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            child: Row(
              children: [
                Expanded(
                  child: SocialAction(
                    label: '${post.number('likeCount')}',
                    semanticLabel: '${post.number('likeCount')} likes',
                    icon: liked
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    selected: liked,
                    busy: liking,
                    onTap: like,
                  ),
                ),
                Expanded(
                  child: SocialAction(
                    label: '${post.number('commentCount')}',
                    semanticLabel: '${post.number('commentCount')} comments',
                    icon: Icons.chat_bubble_outline_rounded,
                    onTap: comments,
                  ),
                ),
                Expanded(
                  child: SocialAction(
                    label: '${post.number('shareCount')}',
                    semanticLabel: '${post.number('shareCount')} shares',
                    icon: Icons.ios_share_rounded,
                    onTap: share,
                  ),
                ),
                if (c.read<AuthCubit>().userId.isNotEmpty)
                  Expanded(
                    child: SocialAction(
                      label: post.flag('bookmarked') ? 'Saved' : 'Save',
                      semanticLabel: post.flag('bookmarked')
                          ? 'Remove saved post'
                          : 'Save post',
                      icon: post.flag('bookmarked')
                          ? Icons.bookmark_rounded
                          : Icons.bookmark_border_rounded,
                      selected: post.flag('bookmarked'),
                      busy: c.read<PostEngagementCubit>().state.busy.contains('bookmark:${post.id}'),
                      onTap: bookmark,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class SocialAction extends StatelessWidget {
  const SocialAction({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
    this.selected = false,
    this.busy = false,
    this.semanticLabel,
  });
  final String label;
  final String? semanticLabel;
  final IconData icon;
  final VoidCallback onTap;
  final bool selected, busy;
  @override
  Widget build(BuildContext c) {
    final color = selected
        ? Theme.of(c).colorScheme.primary
        : Theme.of(c).colorScheme.onSurfaceVariant;
    final duration = MediaQuery.disableAnimationsOf(c)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return Semantics(
      button: true,
      label: semanticLabel ?? label,
      selected: selected,
      child: Material(
        color: selected ? color.withValues(alpha: .09) : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        animationDuration: duration,
        child: InkWell(
          onTap: busy ? null : onTap,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 2),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (busy)
                  SizedBox(
                    width: 17,
                    height: 17,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: color,
                    ),
                  )
                else
                  AnimatedSwitcher(
                    duration: duration,
                    transitionBuilder: (child, animation) =>
                        ScaleTransition(scale: animation, child: child),
                    child: Icon(
                      icon,
                      key: ValueKey(selected),
                      size: 18,
                      color: color,
                    ),
                  ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    style: TextStyle(
                      color: color,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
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

String relativePostTime(String value) {
  final date = DateTime.tryParse(value);
  if (date == null) return '';
  final elapsed = DateTime.now().difference(date);
  if (elapsed.inMinutes < 1) return 'Just now';
  if (elapsed.inHours < 1) return '${elapsed.inMinutes}m ago';
  if (elapsed.inDays < 1) return '${elapsed.inHours}h ago';
  if (elapsed.inDays < 7) return '${elapsed.inDays}d ago';
  return dateLabel(value);
}

class PostMediaGallery extends StatelessWidget {
  const PostMediaGallery({super.key, required this.urls});
  final List<String> urls;
  void open(BuildContext c, int index) {
    // The viewer is another route: it keeps the post's scope (POST-4B).
    final source = ProtectedMediaScope.maybeOf(c);
    Navigator.of(c).push(
      MaterialPageRoute<void>(
        builder: (_) {
          final viewer = _PhotoViewer(urls: urls, index: index);
          return source == null
              ? viewer
              : ProtectedMediaScope(source: source, child: viewer);
        },
      ),
    );
  }
  @override
  Widget build(BuildContext c) {
    if (urls.length == 1) {
      return InkWell(
        onTap: () => open(c, 0),
        child: AspectRatio(
          aspectRatio: 4 / 3,
          child: BrandImage(
            urls.first,
            height: double.infinity,
            width: double.infinity,
          ),
        ),
      );
    }
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      // Without explicit padding a scroll view pads itself with the screen's
      // safe-area insets; in Den (`extendBody`) that added the status bar and
      // the floating dock as blank space under the photos.
      padding: EdgeInsets.zero,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: 4,
        mainAxisSpacing: 4,
        childAspectRatio: 1.15,
      ),
      itemCount: urls.length.clamp(0, 4),
      itemBuilder: (d, index) => InkWell(
        onTap: () => open(c, index),
        child: Stack(
          fit: StackFit.expand,
          children: [
            BrandImage(urls[index], height: double.infinity),
            if (index == 3 && urls.length > 4)
              Container(
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(16),
                ),
                alignment: Alignment.center,
                child: Text(
                  '+${urls.length - 4}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 28,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PhotoViewer extends StatefulWidget {
  const _PhotoViewer({required this.urls, required this.index});
  final List<String> urls;
  final int index;
  @override
  State<_PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<_PhotoViewer> {
  late int index = widget.index;
  late final pages = PageController(initialPage: widget.index);
  @override
  void dispose() {
    pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(
      backgroundColor: Colors.black,
      foregroundColor: Colors.white,
      title: Text('${index + 1} / ${widget.urls.length}'),
    ),
    body: PageView.builder(
      controller: pages,
      itemCount: widget.urls.length,
      onPageChanged: (v) => setState(() => index = v),
      itemBuilder: (_, i) => InteractiveViewer(
        minScale: 1,
        maxScale: 4,
        child: Center(
          child: BrandImage(
            widget.urls[i],
            height: MediaQuery.sizeOf(c).height * .8,
            width: double.infinity,
            fit: BoxFit.contain,
          ),
        ),
      ),
    ),
  );
}

class PostEditor extends StatefulWidget {
  const PostEditor({
    super.key,
    this.id,
    this.initial,
    this.clanId,
    this.startPhotos = false,
    this.startAnonymous = false,
  });
  final String? id, clanId;
  final Json? initial;
  final bool startPhotos, startAnonymous;
  @override
  State<PostEditor> createState() => PostEditorState();
}

class PostEditorState extends State<PostEditor> {
  late final body = SocialTextController(
    text: widget.initial?['body']?.toString() ?? '',
  );
  late String visibility =
          widget.initial?['visibility']?.toString() ?? 'public',
      type = widget.initial?['type']?.toString() ?? 'general';
  late bool anonymous =
      widget.initial?['isAnonymous'] == true || widget.startAnonymous;
  /// POST-3: clan-only is offered for a new clan post, or when editing a clan's own post (not a share).
  bool get clanAudienceAvailable =>
      widget.clanId != null ||
      (widget.initial?['clanId'] != null && widget.initial?['sharedPostId'] == null);
  final photos = <String>[];
  /// POST-3: where each uploaded photo came from, to upload it again privately if the
  /// post becomes clan-only or private after a public upload (a public URL is never reused).
  final photoPaths = <String, String>{};
  // POST-2: the text as it was (an older, longer post keeps it unless edited),
  // and one request id per submission (a retried post is stored once).
  late final String initialBody = widget.initial?['body']?.toString() ?? '';
  final requestId = RequestIdSlot();
  bool uploading = false, saving = false, allowExit = false, prompting = false;
  String? error;
  double? uploadProgress;
  /// Photo being uploaded (1-based) and the batch size, for the progress label.
  int uploadIndex = 0, uploadTotal = 0;
  /// POST-4D: a video upload in progress can be canceled; a failed one retried.
  bool uploadingVideo = false;
  CancelToken? uploadCancel;
  String? failedVideo;
  /// Tests only: how a video is chosen (camera or library).
  @visibleForTesting
  static Future<String?> Function(ImageSource source) pickVideo = (source) async =>
      (await ImagePicker().pickVideo(source: source, maxDuration: postVideoMaxDuration))?.path;
  @visibleForTesting
  static Future<Duration?> Function(String path) videoDuration = localVideoDuration;
  @visibleForTesting
  static Future<int> Function(String path) videoSize = (path) => File(path).length();
  bool composerFocused = false;
  /// POST-4E (D-P18 a): drafts of new posts, on this device for this account only.
  String? draftId;
  List<PostDraft> drafts = const [];
  String get _account => context.read<AuthCubit>().userId;
  final bodyFocus = FocusNode();
  late final MentionCubit mentions;
  bool get changed =>
      body.text != (widget.initial?['body']?.toString() ?? '') ||
      photos.isNotEmpty ||
      anonymous != (widget.initial?['isAnonymous'] == true) ||
      visibility != (widget.initial?['visibility'] ?? 'public') ||
      type != (widget.initial?['type'] ?? 'general');
  @override
  void initState() {
    super.initState();
    mentions = MentionCubit(repository(context));
    body.addListener(_changed);
    if (widget.startPhotos) {
      WidgetsBinding.instance.addPostFrameCallback((_) => addPhotos());
    }
    if (widget.id == null) _loadDrafts();
  }

  Future<void> _loadDrafts() async {
    final list = await PostDrafts.shared.list(_account, clanId: widget.clanId);
    if (mounted) setState(() => drafts = list);
  }

  /// Keeps the text and choices on this device (never photos or video; nothing is
  /// uploaded or published), then leaves the editor.
  Future<void> saveDraft() async {
    if (saving || uploading || body.text.trim().isEmpty) return;
    final (result, _) = await PostDrafts.shared.save(
      _account,
      id: draftId,
      body: body.text,
      type: type,
      visibility: visibility,
      anonymous: anonymous,
      clanId: widget.clanId,
    );
    if (!mounted) return;
    if (result != DraftSave.saved) {
      setState(() => error = switch (result) {
        DraftSave.full => 'You have the most drafts you can keep. Delete one to save this.',
        DraftSave.empty => 'Write something to save a draft.',
        _ => 'This device couldn’t save your draft.',
      });
      return;
    }
    notice(context, photos.isEmpty ? 'Draft saved on this device.' : 'Draft saved on this device, without photos.');
    FocusScope.of(context).unfocus();
    setState(() => allowExit = true);
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) context.pop();
  }

  /// The drafts of this composer; continue one, or delete one explicitly.
  Future<void> openDrafts() async {
    if (saving || uploading) return;
    FocusScope.of(context).unfocus();
    final chosen = await showModalBottomSheet<PostDraft>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, update) => ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
          children: [
            const ListTile(
              title: Text('Your drafts'),
              subtitle: Text('Saved on this device only. Photos and videos aren’t kept in drafts.'),
            ),
            for (final d in drafts)
              ListTile(
                key: ValueKey('draft-${d.id}'),
                title: Text(d.body.trim(), maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text([
                  relativePostTime(d.updatedAt.toIso8601String()),
                  if (d.anonymous) 'Anonymous',
                  if (d.visibility != 'public') postVisibilityLabel(d.visibility),
                ].join(' · ')),
                onTap: () => Navigator.pop(sheet, d),
                trailing: IconButton(
                  tooltip: 'Delete draft',
                  icon: const Icon(Icons.delete_outline_rounded),
                  onPressed: () async {
                    if (!await PostDrafts.shared.delete(_account, d.id)) {
                      if (mounted) notice(context, 'This device couldn’t delete the draft. Try again.');
                      return;
                    }
                    await _loadDrafts();
                    if (d.id == draftId) draftId = null;
                    if (!sheet.mounted) return;
                    if (drafts.isEmpty) {
                      Navigator.pop(sheet);
                    } else {
                      update(() {});
                    }
                  },
                ),
              ),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    if (chosen.id != draftId && changed &&
        !await confirm(context, 'Replace what you wrote?', 'Your current post will be replaced by the draft.')) {
      return;
    }
    if (!mounted) return;
    setState(() {
      body.text = chosen.body;
      type = chosen.type;
      visibility = chosen.visibility == 'clan' && !clanAudienceAvailable ? 'public' : chosen.visibility;
      anonymous = chosen.anonymous;
      photos.clear();
      photoPaths.clear();
      draftId = chosen.id;
      error = null;
    });
  }

  void _changed() {
    if (!mounted) return;
    mentions.update(
      body.value.composing.isValid && !body.value.composing.isCollapsed
          ? null
          : activeMention(body.text, body.selection),
    );
    setState(() {});
  }

  void insertSocialMarker(String marker) {
    if (saving || uploading) return;
    final selection = body.selection;
    final start = selection.isValid ? selection.start : body.text.length;
    final end = selection.isValid ? selection.end : body.text.length;
    final prefix = start > 0 && !RegExp(r'\s').hasMatch(body.text[start - 1])
        ? ' '
        : '';
    final value = '$prefix$marker';
    body.value = TextEditingValue(
      text: body.text.replaceRange(start, end, value),
      selection: TextSelection.collapsed(offset: start + value.length),
    );
    bodyFocus.requestFocus();
  }

  void pickMention(Entity member) {
    final range = activeMention(body.text, body.selection);
    if (range == null || saving || uploading) return;
    final suffix =
        range.end < body.text.length &&
            RegExp(r'\s').hasMatch(body.text[range.end])
        ? ''
        : ' ';
    final replacement = '@${member.text('handle')}$suffix';
    body.value = TextEditingValue(
      text: body.text.replaceRange(range.start, range.end, replacement),
      selection: TextSelection.collapsed(
        offset: range.start + replacement.length + (suffix.isEmpty ? 1 : 0),
      ),
    );
    bodyFocus.requestFocus();
  }

  @override
  void dispose() {
    mentions.close();
    bodyFocus.dispose();
    body.dispose();
    super.dispose();
  }

  Future<void> addPhotos() async {
    if (uploading || saving) return;
    FocusScope.of(context).unfocus();
    try {
      final selected = await ImagePicker().pickMultiImage(
        maxWidth: 1800,
        imageQuality: 85,
        limit: 5,
      );
      if (!mounted || selected.isEmpty) return;
      if (photos.length + selected.length > 5) {
        throw const AppFailure('Choose up to five photos.');
      }
      setState(() {
        uploading = true;
        error = null;
        uploadIndex = 0;
        uploadTotal = selected.length;
      });
      final api = repository(context);
      for (final photo in selected) {
        setState(() {
          uploadIndex++;
          uploadProgress = null;
        });
        final result = await api.upload(
          photo.path,
          // POST-3: a clan-only or private post's photos are uploaded privately (never public).
          // ANON-MEDIA-1: an anonymous post's too.
          endpoint: postUploadEndpoint(visibility, anonymous: anonymous),
          progress: (sent, total) {
            if (mounted) {
              setState(() => uploadProgress = total > 0 ? sent / total : null);
            }
          },
        );
        if (!mounted) return;
        final url = result['url'] as String;
        photoPaths[url] = photo.path;
        setState(() => photos.add(url));
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) {
        setState(() {
          uploading = false;
          uploadProgress = null;
        });
      }
    }
  }

  bool get hasVideo => photos.any(isVideoMedia);

  /// POST-4D: record or choose one video, check it, and upload it privately
  /// (D-P4D-1: for every audience, public posts included).
  Future<void> addVideo() async {
    if (uploading || saving) return;
    FocusScope.of(context).unfocus();
    if (hasVideo || photos.length >= postMaxMedia) {
      setState(() => error = hasVideo
          ? 'A post can have one video.'
          : 'A post can have up to $postMaxMedia photos or videos.');
      return;
    }
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (s) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.videocam_outlined),
              title: const Text('Record a video'),
              subtitle: const Text('Up to 3 minutes'),
              onTap: () => Navigator.pop(s, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.video_library_outlined),
              title: const Text('Choose a video'),
              subtitle: const Text('MP4, MOV or WebM, up to 50 MB'),
              onTap: () => Navigator.pop(s, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (!mounted || source == null) return;
    String? path;
    try {
      path = await PostEditorState.pickVideo(source);
    } catch (e) {
      if (mounted) setState(() => error = 'Could not open the camera or library.');
      return;
    }
    if (!mounted || path == null) return;
    await uploadVideo(path);
  }

  Future<void> uploadVideo(String path) async {
    if (uploading || saving) return;
    setState(() {
      error = null;
      failedVideo = null;
    });
    int bytes;
    try {
      bytes = await PostEditorState.videoSize(path);
    } catch (_) {
      bytes = 0;
    }
    final duration = await PostEditorState.videoDuration(path);
    final problem = postVideoProblem(path: path, bytes: bytes, duration: duration);
    if (!mounted) return;
    if (problem != null) {
      setState(() => error = problem);
      return;
    }
    final cancel = CancelToken();
    setState(() {
      uploading = true;
      uploadingVideo = true;
      uploadCancel = cancel;
      uploadIndex = 1;
      uploadTotal = 1;
      uploadProgress = null;
    });
    try {
      final result = await repository(context).upload(
        path,
        // D-P4D-1: every post video is uploaded privately, whatever the audience
        // (public posts play it by link too); no public copy is ever made.
        endpoint: postVideoUploadEndpoint,
        cancel: cancel,
        progress: (sent, total) {
          if (mounted) setState(() => uploadProgress = total > 0 ? sent / total : null);
        },
      );
      if (!mounted) return;
      final url = result['url'] as String;
      photoPaths[url] = path;
      setState(() => photos.add(url));
    } catch (e) {
      if (!mounted) return;
      final canceled = cancel.isCancelled || (e is AppFailure && e.code == 'CANCELED');
      setState(() {
        error = canceled ? null : e.toString();
        failedVideo = canceled ? null : path;
      });
      if (canceled) notice(context, 'Video upload canceled.');
    } finally {
      if (mounted) {
        setState(() {
          uploading = false;
          uploadingVideo = false;
          uploadCancel = null;
          uploadProgress = null;
        });
      }
    }
  }

  Future<bool> canLeave() async {
    if (allowExit || !changed && !saving && !uploading) return true;
    if (prompting || saving || uploading) return false;
    prompting = true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Leave this post?'),
        content: const Text('Your unfinished post will be discarded.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('Keep writing'),
          ),
          TextButton(
            style: TwonButtonStyles.dangerText(Theme.of(d).colorScheme),
            onPressed: () => Navigator.pop(d, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    prompting = false;
    if (discard != true || !mounted) return false;
    setState(() => allowExit = true);
    await WidgetsBinding.instance.endOfFrame;
    return mounted;
  }

  Future<void> exit() async {
    if (await canLeave() && mounted) context.pop();
  }

  Future<void> publish() async {
    if (saving || uploading || body.text.trim().isEmpty) return;
    final text = body.text.trim();
    final textChanged = widget.id == null || text != initialBody;
    final limit = textChanged ? postLimitError(text) : null;
    if (limit != null) {
      setState(() => error = limit);
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      if (widget.id == null && (visibility != 'public' || anonymous)) {
        for (var i = 0; i < photos.length; i++) {
          final path = photoPaths[photos[i]];
          if (isPrivatePostUpload(photos[i]) || path == null) continue;
          final again = await repository(context).upload(path, endpoint: postUploadEndpoint(visibility, anonymous: anonymous));
          if (!mounted) return;
          photos[i] = again['url'] as String;
          photoPaths[photos[i]] = path;
        }
      }
      final payload = <String, dynamic>{
        if (textChanged) 'body': text,
        'type': type,
        'visibility': visibility,
        'isAnonymous': anonymous,
        if (widget.id == null) ...{
          'media': photos,
          if (widget.clanId != null) 'clanId': widget.clanId,
        },
      };
      await repository(context).request(
        widget.id == null ? 'posts' : 'posts/${widget.id}',
        method: widget.id == null ? 'POST' : 'PATCH',
        body: {
          ...payload,
          if (widget.id == null) 'clientRequestId': requestId.idFor(payload),
        },
      );
      requestId.clear();
      // POST-4E: a published draft is done (removed only after the server confirmed the post).
      if (widget.id == null && draftId != null) await PostDrafts.shared.delete(_account, draftId!);
      if (!mounted) return;
      FocusScope.of(context).unfocus();
      setState(() => allowExit = true);
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) context.pop(true);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> choosePostType() async {
    if (saving || uploading) return;
    FocusScope.of(context).unfocus();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final selected = await showDialog<String>(
      context: context,
      barrierLabel: 'Close post types',
      barrierColor: Colors.black.withValues(alpha: .3),
      animationStyle: AnimationStyle(
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 180),
        reverseDuration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 140),
      ),
      builder: (dialog) => BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Dialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 24,
            vertical: 24,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 12),
                      child: Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Post type',
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Close post types',
                            onPressed: () => Navigator.pop(dialog),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final value in postTypes)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: ListTile(
                          key: ValueKey('post-type-$value'),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                          selected: type == value,
                          selectedTileColor: Theme.of(
                            dialog,
                          ).colorScheme.primary.withValues(alpha: .12),
                          leading: Icon(postTypeIcon(value)),
                          title: Text(postTypeLabel(value)),
                          trailing: type == value
                              ? const Icon(Icons.check_rounded, size: 20)
                              : null,
                          onTap: () => Navigator.pop(dialog, value),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (selected != null && mounted) {
      HapticFeedback.selectionClick();
      setState(() => type = selected);
    }
  }

  @override
  Widget build(BuildContext c) {
    final user = c.watch<AuthCubit>().state.user ?? {};
    final scheme = Theme.of(c).colorScheme;
    // Match the web login's nepal-auth-field outline in each theme.
    final dark = Theme.of(c).brightness == Brightness.dark;
    final authOutline = Color(dark ? 0xFF465572 : 0xFFA0AEC3);
    final authFieldFill = Color(dark ? 0xFF111D36 : 0xFFFFFFFF);
    final composerPhotos = widget.id == null
        ? photos
        : (widget.initial?['media'] as List? ?? [])
              .whereType<String>()
              .toList();
    return PopScope(
      canPop: allowExit || !changed && !saving && !uploading,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) exit();
      },
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 20, 6),
            child: Row(
              children: [
                BackButton(onPressed: saving || uploading ? null : exit),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    widget.id == null ? 'New post' : 'Edit post',
                    style: Theme.of(c).textTheme.titleLarge,
                  ),
                ),
                if (widget.id == null && drafts.isNotEmpty)
                  IconButton(
                    key: const Key('post-drafts'),
                    tooltip: 'Drafts (${drafts.length})',
                    onPressed: saving || uploading ? null : openDrafts,
                    icon: Badge(
                      label: Text('${drafts.length}'),
                      child: const Icon(Icons.drafts_outlined),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    key: const ValueKey('post-profile-card'),
                    width: double.infinity,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(24),
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          scheme.surface,
                          Color.alphaBlend(
                            scheme.primary.withValues(alpha: .045),
                            scheme.surface,
                          ),
                        ],
                      ),
                      border: Border.all(color: authOutline),
                    ),
                    child: CustomPaint(
                      painter: ProfileCometPattern(
                        color: scheme.onSurfaceVariant.withValues(
                          alpha: Theme.of(c).brightness == Brightness.dark
                              ? .15
                              : .13,
                        ),
                        accent: const Color(0xFFEF646E).withValues(alpha: .38),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(3),
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: scheme.primary.withValues(
                                        alpha: .65,
                                      ),
                                      width: 1.5,
                                    ),
                                  ),
                                  child: anonymous
                                      ? const AnonymousWolfAvatar(radius: 23)
                                      : MemberAvatar(user, radius: 23),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    anonymous
                                        ? 'Anonymous Wolf'
                                        : '${user['fullName'] ?? 'Pack member'}',
                                    style: Theme.of(c).textTheme.titleMedium
                                        ?.copyWith(
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: -.25,
                                        ),
                                  ),
                                ),
                                if (!anonymous &&
                                    user['isIdentityVerified'] == true)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 8),
                                    child: Tooltip(
                                      message: 'Identity verified',
                                      child: Icon(
                                        Icons.verified_rounded,
                                        size: 20,
                                        color: scheme.primary,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            Row(
                              children: [
                                PopupMenuButton<String>(
                                  tooltip:
                                      'Visibility: ${postVisibilityLabel(visibility)}',
                                  enabled: !saving && !uploading,
                                  initialValue: visibility,
                                  style: IconButton.styleFrom(
                                    minimumSize: const Size(48, 48),
                                    backgroundColor: scheme.surfaceContainer
                                        .withValues(alpha: .7),
                                    foregroundColor: scheme.onSurfaceVariant,
                                    side: BorderSide(
                                      color: scheme.outlineVariant.withValues(
                                        alpha: .65,
                                      ),
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                  icon: Icon(
                                    visibility == 'public'
                                        ? Icons.public_rounded
                                        : visibility == 'clan'
                                        ? Icons.groups_outlined
                                        : Icons.lock_outline_rounded,
                                    size: 21,
                                  ),
                                  onSelected: (v) {
                                    HapticFeedback.selectionClick();
                                    setState(() => visibility = v);
                                  },
                                  itemBuilder: (_) => [
                                    for (final value in [
                                      'public',
                                      // POST-3: a clan's post can be for its members only.
                                      if (clanAudienceAvailable) 'clan',
                                      'private',
                                    ])
                                      PopupMenuItem(
                                        value: value,
                                        child: Row(
                                          children: [
                                            Icon(
                                              value == 'public'
                                                  ? Icons.public_rounded
                                                  : value == 'clan'
                                                  ? Icons.groups_outlined
                                                  : Icons.lock_outline_rounded,
                                              size: 20,
                                            ),
                                            const SizedBox(width: 12),
                                            Text(postVisibilityLabel(value)),
                                            const Spacer(),
                                            if (visibility == value)
                                              const Icon(
                                                Icons.check_rounded,
                                                size: 18,
                                              ),
                                          ],
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: OutlinedButton(
                                    key: const ValueKey('choose-post-type'),
                                    onPressed: saving || uploading
                                        ? null
                                        : choosePostType,
                                    style: OutlinedButton.styleFrom(
                                      backgroundColor: authFieldFill,
                                      foregroundColor: scheme.onSurface,
                                      side: BorderSide(color: authOutline),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 12,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        AnimatedSwitcher(
                                          duration:
                                              MediaQuery.disableAnimationsOf(c)
                                              ? Duration.zero
                                              : const Duration(
                                                  milliseconds: 160,
                                                ),
                                          child: Icon(
                                            postTypeIcon(type),
                                            key: ValueKey(type),
                                            size: 20,
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            postTypeLabel(type),
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        const Icon(
                                          Icons.keyboard_arrow_down_rounded,
                                          size: 20,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Focus(
                    onFocusChange: (focused) {
                      if (!focused) mentions.update(null);
                      setState(() => composerFocused = focused);
                    },
                    child: AnimatedContainer(
                      key: const ValueKey('status-composer'),
                      duration: MediaQuery.disableAnimationsOf(c)
                          ? Duration.zero
                          : const Duration(milliseconds: 160),
                      decoration: BoxDecoration(
                        color: scheme.surface.withValues(alpha: .55),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: composerFocused
                              ? scheme.primary.withValues(alpha: .65)
                              : scheme.outlineVariant.withValues(alpha: .55),
                          width: 1.3,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: body,
                            focusNode: bodyFocus,
                            autofocus: !widget.startPhotos,
                            enabled: !saving,
                            minLines: composerPhotos.isEmpty ? 5 : 3,
                            maxLines: null,
                            // POST-2: counted, never cut; over 5,000 is refused on send.
                            maxLength: postTextMax,
                            maxLengthEnforcement: MaxLengthEnforcement.none,
                            textCapitalization: TextCapitalization.sentences,
                            style: const TextStyle(fontSize: 20, height: 1.5),
                            decoration: InputDecoration(
                              hintText: anonymous ? 'Speak freely, ghost wolf…' : 'What’s on your mind?',
                              counterText: body.text.length >= postTextMax - 500
                                  ? '${body.text.length}/$postTextMax'
                                  : '',
                              filled: false,
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              disabledBorder: InputBorder.none,
                              contentPadding: const EdgeInsets.all(20),
                              hintStyle: TextStyle(
                                color: scheme.onSurfaceVariant.withValues(
                                  alpha: .65,
                                ),
                                fontSize: 22,
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                IconButton(
                                  tooltip: 'Add hashtag',
                                  onPressed: saving || uploading
                                      ? null
                                      : () => insertSocialMarker('#'),
                                  icon: const Icon(Icons.tag_rounded, size: 21),
                                ),
                                IconButton(
                                  tooltip: 'Mention a member',
                                  onPressed: saving || uploading
                                      ? null
                                      : () => insertSocialMarker('@'),
                                  icon: const Icon(
                                    Icons.alternate_email_rounded,
                                    size: 21,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          MentionSuggestions(
                            cubit: mentions,
                            onPick: pickMention,
                          ),
                          if (composerPhotos.isNotEmpty)
                            ComposerPhotoStrip(
                              urls: composerPhotos,
                              localFiles: widget.id == null ? photoPaths : const {},
                              busy: uploading || saving,
                              onRemove: widget.id == null
                                  ? (index) =>
                                        setState(() => photos.removeAt(index))
                                  : null,
                            ),
                          if (uploading)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                              child: Column(
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(3),
                                    child: LinearProgressIndicator(
                                      value: uploadProgress,
                                      minHeight: 5,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      uploadingVideo
                                          ? 'Uploading your video…'
                                          : uploadTotal > 1
                                          ? 'Uploading photo $uploadIndex of $uploadTotal…'
                                          : 'Uploading your photo…',
                                      style: TextStyle(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                  if (uploadCancel != null)
                                    TextButton(
                                      key: const ValueKey('cancel-video-upload'),
                                      onPressed: () => uploadCancel?.cancel(),
                                      child: const Text('Cancel upload'),
                                    ),
                                ],
                              ),
                            ),
                          if (failedVideo != null && !uploading)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                              child: OutlinedButton.icon(
                                key: const ValueKey('retry-video-upload'),
                                onPressed: saving ? null : () => uploadVideo(failedVideo!),
                                icon: const Icon(Icons.refresh_rounded),
                                label: const Text('Try the video upload again'),
                              ),
                            ),
                          if (widget.id != null && composerPhotos.isNotEmpty)
                            const Padding(
                              padding: EdgeInsets.fromLTRB(20, 0, 20, 16),
                              child: Text(
                                'Existing media stays with your post.',
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Material(
                    color: scheme.surface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                      side: BorderSide(
                        color: scheme.outlineVariant.withValues(alpha: .55),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        if (widget.id == null)
                          ListTile(
                            leading: const Icon(
                              Icons.photo_library_outlined,
                              color: TwonPalette.moonBlue,
                            ),
                            title: const Text('Add photos'),
                            subtitle: Text(
                              composerPhotos.isEmpty
                                  ? 'Up to 5 photos'
                                  : '${composerPhotos.length} of 5 added',
                            ),
                            trailing: const Icon(Icons.add_rounded),
                            onTap: uploading || saving ? null : addPhotos,
                          ),
                        if (widget.id == null)
                          Divider(
                            height: 1,
                            indent: 16,
                            endIndent: 16,
                            color: scheme.outlineVariant.withValues(alpha: .45),
                          ),
                        if (widget.id == null)
                          ListTile(
                            key: const ValueKey('composer-add-video'),
                            leading: const Icon(
                              Icons.videocam_outlined,
                              color: TwonPalette.moonBlue,
                            ),
                            title: const Text('Add a video'),
                            subtitle: Text(
                              hasVideo
                                  ? 'Video added'
                                  : 'Record or choose one, up to 3 minutes',
                            ),
                            trailing: const Icon(Icons.add_rounded),
                            onTap: uploading || saving || hasVideo ? null : addVideo,
                          ),
                        if (widget.id == null)
                          Divider(
                            height: 1,
                            indent: 16,
                            endIndent: 16,
                            color: scheme.outlineVariant.withValues(alpha: .45),
                          ),
                        SwitchListTile.adaptive(
                          secondary: Icon(
                            Icons.masks_outlined,
                            color: anonymous
                                ? scheme.primary
                                : TwonPalette.moonBlue,
                          ),
                          title: Text(anonymous ? 'Incognito Mode' : 'Public Identity'),
                          subtitle: Text(anonymous ? 'Posting as Anonymous Wolf' : 'Post with your name and profile photo'),
                          value: anonymous,
                          onChanged: saving
                              ? null
                              : (v) => setState(() => anonymous = v),
                        ),
                      ],
                    ),
                  ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Text(
                        error!,
                        style: TextStyle(color: scheme.error),
                      ),
                    ),
                ],
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                child: FilledButton(
                  onPressed: saving || uploading || body.text.trim().isEmpty
                      ? null
                      : publish,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (saving) ...[
                        SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Flexible(
                        child: Text(
                          saving
                              ? 'Sharing…'
                              : widget.id == null
                              ? 'Share with the pack'
                              : 'Save changes',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
                  if (widget.id == null && _account.isNotEmpty)
                    TextButton(
                      key: const Key('save-draft'),
                      onPressed: saving || uploading || body.text.trim().isEmpty ? null : saveDraft,
                      child: Text(draftId == null ? 'Save as draft' : 'Update draft'),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class PostDetailPage extends StatelessWidget {
  const PostDetailPage(this.id, {super.key});
  final String id;
  @override
  Widget build(BuildContext c) => Column(
    children: [
      Expanded(
        flex: 3,
        child: DetailView(
          path: 'posts/$id',
          builder: (d, p, r) => PostCard(post: p, refresh: r),
        ),
      ),
      Expanded(flex: 4, child: CommentsPane(id)),
    ],
  );
}

class CommentsPane extends StatefulWidget {
  const CommentsPane(this.id, {super.key, this.scrollController, this.visibility, this.anonymous = false});
  final String id;
  final ScrollController? scrollController;
  /// POST-3: the post's audience; unknown → pictures are uploaded privately (safe either way).
  final String? visibility;
  /// ANON-MEDIA-1: pictures on an anonymous post are uploaded privately too.
  final bool anonymous;

  /// Where a comment picture is uploaded (POST-3: unknown audience → privately).
  String get pictureEndpoint =>
      postUploadEndpoint(visibility ?? 'unknown', anonymous: anonymous);
  @override
  State<CommentsPane> createState() => _CommentsPaneState();
}

class _CommentsPaneState extends State<CommentsPane> {
  late final CommentsCubit commentsCubit;
  List<Entity> get _comments => commentsCubit.state.items;
  bool get _loading => commentsCubit.state.loading;
  String? get _error => commentsCubit.state.error;

  String? replyToCommentId;
  String? replyToCommentAuthor;
  final controller = TextEditingController();
  final mutation = MutationCubit();
  final composerFocus = FocusNode();
  final expandedReplies = <String>{};
  String? attachmentUrl;
  bool uploadingAttachment = false;
  final attachmentMenu = MenuController();
  bool attachmentMenuOpen = false;
  late final MentionCubit _mentionCubit;

  @override
  void initState() {
    super.initState();
    commentsCubit = CommentsCubit(repository(context), widget.id, context.read<PostEngagementCubit>());
    _mentionCubit = MentionCubit(repository(context));
    controller.addListener(_onTextChanged);
    composerFocus.addListener(_updateComposerFocus);
    _loadComments();
  }

  void _onTextChanged() {
    final range = activeMention(controller.text, controller.selection);
    _mentionCubit.update(range);
  }

  void _updateComposerFocus() {
    if (mounted) setState(() {});
  }

  Future<void> _loadComments() => commentsCubit.load();

  String _threadId(Entity comment) {
    // POST-4C: the server names the thread (a reply's parent may not be loaded).
    final named = comment.text('threadId');
    if (named.isNotEmpty && _comments.any((c) => c.id == named)) return named;
    final byId = {for (final c in _comments) c.id: c};
    final seen = <String>{comment.id};
    var current = comment;
    while (true) {
      final parent = byId[current.text('parentCommentId')];
      if (parent == null || !seen.add(parent.id)) return current.id;
      current = parent;
    }
  }

  Future<void> _likeComment(Entity row) async {
    try {
      await commentsCubit.toggleLike(row, context.read<AuthCubit>().userId);
    } catch (error) {
      if (mounted) notice(context, error.toString());
    }
  }

  Future<void> sendComment() async {
    if (uploadingAttachment || mutation.state.busy || commentsCubit.state.busy ||
        (controller.text.trim().isEmpty && attachmentUrl == null)) return;
    final parent = replyToCommentId;
    final root = parent == null ? null : _comments.where((r) => r.id == parent).firstOrNull;
    await mutation.run(() => commentsCubit.send({
      'text': controller.text.trim(),
      if (attachmentUrl != null) 'attachmentUrl': attachmentUrl,
      if (parent != null) 'parentCommentId': parent,
    }));
    if (!mounted) return;
    if (mutation.state.success) {
      controller.clear();
      setState(() {
        if (root != null) expandedReplies.add(_threadId(root));
        replyToCommentId = null;
        replyToCommentAuthor = null;
        attachmentUrl = null;
      });
    } else {
      notice(context, mutation.state.error ?? 'Could not send comment.');
    }
  }

  Future<void> commentAction(
    BuildContext c,
    Entity row,
    String action,
  ) async {
    if (action == 'edit') {
      await showModalBottomSheet<void>(
        context: c,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (sheet) => Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(sheet).bottom,
          ),
          child: SizedBox(
            height: 400,
            child: FeatureForm(
              title: 'Edit reply',
              fields: [
                FieldSpec(
                  'text',
                  'Reply',
                  initial: row.text('text'),
                  required: row.text('attachmentUrl').isEmpty,
                  kind: FieldKind.multiline,
                  maxLength: 2000,
                ),
              ],
              submit: (v) => commentsCubit.edit(row.id, v),
              onSuccess: (_) {
                Navigator.pop(sheet);
              },
            ),
          ),
        ),
      );
    } else {
      if (!await confirm(c, 'Delete comment', 'Remove this reply?') ||
          !c.mounted) {
        return;
      }
      try {
        await commentsCubit.remove(row.id);
      } catch (error) {
        if (c.mounted) notice(c, error.toString());
      }
    }
  }

  Future<void> pickCommentGif() async {
    if (uploadingAttachment || mutation.state.busy) return;
    composerFocus.unfocus();
    final url = await showModalBottomSheet<String>(
      context: context,
      useRootNavigator: true,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (sheet) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
        child: SizedBox(height: MediaQuery.sizeOf(sheet).height * .65, child: const CommentGifPicker()),
      ),
    );
    if (!mounted || url == null) return;
    setState(() => attachmentUrl = url);
  }

  Future<void> pickCommentPicture() async {
    if (uploadingAttachment || mutation.state.busy) return;
    setState(() => uploadingAttachment = true);
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['jpg', 'jpeg', 'png', 'webp', 'gif'],
      );
      if (files.isEmpty || files.first.path == null || !mounted) return;
      final path = files.first.path!;
      if (await File(path).length() > 10 * 1024 * 1024) {
        throw const AppFailure('Choose a picture or GIF under 10 MB.');
      }
      if (!mounted) return;
      final uploaded = await repository(context).upload(path, endpoint: widget.pictureEndpoint);
      if (mounted) setState(() => attachmentUrl = uploaded['url'] as String);
    } catch (error) {
      if (mounted) notice(context, error.toString());
    } finally {
      if (mounted) setState(() => uploadingAttachment = false);
    }
  }

  @override
  void dispose() {
    controller.removeListener(_onTextChanged);
    controller.dispose();
    composerFocus.removeListener(_updateComposerFocus);
    composerFocus.dispose();
    commentsCubit.close();
    _mentionCubit.close();
    mutation.close();
    super.dispose();
  }

  void _beginReply(Entity row) {
    if (mutation.state.busy) return;
    setState(() {
      replyToCommentId = row.id;
      replyToCommentAuthor = row.object('authorId')['fullName']?.toString() ?? 'Pack member';
    });
    composerFocus.requestFocus();
  }

  Widget _commentRow(BuildContext c, Entity row, int depth) {
    final me = c.read<AuthCubit>().userId;
    final author = row.object('authorId');
    final own = entityId(row.data['authorId']) == me;
    final liked = row.strings('likes').contains(me);
    final muted = Theme.of(c).colorScheme.onSurfaceVariant;
    return Padding(
      padding: EdgeInsets.only(left: depth == 0 ? 0 : 36, bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MemberAvatar(author, radius: 16),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(author['fullName']?.toString() ?? 'Pack member',
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    // POST-1: the anonymous author of an anonymous post (no name, no profile).
                    if (author['isPostAuthor'] == true)
                      Text('Author', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Theme.of(c).colorScheme.primary)),
                    Text(relativePostTime(row.text('createdAt')),
                      style: TextStyle(fontSize: 12, color: muted)),
                  ],
                ),
                if (row.text('text').isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: SocialPostText(text: row.text('text'), mentions: row.rows('mentionDisplay')),
                  ),
                // POST-2: only the comment's author receives this mark.
                if (row.object('removedByModeration').isNotEmpty)
                  RemovedNotice(row.object('removedByModeration'), kind: 'comment'),
                if (row.text('attachmentUrl').isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: ProtectedMediaScope(
                      // POST-4B: a private picture renews its link (POST-4C: from that comment alone).
                      source: ProtectedMediaSource.comment(widget.id, row.id),
                      child: GestureDetector(
                      onTap: () => showDialog<void>(
                        context: c,
                        builder: (dialog) => Dialog(
                          child: ProtectedMediaScope(
                            source: ProtectedMediaSource.comment(widget.id, row.id),
                            child: Stack(children: [
                            InteractiveViewer(child: BrandImage(row.text('attachmentUrl'), height: 320, fit: BoxFit.contain)),
                            Positioned(right: 4, top: 4, child: IconButton(
                              tooltip: 'Close picture', onPressed: () => Navigator.pop(dialog), icon: const Icon(Icons.close))),
                          ]),
                          ),
                        ),
                      ),
                      child: BrandImage(row.text('attachmentUrl'), height: 150, fit: BoxFit.contain),
                    ),
                    ),
                  ),
                Row(children: [
                  TextButton(
                    style: TextButton.styleFrom(foregroundColor: muted, padding: EdgeInsets.zero),
                    onPressed: mutation.state.busy ? null : () => _beginReply(row),
                    child: const Text('Reply', style: TextStyle(fontSize: 12)),
                  ),
                  if (own) PopupMenuButton<String>(
                    tooltip: 'Comment options',
                    enabled: !commentsCubit.state.busy,
                    icon: Icon(Icons.more_horiz, size: 18, color: muted),
                    onSelected: (action) => commentAction(c, row, action),
                    itemBuilder: (_) => [
                      // A removed comment cannot be edited (it may be appealed).
                      if (row.object('removedByModeration').isEmpty) const PopupMenuItem(value: 'edit', child: Text('Edit')),
                      const PopupMenuItem(value: 'delete', child: Text('Delete')),
                    ],
                  ),
                  // POST-2 (POST-09): other members can report a comment.
                  if (!own && me.isNotEmpty) PopupMenuButton<String>(
                    tooltip: 'Report comment',
                    icon: Icon(Icons.more_horiz, size: 18, color: muted),
                    onSelected: (_) => showReport(c, 'comment', row.id, postId: commentsCubit.postId),
                    itemBuilder: (_) => const [PopupMenuItem(value: 'report', child: Text('Report'))],
                  ),
                ]),
              ],
            ),
          ),
          Column(children: [
            IconButton(
              tooltip: liked ? 'Unlike comment' : 'Like comment',
              onPressed: commentsCubit.state.busy ? null : () => _likeComment(row),
              icon: Icon(liked ? Icons.favorite : Icons.favorite_border, size: 18,
                color: liked ? Theme.of(c).colorScheme.primary : muted),
            ),
            if (row.number('likeCount') > 0)
              Text('${row.number('likeCount')}', style: TextStyle(fontSize: 12, color: muted)),
          ]),
        ],
      ),
    );
  }

  List<Widget> _threadWidgets(BuildContext c, Entity root) {
    final replies = _comments.where((row) => row.id != root.id && _threadId(row) == root.id).toList();
    final expanded = expandedReplies.contains(root.id);
    // POST-4C: the server's reply count (not every reply is loaded).
    final info = commentsCubit.state.threads[root.id];
    final total = (info?.replyCount ?? 0) > replies.length ? info!.replyCount : replies.length;
    final more = info?.repliesCursor != null;
    final loadingMore = commentsCubit.state.loadingMore.contains('replies:${root.id}');
    final failed = commentsCubit.state.moreError == 'replies:${root.id}';
    final style = TextStyle(fontSize: 12, color: Theme.of(c).colorScheme.onSurfaceVariant);
    return [
      _commentRow(c, root, 0),
      for (final row in expanded ? replies : replies.take(1)) _commentRow(c, row, 1),
      if (total > 1)
        Padding(
          padding: const EdgeInsets.only(left: 46, bottom: 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () {
                if (!expanded && more) commentsCubit.loadReplies(root.id);
                setState(() {
                  if (expanded) { expandedReplies.remove(root.id); } else { expandedReplies.add(root.id); }
                });
              },
              child: Text(expanded ? 'Show fewer replies' : 'Show all replies ($total)', style: style),
            ),
          ),
        ),
      if (expanded && more)
        Padding(
          padding: const EdgeInsets.only(left: 46, bottom: 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: loadingMore
                ? const Padding(padding: EdgeInsets.all(8), child: SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)))
                : TextButton(
                    onPressed: () => commentsCubit.loadReplies(root.id),
                    child: Text(failed ? 'Could not load replies. Try again' : 'Load more replies (${total - replies.length})', style: style),
                  ),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext c) => BlocBuilder<CommentsCubit, CommentsState>(
    bloc: commentsCubit,
    builder: (c, state) => Column(
    children: [
      Expanded(
          child: ListView(
            controller: widget.scrollController,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(16),
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              if (_loading && _comments.isEmpty)
                const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
              if (_error != null) ErrorPanel(_error!, retry: () => _loadComments()),
              if (!_loading && _error == null && _comments.isEmpty)
                const Padding(padding: EdgeInsets.all(24), child: Text('Be the first to comment.', textAlign: TextAlign.center)),
              // POST-4C: the newest threads load first; earlier ones on request.
              if (state.nextCursor != null && _comments.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: state.loadingMore.contains('threads')
                      ? const Padding(padding: EdgeInsets.all(8), child: SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)))
                      : TextButton(
                          onPressed: commentsCubit.loadEarlier,
                          child: Text(
                            state.moreError == 'threads' ? 'Could not load earlier comments. Try again' : 'Load earlier comments',
                            style: TextStyle(fontSize: 12, color: Theme.of(c).colorScheme.onSurfaceVariant),
                          ),
                        ),
                ),
              for (final root in _comments.where((row) => _threadId(row) == row.id))
                ..._threadWidgets(c, root),
            ],
          ),
      ),
      if (replyToCommentId != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
          child: Container(
            padding: const EdgeInsets.only(
              left: 12,
              right: 4,
              top: 4,
              bottom: 4,
            ),
            decoration: BoxDecoration(
              color: Theme.of(
                c,
              ).colorScheme.primaryContainer.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: Theme.of(c).colorScheme.primary.withValues(alpha: 0.2),
                width: 1,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.reply_rounded,
                  size: 16,
                  color: Theme.of(c).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Replying to $replyToCommentAuthor',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(c).colorScheme.onSurface,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: 'Cancel reply',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  iconSize: 16,
                  color: Theme.of(c).colorScheme.onSurfaceVariant,
                  onPressed: () => setState(() {
                    replyToCommentId = null;
                    replyToCommentAuthor = null;
                  }),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
        ),
      MentionSuggestions(
        cubit: _mentionCubit,
        onPick: (member) {
          final range = activeMention(
            controller.text,
            controller.selection,
          );
          if (range == null) return;
          final suffix = range.end < controller.text.length &&
                  RegExp(r'\s')
                      .hasMatch(controller.text[range.end])
              ? ''
              : ' ';
          final replacement = '@${member.text('handle')}$suffix';
          final newText = controller.text.replaceRange(
            range.start,
            range.end,
            replacement,
          );
          controller.value = TextEditingValue(
            text: newText,
            selection: TextSelection.collapsed(
              offset: range.start +
                  replacement.length +
                  (suffix.isEmpty ? 1 : 0),
            ),
          );
          composerFocus.requestFocus();
        },
      ),
      BlocProvider.value(
        value: mutation,
        child: BlocBuilder<MutationCubit, MutationState>(
          builder: (d, s) => SafeArea(
            top: false,
            child: Container(
              margin: const EdgeInsets.fromLTRB(12, 4, 12, 10),
              decoration: BoxDecoration(
                color: Theme.of(c).colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(26),
                border: Border.all(
                  color: composerFocus.hasFocus
                      ? Theme.of(c).colorScheme.primary.withValues(alpha: 0.7)
                      : Theme.of(
                          c,
                        ).colorScheme.outlineVariant.withValues(alpha: 0.5),
                  width: composerFocus.hasFocus ? 1.5 : 1,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: composerFocus.hasFocus ? 0.04 : 0.02,
                    ),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (attachmentUrl != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(14),
                              child: Container(
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: Theme.of(c)
                                        .colorScheme
                                        .outlineVariant
                                        .withValues(alpha: 0.6),
                                  ),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: BrandImage(
                                  attachmentUrl!,
                                  width: 72,
                                  height: 52,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ),
                            Positioned(
                              top: -6,
                              right: -6,
                              child: Material(
                                color: Colors.black.withValues(alpha: 0.75),
                                shape: const CircleBorder(),
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: s.busy
                                      ? null
                                      : () => setState(
                                            () => attachmentUrl = null,
                                          ),
                                  child: const Tooltip(
                                    message: 'Remove attachment',
                                    child: Padding(
                                      padding: EdgeInsets.all(4),
                                      child: Icon(
                                        Icons.close_rounded,
                                        size: 14,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 3,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        TextFieldTapRegion(
                          child: MenuAnchor(
                            controller: attachmentMenu,
                            onOpen: () { if (mounted) setState(() => attachmentMenuOpen = true); },
                            onClose: () { if (mounted) setState(() => attachmentMenuOpen = false); },
                            style: MenuStyle(
                              shape: WidgetStatePropertyAll(RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              )),
                            ),
                            menuChildren: [
                              MenuItemButton(
                                leadingIcon: const Icon(Icons.image_outlined, size: 20),
                                onPressed: s.busy || uploadingAttachment ? null : pickCommentPicture,
                                child: const Text('Picture'),
                              ),
                              MenuItemButton(
                                leadingIcon: const Icon(Icons.gif_box_outlined, size: 20),
                                onPressed: s.busy || uploadingAttachment ? null : pickCommentGif,
                                child: const Text('GIF'),
                              ),
                            ],
                            builder: (context, menu, child) => IconButton(
                              tooltip: attachmentMenuOpen ? 'Close attachments' : 'Add picture or GIF',
                              onPressed: s.busy || uploadingAttachment ? null : () {
                                if (menu.isOpen) { menu.close(); } else { menu.open(); }
                              },
                              color: attachmentMenuOpen
                                  ? Theme.of(c).colorScheme.primary
                                  : Theme.of(c).colorScheme.onSurfaceVariant,
                              icon: uploadingAttachment
                                  ? const SizedBox(width: 18, height: 18,
                                      child: CircularProgressIndicator(strokeWidth: 2))
                                  : AnimatedRotation(
                                      turns: attachmentMenuOpen ? .125 : 0,
                                      duration: MediaQuery.disableAnimationsOf(c)
                                          ? Duration.zero : const Duration(milliseconds: 200),
                                      curve: Curves.easeOutCubic,
                                      child: const Icon(Icons.add_rounded, size: 24),
                                    ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: TextField(
                            controller: controller,
                            focusNode: composerFocus,
                            enabled: !s.busy,
                            onTapOutside: (_) => composerFocus.unfocus(),
                            minLines: 1,
                            maxLines: 4,
                            maxLength: 2000,
                            style: const TextStyle(fontSize: 14, height: 1.3),
                            decoration: InputDecoration(
                              hintText: replyToCommentId != null
                                  ? 'Write a reply…'
                                  : 'Add a comment…',
                              hintStyle: TextStyle(
                                fontSize: 14,
                                color: Theme.of(c).colorScheme.onSurfaceVariant
                                    .withValues(alpha: 0.55),
                              ),
                              counterText: '',
                              filled: false,
                              isDense: true,
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              disabledBorder: InputBorder.none,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 10,
                              ),
                            ),
                          ),
                        ),
                        TextFieldTapRegion(
                          child: ValueListenableBuilder<TextEditingValue>(
                            valueListenable: controller,
                            builder: (context, value, _) {
                              final hasContent =
                                  value.text.trim().isNotEmpty ||
                                  attachmentUrl != null;
                              return IconButton.filled(
                                tooltip: 'Send reply',
                                style: IconButton.styleFrom(
                                  backgroundColor: hasContent
                                      ? TwonPalette.crimson
                                      : Theme.of(c)
                                            .colorScheme
                                            .surfaceContainerHighest
                                            .withValues(alpha: 0.4),
                                  foregroundColor: hasContent
                                      ? Colors.white
                                      : Theme.of(c).colorScheme.onSurfaceVariant
                                            .withValues(alpha: 0.35),
                                  minimumSize: const Size(36, 36),
                                  padding: EdgeInsets.zero,
                                  shape: const CircleBorder(),
                                ),
                                onPressed: (s.busy || uploadingAttachment)
                                    ? null
                                    : () {
                                        if (controller.text.trim().isEmpty &&
                                            attachmentUrl == null) {
                                          return;
                                        }
                                        sendComment();
                                      },
                                icon: s.busy
                                    ? SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Theme.of(
                                            c,
                                          ).colorScheme.onPrimary,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.arrow_upward_rounded,
                                        size: 18,
                                      ),
                              );
                            },
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ],
    ),
  );
}

class SponsoredSlot extends StatefulWidget {
  const SponsoredSlot({super.key, @visibleForTesting this.creativeBuilder});

  /// MX-1a test seam: builds the creative and reports whether it can be shown.
  /// Defaults to [BrandImage] with its image-result callback.
  final Widget Function(
    BuildContext context,
    String imageUrl,
    ValueChanged<bool> onResult,
  )?
  creativeBuilder;
  @override
  State<SponsoredSlot> createState() => _SponsoredSlotState();
}

/// MX-1a: the creative's state. Only a [ready] creative can count an
/// impression or take a click; a [failed] one is hidden.
enum _Creative { loading, ready, failed }

class _SponsoredSlotState extends State<SponsoredSlot>
    with WidgetsBindingObserver {
  Json? ad;
  bool requested = false;
  _Creative creative = _Creative.loading;
  Timer? timer;
  bool visible = false;
  bool foreground = true;

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    foreground = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (requested) return;
    requested = true; // One delivery request per slot.
    repository(context)
        .request('ads/delivery', query: {'placement': 'feed'})
        .then((v) {
          final rows = asRows(v);
          if (!mounted || rows.isEmpty) return;
          setState(() {
            ad = rows.first;
            creative = isDisplayableImageUrl(_imageUrl)
                ? _Creative.loading
                : _Creative.failed;
          });
        })
        .catchError((_) {
          return;
        });
  }

  String get _imageUrl => ad?['imageUrl']?.toString() ?? '';
  String get _token => ad?['deliveryToken']?.toString() ?? '';

  /// MX-1a: an impression counts only for a decoded creative that is at
  /// least half visible, with the app in the foreground, for one continuous
  /// second, and only once per delivery token.
  bool get _impressionDue =>
      creative == _Creative.ready &&
      visible &&
      foreground &&
      _token.isNotEmpty &&
      !AdEventReporter.instance.isReported(_token, 'impression');

  void _schedule() {
    timer?.cancel();
    timer = null;
    if (!_impressionDue) return;
    timer = Timer(const Duration(seconds: 1), () {
      timer = null;
      if (mounted && _impressionDue) _report('impression');
    });
  }

  void _report(String event) {
    final current = ad;
    if (current == null || _token.isEmpty) return;
    // Not awaited: tracking never blocks the feed or the link.
    unawaited(
      AdEventReporter.instance.report(
        repository(context),
        creativeId: entityId(current),
        placement: 'feed',
        deliveryToken: _token,
        event: event,
      ),
    );
  }

  /// A result for a creative that has since been replaced is ignored.
  ValueChanged<bool> _onImageResult(String token) => (loaded) {
    if (!mounted || token != _token || creative != _Creative.loading) return;
    setState(() => creative = loaded ? _Creative.ready : _Creative.failed);
    _schedule();
  };

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    _schedule(); // Background time never counts; the second restarts.
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    if (ad == null || creative == _Creative.failed) {
      return const SizedBox.shrink();
    }
    final onResult = _onImageResult(_token);
    final ready = creative == _Creative.ready;
    return VisibilityDetector(
      key: ValueKey('ad:$_token'),
      onVisibilityChanged: (info) {
        visible = info.visibleFraction >= .5;
        _schedule();
      },
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Sponsored · ${ad!['advertiserName']}'),
              const SizedBox(height: 10),
              widget.creativeBuilder?.call(c, _imageUrl, onResult) ??
                  BrandImage(
                    _imageUrl,
                    width: double.infinity,
                    onImageResult: onResult,
                  ),
              Text(
                ad!['headline']?.toString() ?? '',
                style: Theme.of(c).textTheme.titleLarge,
              ),
              Text(ad!['body']?.toString() ?? ''),
              ActionButton(
                label: ad!['cta']?.toString() ?? 'Learn more',
                // MX-1a: no click on a creative that has not been shown.
                enabled: ready,
                action: () async {
                  if (creative != _Creative.ready) return;
                  _report('click');
                  await openUrl(ad!['destinationUrl']?.toString() ?? '');
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

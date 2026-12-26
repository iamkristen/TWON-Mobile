import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';
import '../../core/models.dart';
import '../../core/collection_cubit.dart';
import '../../shared/brand_motion.dart';
import '../../core/env_config.dart';
import '../../shared/widgets.dart';
import '../../shared/forms.dart';
import '../auth/auth_cubit.dart';
import '../feed/feed_pages.dart';
import 'notifications.dart';
import '../feed/post_engagement_cubit.dart' show isDefinitiveFailure;

/// POST-2: `postId` names the post of a comment report.
Future<void> showReport(BuildContext c, String kind, String target, {String? postId}) async {
  await showModalBottomSheet(
    context: c,
    isScrollControlled: true,
    builder: (sheet) => SizedBox(
      height: MediaQuery.sizeOf(c).height * .8,
      child: FeatureForm(
        title: 'Report $kind',
        description: 'Tell our moderation team what happened.',
        button: 'Submit report',
        fields: const [
          FieldSpec(
            'reason',
            'Reason',
            kind: FieldKind.select,
            options: [
              'spam',
              'harassment',
              'hate',
              'impersonation',
              'nudity',
              'violence',
              'scam',
              'other',
            ],
          ),
          FieldSpec(
            'details',
            'Details',
            kind: FieldKind.multiline,
            required: false,
            maxLength: 5000,
          ),
        ],
        submit: (v) => repository(c).request(
          'reports',
          method: 'POST',
          body: {
            ...v,
            'kind': kind,
            switch (kind) {
              'profile' => 'targetUserId',
              'post' => 'postId',
              'clan' => 'clanId',
              'comment' => 'commentId',
              _ => 'messageId',
            }: target,
            if (kind == 'comment') 'postId': postId,
          },
        ),
        onSuccess: (_) {
          Navigator.pop(sheet);
          notice(c, 'Report submitted.');
        },
      ),
    ),
  );
}

/// A member's profile: the identity (cover, avatar, actions, name, stats)
/// heads one scrolling list of their posts, shown with Den's [PostCard] and
/// paged from the server's per-author feed (`posts/author/:id`), which also
/// applies blocks, visibility and anonymity.
class ProfilePage extends StatelessWidget {
  const ProfilePage({super.key, this.handle});
  final String? handle;
  @override
  Widget build(BuildContext c) => BlocProvider<DetailCubit>(
    create: (c) => DetailCubit(
      repository(c),
      handle == null ? 'users/me' : 'users/${Uri.encodeComponent(handle!)}',
    )..load(cached: true),
    child: BlocBuilder<DetailCubit, DetailState>(
      builder: (c, state) {
        Future<void> refresh() => c.read<DetailCubit>().load();
        final user = state.item;
        if (user == null) {
          return state.loading
              ? const Center(child: MoonPulseLoader())
              : ErrorPanel(state.error ?? 'Not found.', retry: refresh);
        }
        final own = user.id == c.read<AuthCubit>().userId;
        return CollectionView(
          key: ValueKey('profile-posts:${user.id}'),
          path: 'posts/author/${user.id}',
          onRefresh: refresh,
          loading: const Column(children: [FeedSkeleton(), FeedSkeleton()]),
          empty: own
              ? 'You haven’t posted yet. Share something with your pack from the Den.'
              : 'No posts to show yet.',
          header: _ProfileHeader(
            user: user,
            own: own,
            error: state.error,
            refresh: refresh,
          ),
          builder: (d, post, r) => PostCard(post: post, refresh: r),
        );
      },
    ),
  );
}

class _ProfileHeader extends StatelessWidget {
  const _ProfileHeader({
    required this.user,
    required this.own,
    required this.error,
    required this.refresh,
  });
  final Entity user;
  final bool own;
  final String? error;
  final Future<void> Function() refresh;

  @override
  Widget build(BuildContext c) {
    final me = c.read<AuthCubit>();
    final follows = user.strings('followers').contains(me.userId);
    final blocked = ((me.state.user?['blockedUserIds'] as List?) ?? [])
        .contains(user.id);
    final share = ProfileAction(
      icon: Icons.share_outlined,
      tooltip: 'Share profile',
      onPressed: () => SharePlus.instance.share(
        ShareParams(text: '${AppConfig.websiteUrl}/u/${user.text('handle')}'),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error != null) ErrorPanel(error!, retry: refresh),
        ProfileIdentity(
          user: user,
          actions: [
            if (own) ...[
              // POST-4E: saved posts (private to the member).
              ProfileAction(
                icon: Icons.bookmark_border_rounded,
                label: 'Saved',
                onPressed: () => c.push('/saved'),
              ),
              ProfileAction(
                icon: Icons.edit_outlined,
                label: 'Edit profile',
                primary: true,
                onPressed: () => c.push('/profile/edit', extra: user.data),
              ),
            ],
            share,
          ],
        ),
        if (user.text('bio').isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(user.text('bio')),
        ],
        if (user.text('city').isNotEmpty || user.text('country').isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(
              children: [
                Icon(
                  Icons.place_outlined,
                  size: 16,
                  color: Theme.of(c).colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    [
                      user.text('city'),
                      user.text('country'),
                    ].where((v) => v.isNotEmpty).join(', '),
                    style: TextStyle(
                      color: Theme.of(c).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 18),
        _ProfileStats(stats: user.object('stats')),
        if (!own) ...[
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FollowButton(
                userId: user.id,
                following: follows,
                onChanged: refresh,
              ),
              ActionButton(
                tonal: true,
                label: 'Message',
                action: () => repository(c).request(
                  'conversations',
                  method: 'POST',
                  body: {
                    'type': 'dm',
                    'participantIds': [user.id],
                  },
                ),
                onSuccess: (v) =>
                    c.push('/messages/${entityId(v)}', extra: asJson(v)),
              ),
              ActionButton(
                label: blocked ? 'Unblock' : 'Block',
                tonal: true,
                confirmation: 'Change messaging access for this member?',
                action: () => repository(c).request(
                  blocked
                      ? 'users/me/blocked-users/${user.id}'
                      : 'users/me/blocked-users',
                  method: blocked ? 'DELETE' : 'POST',
                  body: {'userId': user.id},
                ),
                onSuccess: (_) async {
                  await me.refreshProfile();
                  await refresh();
                },
              ),
              TextButton(
                onPressed: () => showReport(c, 'profile', user.id),
                child: const Text('Report'),
              ),
            ],
          ),
        ],
        if (user.strings('skills').isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: user
                .strings('skills')
                .map((v) => Chip(label: Text(v)))
                .toList(),
          ),
        ],
        if (user.rows('badges').isNotEmpty)
          ...user
              .rows('badges')
              .map(
                (b) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.workspace_premium_outlined),
                  title: Text('${b['title']}'),
                  subtitle: Text('${b['description']}'),
                ),
              ),
        Padding(
          padding: const EdgeInsets.only(top: 22, bottom: 12),
          child: Semantics(
            container: true,
            header: true,
            child: Text(
              'Posts',
              style: Theme.of(
                c,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    );
  }
}

/// Followers, Following and Pack points: three columns where the labels fit
/// whole; otherwise (narrow screens, large text) one row each, so no label
/// word is ever broken.
class _ProfileStats extends StatelessWidget {
  const _ProfileStats({required this.stats});
  final Json stats;
  static const _items = [
    ('followerCount', 'Followers'),
    ('followingCount', 'Following'),
    ('packPoints', 'Pack points'),
  ];

  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    const valueStyle = TextStyle(fontSize: 20, fontWeight: FontWeight.w700);
    final labelStyle = TextStyle(fontSize: 12, color: scheme.onSurfaceVariant);
    return Container(
      key: const ValueKey('profile-stats'),
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: TwonPalette.moonBlue.withValues(alpha: .18)),
      ),
      child: LayoutBuilder(
        builder: (c, box) {
          final scaler = MediaQuery.textScalerOf(c);
          final base = DefaultTextStyle.of(c).style;
          double widest(String text, TextStyle style) {
            var w = 0.0;
            for (final word in text.split(' ')) {
              final tp = TextPainter(
                text: TextSpan(text: word, style: base.merge(style)),
                textScaler: scaler,
                textDirection: Directionality.of(c),
                maxLines: 1,
              )..layout();
              if (tp.width > w) w = tp.width;
              tp.dispose();
            }
            return w;
          }

          final column = box.maxWidth / _items.length - 8;
          final columns = _items.every(
            (s) =>
                widest(s.$2, labelStyle) <= column &&
                widest(statLabel(s.$1, stats[s.$1]), valueStyle) <= column,
          );
          if (columns) {
            return Row(
              children: [
                for (final stat in _items)
                  Expanded(
                    child: Column(
                      children: [
                        Text(
                          // G3 (handoff B): null unless the member opted in.
                          statLabel(stat.$1, stats[stat.$1]),
                          style: valueStyle,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          stat.$2,
                          textAlign: TextAlign.center,
                          style: labelStyle,
                        ),
                      ],
                    ),
                  ),
              ],
            );
          }
          return Column(
            children: [
              for (final (i, stat) in _items.indexed)
                Padding(
                  padding: EdgeInsets.fromLTRB(8, i == 0 ? 0 : 8, 8, 0),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Expanded(
                        child: Text(
                          stat.$2,
                          style: labelStyle.copyWith(fontSize: 14),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(statLabel(stat.$1, stats[stat.$1]), style: valueStyle),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// One profile action: a labelled button (outlined, or the primary navy one)
/// or, without a label, a compact square icon button with a tooltip.
class ProfileAction {
  const ProfileAction({
    required this.icon,
    required this.onPressed,
    this.label,
    this.tooltip,
    this.primary = false,
  });
  final IconData icon;
  final VoidCallback onPressed;
  final String? label, tooltip;
  final bool primary;
}

/// The profile cover and avatar, then the name and handle. [actions] sit in
/// one row to the right of the avatar, below the cover (never on it); when
/// they don't fit there (narrow screens, large text) they move to their own
/// row under the handle, wrapping if they must, so labels never shrink.
class ProfileIdentity extends StatelessWidget {
  const ProfileIdentity({
    super.key,
    required this.user,
    this.actions = const [],
  });
  final Entity user;
  final List<ProfileAction> actions;

  static const _avatarLeft = 18.0;
  static const _avatarWidth = 92.0; // radius 40 + 5 ring + 1 border, each side
  static const _gap = 6.0;
  static const _height = 40.0; // visual; the touch target is padded to 48
  static const _pad = 10.0;
  static const _iconSize = 16.0;
  static const _iconGap = 6.0;
  static const _target = 48.0; // an icon button's touch target (wider than it looks)

  /// The visible gap is [_gap] everywhere: an icon button's touch target
  /// already adds 4 dp on each side of it.
  static double _gapBefore(ProfileAction a) =>
      a.label == null ? _gap - (_target - _height) / 2 : _gap;
  // Compact labels (Material's label size), so the row fits beside the avatar.
  static const _label = TextStyle(fontSize: 14, fontWeight: FontWeight.w600);

  /// The width the action row needs at the current text size.
  double _rowWidth(BuildContext c) {
    final style = DefaultTextStyle.of(c).style.merge(_label);
    final scaler = MediaQuery.textScalerOf(c);
    var width = 0.0;
    for (final (i, a) in actions.indexed) {
      if (i > 0) width += _gapBefore(a);
      if (a.label == null) {
        width += _target;
        continue;
      }
      final text = TextPainter(
        text: TextSpan(text: a.label, style: style),
        textScaler: scaler,
        textDirection: Directionality.of(c),
        maxLines: 1,
      )..layout();
      width += _pad * 2 + _iconSize + _iconGap + text.width + 1;
      text.dispose();
    }
    return width;
  }

  Widget _button(BuildContext c, ProfileAction a) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(TwonRadius.control),
    );
    if (a.label == null) {
      return IconButton.outlined(
        tooltip: a.tooltip,
        onPressed: a.onPressed,
        style: IconButton.styleFrom(
          minimumSize: const Size.square(_height),
          maximumSize: const Size.square(_height),
          fixedSize: const Size.square(_height),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.padded,
          shape: shape,
          side: BorderSide(color: Theme.of(c).colorScheme.outlineVariant),
        ),
        icon: Icon(a.icon, size: 20),
      );
    }
    final child = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(a.icon, size: _iconSize),
        const SizedBox(width: _iconGap),
        Flexible(
          child: Text(a.label!, maxLines: 1, softWrap: false, style: _label),
        ),
      ],
    );
    const padding = EdgeInsets.symmetric(horizontal: _pad);
    const size = Size(0, _height);
    return a.primary
        ? FilledButton(
            onPressed: a.onPressed,
            style: TwonButtonStyles.secondary().copyWith(
              padding: const WidgetStatePropertyAll(padding),
              minimumSize: const WidgetStatePropertyAll(size),
              shape: WidgetStatePropertyAll(shape),
              tapTargetSize: MaterialTapTargetSize.padded,
            ),
            child: child,
          )
        : OutlinedButton(
            onPressed: a.onPressed,
            style: OutlinedButton.styleFrom(
              padding: padding,
              minimumSize: size,
              shape: shape,
              tapTargetSize: MaterialTapTargetSize.padded,
            ),
            child: child,
          );
  }

  @override
  Widget build(BuildContext c) => LayoutBuilder(
    builder: (c, box) {
      final beside =
          actions.isNotEmpty &&
          _rowWidth(c) <=
              box.maxWidth - _avatarLeft - _avatarWidth - 8;
      final buttons = [for (final a in actions) _button(c, a)];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            // The cover (165) and the avatar's overhang (40), plus room for
            // the 48 dp touch targets of the actions beside the avatar.
            height: 213,
            child: Stack(
              children: [
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: 165,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: user.text('coverImage').isEmpty
                        ? const WolfLandscape()
                        : BrandImage(
                            user.text('coverImage'),
                            height: 165,
                            width: double.infinity,
                          ),
                  ),
                ),
                Positioned(
                  bottom: 8,
                  left: _avatarLeft,
                  child: Container(
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Theme.of(c).scaffoldBackgroundColor,
                      border: Border.all(
                        color: TwonPalette.moonBlue.withValues(alpha: .35),
                      ),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x33071A33),
                          blurRadius: 16,
                          offset: Offset(0, 6),
                        ),
                      ],
                    ),
                    child: MemberAvatar(user.data, radius: 40),
                  ),
                ),
                if (beside)
                  // Below the cover (165) in the band beside the avatar.
                  Positioned(
                    key: const ValueKey('profile-actions'),
                    right: 0,
                    bottom: 0,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < buttons.length; i++) ...[
                          if (i > 0) SizedBox(width: _gapBefore(actions[i])),
                          buttons[i],
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 2),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Text(
                user.text('fullName'),
                style: Theme.of(c).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.6,
                ),
              ),
              if (user.flag('isIdentityVerified'))
                Tooltip(
                  message: 'Identity verified',
                  child: Icon(
                    Icons.verified_rounded,
                    size: 20,
                    color: Theme.of(c).colorScheme.primary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '@${user.text('handle')}',
            style: TextStyle(color: Theme.of(c).colorScheme.onSurfaceVariant),
          ),
          if (!beside && actions.isNotEmpty)
            Padding(
              key: const ValueKey('profile-actions'),
              padding: const EdgeInsets.only(top: 14),
              child: Wrap(spacing: _gap, runSpacing: _gap, children: buttons),
            ),
        ],
      );
    },
  );
}

class ProfilePostsPage extends StatelessWidget {
  const ProfilePostsPage(this.id, {super.key});
  final String id;
  @override
  Widget build(BuildContext c) => CollectionView(
    path: 'posts/author/$id',
    builder: (d, p, r) => PostCard(post: p, refresh: r),
  );
}

class ProfileEditor extends StatelessWidget {
  const ProfileEditor({super.key, this.initial = const {}});
  final Json initial;
  @override
  Widget build(BuildContext c) => FeatureForm(
    title: 'Your profile',

    fields: [
      FieldSpec(
        'fullName',
        'Full name',
        initial: initial['fullName'],
        maxLength: 100,
      ),
      FieldSpec(
        'handle',
        'Handle',
        initial: initial['handle'],
        maxLength: 30,
        hint: 'Handle changes have a six-month cooldown.',
      ),
      FieldSpec(
        'bio',
        'About you',
        kind: FieldKind.multiline,
        required: false,
        initial: initial['bio'],
        maxLength: 500,
      ),
      FieldSpec(
        'country',
        'Country',
        kind: FieldKind.country,
        required: false,
        initial: initial['country'],
      ),
      FieldSpec('city', 'City', required: false, initial: initial['city']),
      FieldSpec(
        'status',
        'Current status',
        kind: FieldKind.select,
        options: const ['student', 'working', 'jobSeeker'],
        initial: initial['status'] ?? 'student',
      ),
      FieldSpec(
        'avatar',
        'Profile photo',
        kind: FieldKind.image,
        required: false,
        initial: initial['avatar'],
      ),
      FieldSpec(
        'coverImage',
        'Cover photo',
        kind: FieldKind.image,
        required: false,
        initial: initial['coverImage'],
      ),
    ],
    submit: (v) => repository(c).request('users/me', method: 'PATCH', body: v),
    onSuccess: (_) async {
      await c.read<AuthCubit>().refreshProfile();
      if (c.mounted) c.pop();
    },
  );
}

class SearchPage extends StatefulWidget {
  const SearchPage({super.key, this.initialQuery = ''});
  final String initialQuery;
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late String q;
  late final TextEditingController searchController;
  Timer? debounce;
  @override
  void initState() {
    super.initState();
    q = widget.initialQuery.trim();
    searchController = TextEditingController(text: q);
  }

  @override
  void didUpdateWidget(covariant SearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialQuery != widget.initialQuery) {
      debounce?.cancel();
      q = widget.initialQuery.trim();
      searchController.text = q;
    }
  }

  @override
  void dispose() {
    debounce?.cancel();
    searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.all(16),
        child: TextField(
          controller: searchController,
          autofocus: widget.initialQuery.isEmpty,
          decoration: const InputDecoration(
            labelText: 'Name, @handle or #hashtag',
            prefixIcon: Icon(Icons.search),
          ),
          onChanged: (v) {
            debounce?.cancel();
            debounce = Timer(const Duration(milliseconds: 350), () {
              if (mounted) setState(() => q = v.trim());
            });
          },
        ),
      ),
      Expanded(
        child: q.isEmpty
            ? const Center(child: Text('Search by name, handle or #hashtag.'))
            : CollectionView(
                key: ValueKey(q),
                path: q.startsWith('#') ? 'posts' : 'users/search',
                query: q.startsWith('#') ? {'hashtag': q} : {'q': q},
                empty: q.startsWith('#') ? 'No visible posts with this hashtag.' : 'No members found.',
                builder: (d, user, r) => q.startsWith('#') ? PostCard(post: user, refresh: r) : Card(
                  child: ListTile(
                    leading: MemberAvatar(user.data),
                    title: Text(user.text('fullName')),
                    subtitle: Text('@${user.text('handle')}'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => c.push('/members/${user.text('handle')}'),
                  ),
                ),
              ),
      ),
    ],
  );
}

class NotificationsPage extends StatelessWidget {
  const NotificationsPage({super.key});
  @override
  Widget build(BuildContext c) {
    // N1-D: the badge's counter (absent in isolated widget tests).
    final counter = c.read<NotificationCounter?>();
    return CollectionView(
      path: 'notifications',
      reload: counter?.remoteChanged,
      header: Row(
        children: [
          const Expanded(child: PageHeading('Your Signals', '')),
          ActionButton(
            label: 'Read all',
            tonal: true,
            action: () => repository(
              c,
            ).request('notifications/read-all', method: 'PATCH'),
            onSuccess: (_) {
              counter?.refresh(now: true);
              counter?.remoteChanged.value++; // reload this list as read
              notice(c, 'All signals marked as read.');
            },
          ),
        ],
      ),
      empty: 'All quiet. No signals from the pack yet.',
      emptyAsset: 'no-clan-found',
      builder: (d, n, r) => NotificationTile(
        n,
        onOpen: () async {
          try {
            if (!n.flag('isRead')) {
              await repository(
                c,
              ).request('notifications/${n.id}/read', method: 'PATCH');
              counter?.refresh(now: true);
              r();
            }
            if (!c.mounted) return;
            final to = await notificationDestination(n.data, repository(c));
            if (!c.mounted) return;
            if (to != null) {
              c.push(to);
            } else if (notificationExpectsTarget(n.data)) {
              notice(c, 'This is no longer available.');
            }
          } catch (error) {
            if (c.mounted) notice(c, error.toString());
          }
        },
      ),
    );
  }
}

/// One notification: who (Anonymous Wolf, "A member" or the member's name),
/// what, and when. Rows with nothing to open say so to screen readers.
class NotificationTile extends StatelessWidget {
  const NotificationTile(this.n, {super.key, required this.onOpen});
  final Entity n;
  final VoidCallback onOpen;
  @override
  Widget build(BuildContext d) {
    final read = n.flag('isRead');
    // POST-2: a moderation notice is about the member's own content; it names no one.
    final system = n.text('type') == 'alert';
    final actor = system ? '' : notificationActorLabel(n.data);
    final scheme = Theme.of(d).colorScheme;
    return UnreadSurface(
      unread: !read,
      // UX-5A: the row label below already starts with "Unread."; say it once.
      announce: false,
      child: Semantics(
        label:
            '${read ? '' : 'Unread. '}${system ? '' : '$actor '}${n.text('content')}'
            '${notificationTargetUnavailable(n.data) ? ' (no longer available)' : ''}',
        excludeSemantics: true,
        button: true,
        child: ListTile(
          contentPadding: const EdgeInsets.fromLTRB(14, 6, 12, 6),
          leading: system
              ? CircleAvatar(radius: 22, backgroundColor: scheme.secondaryContainer, child: Icon(Icons.gavel_rounded, color: scheme.onSecondaryContainer, size: 20))
              : notificationActorAnonymous(n.data)
              ? const AnonymousWolfAvatar(radius: 22)
              : MemberAvatar(n.object('actorId')),
          title: Text.rich(
            TextSpan(
              children: [
                if (!system)
                  TextSpan(
                    text: actor,
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                TextSpan(text: system ? n.text('content') : ' ${n.text('content')}'),
              ],
            ),
            style: TextStyle(
              fontWeight: read ? FontWeight.w400 : FontWeight.w600,
            ),
          ),
          subtitle: Text(
            dateLabel(n.text('createdAt')),
            style: TextStyle(
              color: read ? scheme.onSurfaceVariant : scheme.primary,
              fontWeight: read ? FontWeight.w400 : FontWeight.w700,
            ),
          ),
          trailing: read
              ? null
              : Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    shape: BoxShape.circle,
                  ),
                ),
          onTap: onOpen,
        ),
      ),
    );
  }
}

class SupportPage extends StatefulWidget {
  const SupportPage({super.key});
  @override
  State<SupportPage> createState() => _SupportPageState();
}

class _SupportPageState extends State<SupportPage> {
  String status = 'all';
  int revision = 0;
  @override
  Widget build(BuildContext c) => DefaultTabController(
    length: 2,
    child: Column(
      children: [
        const TabBar(
          tabs: [
            Tab(text: 'New request'),
            Tab(text: 'My requests'),
          ],
        ),
        Expanded(
          child: TabBarView(
            children: [
              FeatureForm(
                title: 'Pack support',
                description: 'Staff replies will appear in My requests.',
                button: 'Send request',
                fields: const [
                  FieldSpec(
                    'category',
                    'Category',
                    kind: FieldKind.select,
                    options: [
                      'general',
                      'technical',
                      'harassment',
                      'scam',
                      'suggestion',
                      'other',
                    ],
                  ),
                  FieldSpec('subject', 'Subject', maxLength: 500),
                  FieldSpec(
                    'description',
                    'Details',
                    kind: FieldKind.multiline,
                    maxLength: 20000,
                  ),
                  FieldSpec(
                    'contactChannel',
                    'Contact details',
                    required: false,
                    maxLength: 500,
                  ),
                  FieldSpec(
                    'attachments',
                    'Attachments',
                    kind: FieldKind.files,
                    required: false,
                  ),
                ],
                submit: (v) => repository(
                  c,
                ).request('support/tickets', method: 'POST', body: v),
                onSuccess: (_) {
                  setState(() => revision++);
                  notice(
                    c,
                    'Request sent. Follow its progress in My requests.',
                  );
                },
              ),
              Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: DropdownButtonFormField(
                      initialValue: status,
                      decoration: const InputDecoration(labelText: 'Status'),
                      items:
                          ['all', 'open', 'in_progress', 'resolved', 'closed']
                              .map(
                                (v) => DropdownMenuItem(
                                  value: v,
                                  child: Text(v.replaceAll('_', ' ')),
                                ),
                              )
                              .toList(),
                      onChanged: (v) => setState(() => status = v!),
                    ),
                  ),
                  Expanded(
                    child: CollectionView(
                      key: ValueKey('$status:$revision'),
                      path: 'support/tickets',
                      query: {if (status != 'all') 'status': status},
                      empty: 'Your requests will appear here.',
                      builder: (d, t, r) => Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                t.text('subject'),
                                style: Theme.of(c).textTheme.titleMedium,
                              ),
                              Text(
                                '${t.text('status').replaceAll('_', ' ')} · ${dateLabel(t.text('createdAt'))}',
                              ),
                              const SizedBox(height: 12),
                              Text(t.text('description')),
                              ...t
                                  .strings('attachments')
                                  .asMap()
                                  .entries
                                  .map(
                                    (e) => TextButton.icon(
                                      onPressed: () => openUrl(e.value),
                                      icon: const Icon(Icons.attach_file),
                                      label: Text('Attachment ${e.key + 1}'),
                                    ),
                                  ),
                              if (t.text('response').isNotEmpty)
                                Container(
                                  margin: const EdgeInsets.only(top: 12),
                                  padding: const EdgeInsets.all(16),
                                  decoration: BoxDecoration(
                                    color: Theme.of(
                                      c,
                                    ).colorScheme.primaryContainer,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    'Support reply\n${t.text('response')}',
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
            ],
          ),
        ),
      ],
    ),
  );
}

class LookbookPage extends StatelessWidget {
  const LookbookPage({super.key});
  @override
  Widget build(BuildContext c) => CollectionView(
    path: 'lookbook',
    header: Row(
      children: [
        const Expanded(child: PageHeading('Pack lookbook', '')),
        IconButton.filled(
          tooltip: 'Submit lookbook photo',
          style: TwonButtonStyles.filledIcon(),
          onPressed: () => c.push('/lookbook/new'),
          icon: const Icon(Icons.add),
        ),
      ],
    ),
    builder: (d, row, r) => Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            BrandImage(
              row.text('imageUrl'),
              width: double.infinity,
              height: 280,
            ),
            const SizedBox(height: 12),
            Text(row.text('title'), style: Theme.of(c).textTheme.titleMedium),
            Text(row.text('caption')),
          ],
        ),
      ),
    ),
  );
}

class LookbookEditor extends StatelessWidget {
  const LookbookEditor({super.key});
  @override
  Widget build(BuildContext c) => FeatureForm(
    title: 'Share your pack style',
    description: 'Photos appear in the lookbook after moderation.',
    fields: const [
      // F-33: uploaded to private storage; only its reference is submitted, and
      // the photo becomes public only after a moderator approves it.
      FieldSpec(
        'imageRef',
        'Photo',
        kind: FieldKind.image,
        uploadEndpoint: 'lookbook/uploads',
        uploadReferenceKey: 'imageRef',
      ),
      FieldSpec('title', 'Title'),
      FieldSpec('caption', 'Caption', kind: FieldKind.multiline),
    ],
    submit: (v) => repository(c).request('lookbook', method: 'POST', body: v),
    onSuccess: (_) {
      notice(c, 'Photo submitted for review.');
      c.pop();
    },
  );
}


/// Task 11: optimistic follow/unfollow. The label flips at once (with a
/// progress indicator while the request runs); the server's "already
/// following" / "not following" answers count as done. A refused request rolls
/// back with a message; an uncertain one re-reads the profile.
class FollowButton extends StatefulWidget {
  const FollowButton({
    super.key,
    required this.userId,
    required this.following,
    required this.onChanged,
  });
  final String userId;
  final bool following;
  final VoidCallback onChanged;
  @override
  State<FollowButton> createState() => _FollowButtonState();
}

class _FollowButtonState extends State<FollowButton> {
  late bool _following = widget.following;
  bool _busy = false;

  @override
  void didUpdateWidget(FollowButton old) {
    super.didUpdateWidget(old);
    if (!_busy && old.following != widget.following) _following = widget.following;
  }

  Future<void> _toggle() async {
    if (_busy) return;
    final want = !_following;
    final api = repository(context);
    setState(() {
      _following = want;
      _busy = true;
    });
    try {
      await api.request(
        'users/${widget.userId}/follow',
        method: want ? 'POST' : 'DELETE',
      );
      widget.onChanged();
    } on AppFailure catch (error) {
      final already = want
          ? error.status == 409
          : error.status == 400 &&
                error.message.toLowerCase().contains('not following');
      if (already) {
        widget.onChanged();
      } else if (isDefinitiveFailure(error)) {
        if (mounted) {
          setState(() => _following = !want);
          notice(context, error.message);
        }
      } else {
        widget.onChanged(); // the request may have been applied: re-read
        if (mounted) notice(context, error.message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => FilledButton(
    // Following reads as the quieter navy state; Follow stays the crimson CTA.
    style: _following ? TwonButtonStyles.secondary() : null,
    onPressed: _busy ? null : _toggle,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_busy)
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        else
          AnimatedSwitcher(
            duration: TwonMotion.of(context, TwonMotion.slow),
            switchInCurve: Curves.easeOutBack,
            transitionBuilder: (child, a) =>
                ScaleTransition(scale: a, child: child),
            child: Icon(
              _following ? Icons.check_rounded : Icons.person_add_alt_1_rounded,
              key: ValueKey(_following),
              size: 18,
            ),
          ),
        const SizedBox(width: 8),
        Text(_following ? 'Unfollow' : 'Follow'),
      ],
    ),
  );
}

/// G3 (handoff B): `packPoints` is `null` on another member's profile when they
/// keep their ranking private (the default): show "Private", never 0.
String statLabel(String key, Object? value) {
  if (key == 'packPoints' && value == null) {
    return 'Private';
  }
  return '${value ?? 0}';
}

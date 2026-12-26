import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'core/api.dart';
import 'core/server_notices.dart';
import 'core/protected_media.dart';
import 'core/models.dart';
import 'core/theme.dart';
import 'core/realtime.dart';
import 'core/push.dart';
import 'features/chat/chat_safety.dart';
import 'features/auth/auth_cubit.dart';
import 'features/auth/auth_pages.dart';
import 'features/auth/auth_return.dart';
import 'features/feed/feed_pages.dart';
import 'features/feed/post_engagement_cubit.dart';
import 'features/feed/saved_posts_page.dart';
import 'features/clans/clan_pages.dart';
import 'features/gatherings/gathering_pages.dart';
import 'features/chat/chat_pages.dart';
import 'features/shop/shop_pages.dart';
import 'features/account/account_pages.dart';
import 'features/account/notifications.dart';
import 'features/account/identity_verification.dart';
import 'features/account/settings_pages.dart';
import 'shared/immersive_nav.dart';
import 'shared/widgets.dart';
import 'shared/brand_motion.dart';
import 'features/points/points_pages.dart';

class TwonApp extends StatefulWidget {
  const TwonApp({super.key, required this.api, required this.preferences});
  final DioRepository api;
  final SharedPreferences preferences;
  @override
  State<TwonApp> createState() => _TwonAppState();
}

class _TwonAppState extends State<TwonApp> with WidgetsBindingObserver {
  late final auth = AuthCubit(widget.api);
  late final theme = ThemeCubit(widget.preferences);
  late final engagement = PostEngagementCubit(widget.api);
  StreamSubscription<AuthState>? engagementSession;
  String engagementUser = "";
  late final realtime = RealtimeService(widget.api);
  // N1-D: the unread badge (server count; refreshed by realtime events).
  late final notificationCounter = NotificationCounter(
    widget.api,
    events: realtime.events.stream,
  );
  // CHAT-5: device token lifecycle (the platform token source needs the owner's Firebase setup).
  late final push = PushRegistration(widget.api, NoPushTokens());
  String pushUser = '';
  StreamSubscription<String>? pushOpened;
  StreamSubscription<String>? noticeShown;

  /// POST-4A: server notices (e.g. mention notifications limited) are shown app-wide.
  final messenger = GlobalKey<ScaffoldMessengerState>();
  late final refresh = _AuthRefresh(auth);
  late final router = _router(auth, refresh);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    auth.beforeSignOut.add(push.stop);
    // A tapped notification opens its chat (when a platform token source is configured).
    pushOpened = push.openedChats.listen((id) => router.push('/messages/$id'));
    noticeShown = serverNotices.messages.listen(
      (message) => messenger.currentState?.showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 6)),
      ),
    );
    engagementSession = auth.stream.listen((state) {
      final user = entityId(state.user);
      if (state.status == AuthStatus.authenticated && user != pushUser) {
        pushUser = user;
        unawaited(push.start());
      } else if (state.status != AuthStatus.authenticated) {
        pushUser = '';
      }
      if (user != engagementUser) {
        engagementUser = user;
        engagement.reset();
        notificationCounter.setActive(false); // never another account's count
      }
      notificationCounter.setActive(state.status == AuthStatus.authenticated);
    });
    auth.bootstrap();
  }

  /// POST-4B: kept private media bytes are the first thing given back.
  @override
  void didHaveMemoryPressure() => protectedMedia.trim();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      realtime.resume();
      if (auth.state.status == AuthStatus.authenticated) auth.refreshProfile();
      notificationCounter.refresh(now: true);
    } else {
      realtime.pause();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    router.dispose();
    refresh.dispose();
    engagementSession?.cancel();
    pushOpened?.cancel();
    noticeShown?.cancel();
    engagement.close();
    auth.close();
    theme.close();
    notificationCounter.dispose();
    realtime.dispose();
    widget.api.dio.close(force: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => MultiRepositoryProvider(
    providers: [
      RepositoryProvider<AppRepository>.value(value: widget.api),
      RepositoryProvider<SharedPreferences>.value(value: widget.preferences),
      RepositoryProvider<RealtimeService>.value(value: realtime),
      RepositoryProvider<NotificationCounter>.value(value: notificationCounter),
    ],
    child: MultiBlocProvider(
      providers: [
        BlocProvider<AuthCubit>.value(value: auth),
        BlocProvider<ThemeCubit>.value(value: theme),
        BlocProvider<PostEngagementCubit>.value(value: engagement),
      ],
      child: BlocBuilder<ThemeCubit, ThemeMode>(
        builder: (_, mode) => MaterialApp.router(
          title: 'TWON',
          debugShowCheckedModeBanner: false,
          scaffoldMessengerKey: messenger,
          theme: twonTheme(Brightness.light),
          darkTheme: twonTheme(Brightness.dark),
          themeMode: mode,
          routerConfig: router,
        ),
      ),
    ),
  );
}

class _AuthRefresh extends ChangeNotifier {
  _AuthRefresh(AuthCubit auth) {
    subscription = auth.stream.listen((_) => notifyListeners());
  }
  late final StreamSubscription<AuthState> subscription;
  @override
  void dispose() {
    subscription.cancel();
    super.dispose();
  }
}

GoRouter _router(AuthCubit auth, Listenable refresh) {
  final createPostKey = GlobalKey<PostEditorState>();
  final editPostKey = GlobalKey<PostEditorState>();
  // UX-4 (S10): remembers the page sign-in interrupted and restores it after.
  final returnTo = AuthReturn();
  return GoRouter(
    initialLocation: '/feed',
    refreshListenable: refresh,
    redirect: (c, s) => returnTo.redirect(auth.state, s.uri),
    errorBuilder: (c, s) => Scaffold(
      appBar: AppBar(title: const Text('TWON')),
      body: ErrorPanel('This page is unavailable.', retry: () => c.go('/feed')),
    ),
    routes: [
      GoRoute(path: '/starting', builder: (_, _) => const TwonSplash()),
      GoRoute(
        path: '/auth/:mode',
        builder: (_, s) => AuthPage(
          mode: s.pathParameters['mode']!,
          email: s.uri.queryParameters['email'] ?? '',
          token: s.uri.queryParameters['token'] ?? '',
        ),
      ),
      StatefulShellRoute.indexedStack(
        builder: (c, s, shell) =>
            AppShell(path: s.uri.path, navigationShell: shell, child: shell),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/feed', builder: (_, _) => const FeedPage()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/clans', builder: (_, _) => const ClansPage()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/messages',
                builder: (_, _) => const ConversationsPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/events',
                builder: (_, _) => const GatheringsPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/merch', builder: (_, _) => const ShopPage()),
            ],
          ),
        ],
      ),
      ShellRoute(
        builder: (c, s, child) => AppShell(path: s.uri.path, child: child),
        routes: [
          GoRoute(
            path: '/posts/new',
            onExit: (c, s) => auth.state.status != AuthStatus.authenticated
                ? true
                : createPostKey.currentState?.canLeave() ?? true,
            builder: (_, s) => PostEditor(
              key: createPostKey,
              clanId: s.uri.queryParameters['clan'],
              startPhotos: s.uri.queryParameters['photos'] == 'true',
              startAnonymous: s.uri.queryParameters['anonymous'] == 'true',
            ),
          ),
          GoRoute(
            path: '/posts/:id/edit',
            onExit: (c, s) => auth.state.status != AuthStatus.authenticated
                ? true
                : editPostKey.currentState?.canLeave() ?? true,
            builder: (_, s) => PostEditor(
              key: editPostKey,
              id: s.pathParameters['id'],
              initial: asJson(s.extra),
            ),
          ),
          GoRoute(
            path: '/posts/:id',
            builder: (_, s) => PostDetailPage(s.pathParameters['id']!),
          ),
          GoRoute(path: '/clans/new', builder: (_, _) => const ClanEditor()),
          GoRoute(
            path: '/clans/:id/feed',
            builder: (_, s) => ClanFeedPage(s.pathParameters['id']!),
          ),
          GoRoute(
            path: '/clans/:id/edit',
            builder: (_, s) => ClanEditor(
              id: s.pathParameters['id'],
              initial: asJson(s.extra),
            ),
          ),
          GoRoute(
            path: '/clans/:id/members',
            builder: (_, s) => ClanMembersPage(
              s.pathParameters['id']!,
              membership: asJson(s.extra),
            ),
          ),
          GoRoute(
            path: '/clans/:id/requests',
            builder: (_, s) => ClanRequestsPage(s.pathParameters['id']!),
          ),
          GoRoute(
            path: '/clans/:id/promotions',
            builder: (_, s) =>
                ClanRequestsPage(s.pathParameters['id']!, promotions: true),
          ),
          GoRoute(
            path: '/clans/:id/invite',
            builder: (_, s) =>
                ClanActionPage(s.pathParameters['id']!, 'invite'),
          ),
          GoRoute(
            path: '/clans/:id/broadcast',
            builder: (_, s) =>
                ClanActionPage(s.pathParameters['id']!, 'broadcast'),
          ),
          GoRoute(
            path: '/clans/:id',
            builder: (_, s) => ClanPage(s.pathParameters['id']!),
          ),
          GoRoute(
            path: '/events/new',
            builder: (_, _) => const GatheringEditor(),
          ),
          GoRoute(
            path: '/events/:id/edit',
            builder: (_, s) => GatheringEditor(
              id: s.pathParameters['id'],
              initial: asJson(s.extra),
            ),
          ),
          GoRoute(
            path: '/events/:id',
            builder: (_, s) => GatheringPage(s.pathParameters['id']!),
          ),
          GoRoute(
            path: '/messages/new',
            builder: (_, _) => const NewConversationPage(),
          ),
          GoRoute(
            path: '/messages/:id',
            builder: (_, s) => ChatPage(
              s.pathParameters['id']!,
              conversation: asJson(s.extra),
            ),
          ),
          GoRoute(path: '/orders', builder: (_, _) => const OrdersPage()),
          GoRoute(path: '/points', builder: (_, _) => const PointsPage()),
          // POST-4E: the member's saved posts.
          GoRoute(path: '/saved', builder: (_, _) => const SavedPostsPage()),
          GoRoute(path: '/lookbook', builder: (_, _) => const LookbookPage()),
          GoRoute(
            path: '/lookbook/new',
            builder: (_, _) => const LookbookEditor(),
          ),
          GoRoute(
            path: '/profile/edit',
            builder: (_, s) => ProfileEditor(initial: asJson(s.extra)),
          ),
          GoRoute(path: '/profile', builder: (_, _) => const ProfilePage()),
          GoRoute(
            path: '/members/:handle',
            builder: (_, s) => ProfilePage(handle: s.pathParameters['handle']),
          ),
          GoRoute(
            path: '/members/:id/posts',
            builder: (_, s) => ProfilePostsPage(s.pathParameters['id']!),
          ),
          GoRoute(
            path: '/search',
            builder: (_, state) =>
                SearchPage(initialQuery: state.uri.queryParameters['q'] ?? ''),
          ),
          GoRoute(
            path: '/notifications',
            builder: (_, _) => const NotificationsPage(),
          ),
          // IV-E2E: camera capture through IV4 sessions; the website hands off by QR or code.
          GoRoute(
            path: '/verification',
            builder: (_, _) => const IdentityVerificationPage(),
          ),
          GoRoute(
            path: '/verification/capture',
            builder: (_, s) => IdentityCapturePage(session: asJson(s.extra)),
          ),
          // twon://identity/pair?t=<token> (QR from the website), or a typed 6-digit code.
          for (final path in const ['/identity/pair', '/pair'])
            GoRoute(
              path: path,
              builder: (_, s) => IdentityPairPage(
                token: s.uri.queryParameters['t'],
                code: asJson(s.extra)['code']?.toString(),
              ),
            ),
          GoRoute(path: '/support', builder: (_, _) => const SupportPage()),
          GoRoute(path: '/settings', builder: (_, _) => const SettingsPage()),
          // Notification and privacy preferences now sit on Settings itself,
          // as on the WebApp; old links (and notifications) still land there.
          GoRoute(
            path: '/settings/preferences',
            redirect: (_, _) => '/settings',
          ),
          GoRoute(
            path: '/settings/security',
            builder: (_, _) => const SecurityPage(),
          ),
          GoRoute(
            path: '/settings/blocked',
            builder: (_, _) => const BlockedAccountsPage(),
          ),
          GoRoute(
            path: '/settings/moderation',
            builder: (_, _) => const ModerationDecisionsPage(),
          ),
          GoRoute(
            path: '/settings/password',
            builder: (_, _) => const PasswordPage(),
          ),
          GoRoute(
            path: '/settings/2fa',
            builder: (_, _) => const TwoFactorPage(),
          ),
          GoRoute(
            path: '/settings/sessions',
            builder: (_, _) => const SessionsPage(),
          ),
          GoRoute(
            path: '/settings/deletion',
            builder: (_, _) => const DeletionPage(),
          ),
        ],
      ),
    ],
  );
}

class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.path,
    required this.child,
    this.navigationShell,
  });
  final String path;
  final Widget child;
  final StatefulNavigationShell? navigationShell;
  static const destinations = [
    // UX-4 Batch C (S9): the shared primary labels, the same on the WebApp and
    // in the drawer below. Routes are unchanged.
    ('/feed', 'Den', Icons.home_outlined, Icons.home_rounded),
    ('/clans', 'Clans', Icons.groups_outlined, Icons.groups_rounded),
    (
      '/messages',
      'Chat',
      Icons.chat_bubble_outline_rounded,
      Icons.chat_bubble_rounded,
    ),
    ('/events', 'Gatherings', Icons.event_outlined, Icons.event_rounded),
    ('/merch', 'Gear', Icons.shopping_bag_outlined, Icons.shopping_bag_rounded),
  ];

  // UX-4D: the Chat screen is headed with its tab's name, as on the WebApp.
  String get title => switch (path) {
    '/clans' => 'Clans',
    '/messages' => 'Chat',
    '/events' => 'Gatherings',
    '/merch' => 'Pack Gear',
    _ => '',
  };

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final _scaffold = GlobalKey<ScaffoldState>();
  bool _drawerOpen = false;

  /// The shared hide/reveal signal for the Den top bar and the dock.
  final _nav = ImmersiveNavController();

  @override
  void didUpdateWidget(AppShell old) {
    super.didUpdateWidget(old);
    // Any change of page (a tab, or a page within one) shows the chrome.
    if (old.path != widget.path) _nav.reveal();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Nothing hides while a screen reader is on.
    _nav.screenReader = MediaQuery.accessibleNavigationOf(context);
  }

  @override
  void dispose() {
    _nav.dispose();
    super.dispose();
  }

  String get path => widget.path;
  Widget get child => widget.child;
  StatefulNavigationShell? get navigationShell => widget.navigationShell;
  String get title => widget.title;

  bool get _offDen =>
      navigationShell != null && navigationShell!.currentIndex != 0;

  // A stable reference: BackButtonListener re-registers when it changes.
  Future<bool> _onBackButton() async => _handleBack();

  /// UX-4D: Android Back on the shell, in order. Returns whether it was
  /// handled here; otherwise the router's normal pop runs.
  ///  1. Something above this shell (a pushed page, dialog or sheet) is
  ///     handled by the router, as before.
  ///  2. An open drawer closes.
  ///  3. A page or sheet inside the current tab pops, as before.
  ///  4. On a primary tab other than Den, Back returns to Den (keeping Den's
  ///     state). On Den, Back is left to the system, which closes the app.
  bool _handleBack() {
    if (!mounted) return false;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    final scaffold = _scaffold.currentState;
    if (scaffold != null && scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
      return true;
    }
    if (GoRouter.maybeOf(context)?.canPop() ?? false) return false;
    if (_offDen) {
      navigationShell!.goBranch(0);
      return true;
    }
    return false;
  }

  /// The shell's top bar: fixed above the page, or for Den ([den]) the same
  /// bar floating inside the feed's scroll, below the status bar.
  PreferredSizeWidget _appBar(
    BuildContext c, {
    required bool primary,
    bool den = false,
  }) {
    final scheme = Theme.of(c).colorScheme;
    final titledPrimary = primary && path != '/feed' && title.isNotEmpty;
    final compactTitle = titledPrimary && MediaQuery.sizeOf(c).width < 360;
    return AppBar(
      primary: !den,
      leading: !primary && c.canPop()
          ? BackButton(onPressed: () => c.pop())
          : null,
      // UX-4D: on a narrow phone (under 360 dp) a titled tab page trims only
      // padding: the leading slot to its 48 dp button, the title gaps and
      // the trailing spacer, so "Gatherings" fits whole. Every action and
      // its 48 dp target is kept.
      leadingWidth: compactTitle ? 48 : null,
      titleSpacing: compactTitle ? 4 : (titledPrimary ? 16 : 0),
      title: titledPrimary ? ShellTitle(title) : const BrandWordmark(width: 104),
      actions: [
        IconButton(
          tooltip: path == '/messages' ? 'Search chats' : 'Find members',
          onPressed: () =>
              path == '/messages' ? searchConversations(c) : c.push('/search'),
          icon: const Icon(Icons.search_rounded, size: 22),
        ),
        if (path != '/messages') const NotificationBell(),
        if (path != '/messages')
          IconButton(
            tooltip: 'Settings',
            onPressed: () => c.push('/settings'),
            icon: const Icon(Icons.settings_outlined, size: 22),
          ),
        SizedBox(width: compactTitle ? 0 : 6),
      ],
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Container(
          height: 1,
          color: scheme.outlineVariant.withValues(alpha: .22),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext c) {
    final primary = navigationShell != null;
    final postEditor =
        path == '/posts/new' || RegExp(r'^/posts/[^/]+/edit$').hasMatch(path);
    if (postEditor) return Scaffold(body: SafeArea(child: child));

    // Den is immersive: its top bar floats inside the feed's own scroll (see
    // FeedTimeline) and the feed runs behind the floating dock.
    final den = primary && path == '/feed';
    final dark = Theme.of(c).brightness == Brightness.dark;
    final scaffold = Scaffold(
      key: _scaffold,
      onDrawerChanged: (open) => setState(() => _drawerOpen = open),
      appBar: den ? null : _appBar(c, primary: primary),
      extendBody: den,
      floatingActionButton: path == '/messages'
          ? FloatingActionButton(
              tooltip: 'New message',
              onPressed: () => c.push('/messages/new'),
              child: const Icon(Icons.add_rounded),
            )
          : null,
      drawer: TwonDrawer(path: path),
      body: primary
          ? ImmersiveNav(
              controller: _nav,
              topBar: (c) => _appBar(c, primary: true, den: true),
              // Without the app bar the status bar keeps Den's background
              // and the icons the theme's contrast.
              child: AnnotatedRegion<SystemUiOverlayStyle>(
                value: (dark
                        ? SystemUiOverlayStyle.light
                        : SystemUiOverlayStyle.dark)
                    .copyWith(statusBarColor: Colors.transparent),
                child: SafeArea(top: den, bottom: false, child: child),
              ),
            )
          : SafeArea(top: false, bottom: true, child: child),
      bottomNavigationBar: primary
          ? FloatingDock(
              controller: _nav,
              child: SocialBottomBar(
                selectedIndex: navigationShell!.currentIndex,
                onSelect: (index) {
                  HapticFeedback.selectionClick();
                  _nav.reveal();
                  navigationShell!.goBranch(index);
                },
              ),
            )
          : null,
    );
    // UX-4D: Back is claimed (so Android, including predictive Back, hands it
    // to the app) only while it has something to do here: an open drawer, or
    // a primary tab other than Den. On Den it is left to the system.
    final guarded = PopScope(
      canPop: !(_drawerOpen || _offDen),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleBack();
      },
      child: scaffold,
    );
    // Takes Back before the router does, so an open drawer closes rather than
    // the page beneath it popping.
    if (Router.maybeOf(c)?.backButtonDispatcher == null) return guarded;
    return BackButtonListener(
      onBackButtonPressed: _onBackButton,
      child: guarded,
    );
  }
}

/// UX-4D: a top-level page title that keeps its whole word. At the theme size
/// when it fits; on a narrow bar or with large text it eases down only as far
/// as it must, never below [minEffectiveSize] logical pixels as rendered. Only
/// past that floor would it ellipsise (see the UX-4D report).
class ShellTitle extends StatelessWidget {
  const ShellTitle(this.text, {super.key});
  final String text;
  static const double minEffectiveSize = 16;

  @override
  Widget build(BuildContext c) {
    final style = DefaultTextStyle.of(c).style;
    final scaler = MediaQuery.textScalerOf(c);
    final direction = Directionality.of(c);
    return Semantics(
      header: true,
      child: LayoutBuilder(
        builder: (c, box) {
          double widthAt(double size) {
            final painter = TextPainter(
              text: TextSpan(
                text: text,
                style: style.copyWith(fontSize: size),
              ),
              textDirection: direction,
              textScaler: scaler,
              maxLines: 1,
            )..layout();
            final w = painter.width;
            painter.dispose();
            return w;
          }

          var size = style.fontSize ?? 20;
          while (box.maxWidth.isFinite &&
              widthAt(size) > box.maxWidth &&
              scaler.scale(size - .5) >= minEffectiveSize) {
            size -= .5;
          }
          return Text(
            text,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: style.copyWith(fontSize: size),
          );
        },
      ),
    );
  }
}

/// How the liquid-pill bar fits the user's screen and text size, worked out
/// once for the longest label so the bar never changes shape between tabs:
/// the decorative padding (reduced first when room is short), the label size
/// and lines, each label's width, and the track height.
@immutable
class PillNavLayout {
  const PillNavLayout({
    required this.margin,
    required this.inset,
    required this.pad,
    this.gap = SocialBottomBar.iconGap,
    required this.fontSize,
    required this.lines,
    required this.labelWidths,
    required this.trackHeight,
  });

  /// Space around the bar, and the navy space between its side edges and
  /// the tabs (so the selected pill never touches the bar at either end).
  final double margin, inset;

  /// The pill's horizontal padding around the icon and label, and the gap
  /// between them.
  final double pad, gap;

  /// The label size before text scaling, and each label's lines.
  final double fontSize;
  final List<List<String>> lines;

  /// Each label's drawn width (its widest line), at the user's text size.
  final List<double> labelWidths;

  /// The tabs' height (their touch targets) and, inside it, the selected
  /// pill's: [SocialBottomBar.pillInset] of navy above and below it.
  final double trackHeight;
  double get pillHeight => trackHeight - 2 * SocialBottomBar.pillInset;
  double get pillRadius => math.min(SocialBottomBar.pillRadius, pillHeight / 2);
  int get maxLines => lines.fold(1, (m, l) => math.max(m, l.length));
}

/// The bottom navigation: five tabs; inactive ones show their icon only, the
/// selected one its icon and label inside a compact crimson pill, inset in the
/// navy bar with navy space on every side.
///
/// One ~200 ms animation drives every change. Each tab has a reveal value
/// (0 = icon only, 1 = icon and label) that eases towards its target, so the
/// old label fades out while the new one fades in; the other icons share the
/// rest of the width evenly. The pill glides from where it is to the new tab,
/// both edges together (no stretch, no bounce). A tap during a change starts
/// from wherever things are, never from a jump. Reduced motion makes every
/// change immediate. The tabs themselves are untouched:
/// only this bar repaints.
class SocialBottomBar extends StatefulWidget {
  const SocialBottomBar({
    super.key,
    required this.selectedIndex,
    required this.onSelect,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelect;

  /// Every tab keeps at least a 48 dp touch target.
  static const double minTabWidth = 48;
  static const double iconSize = 22;
  static const double iconGap = 8;

  /// Navy space above and below the selected pill.
  static const double pillInset = 8;

  /// The pill's padding above and below its icon or label.
  static const double pillPadV = 9;
  static const double pillRadius = 18;

  /// The label as drawn (before the user's text scaling).
  static const double labelSize = 13;

  /// With large text a label is never eased below this size as rendered; past
  /// it, it ellipsises (its full name stays in the tab's semantics and tooltip).
  static const double minEffectiveLabelSize = 14;

  /// Where a long label may break onto a second line, as a hyphenated word.
  static const Map<String, List<String>> labelBreaks = {
    'Gatherings': ['Gather-', 'ings'],
  };

  static TextStyle labelStyle(double fontSize) => TextStyle(
    fontSize: fontSize,
    height: 1.15,
    fontWeight: FontWeight.w700,
    letterSpacing: .1,
  );

  /// Decorative spacing, roomiest first: (margin, side inset, pill padding,
  /// icon-label gap). The last is only for 320 dp phones and large text,
  /// where it keeps "Gatherings" on one line beside four 48 dp tabs.
  static const _chrome = [
    (12.0, 12.0, 16.0, iconGap),
    (10.0, 10.0, 14.0, iconGap),
    (6.0, 8.0, 12.0, iconGap),
    (4.0, 6.0, 10.0, 6.0),
    (2.0, 5.0, 6.0, 6.0),
  ];

  static double _textWidth(
    String text,
    double size,
    TextScaler scaler,
    TextStyle base,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: base.merge(labelStyle(size))),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  /// In order of preference, for the longest label at [width] dp:
  /// 1. the roomiest padding that fits it whole on one line at the user's size;
  /// 2. the tightest padding, with long labels on two lines ([labelBreaks]);
  /// 3. then labels eased down together, never below [minEffectiveLabelSize]
  ///    as rendered; 4. past that floor, an ellipsis.
  /// The other four tabs always keep their 48 dp.
  @visibleForTesting
  static PillNavLayout layoutFor(
    List<String> labels,
    TextScaler scaler,
    double width, {
    TextStyle base = const TextStyle(),
  }) {
    // The bar's 1 dp border on each side, too.
    double room((double, double, double, double) c) =>
        width -
        2 * (c.$1 + c.$2 + 1) -
        (labels.length - 1) * minTabWidth -
        2 * c.$3 -
        iconSize -
        c.$4;
    double widest(List<List<String>> lines, double size) => lines
        .expand((l) => l)
        .map((l) => _textWidth(l, size, scaler, base))
        .fold(0.0, math.max);
    PillNavLayout make(
      (double, double, double, double) chrome,
      double size,
      List<List<String>> lines,
    ) {
      final widths = [
        for (final l in lines)
          l.map((x) => _textWidth(x, size, scaler, base)).fold(0.0, math.max),
      ];
      final maxLines = lines.fold(1, (m, l) => math.max(m, l.length));
      final line = scaler.scale(size) * 1.15;
      final content = math.max(iconSize, maxLines * line);
      return PillNavLayout(
        margin: chrome.$1,
        inset: chrome.$2,
        pad: chrome.$3,
        gap: chrome.$4,
        fontSize: size,
        lines: lines,
        labelWidths: [
          for (final w in widths)
            math.min(w, room(chrome)),
        ],
        trackHeight: (content + 2 * (pillPadV + pillInset)).ceilToDouble(),
      );
    }

    final single = [
      for (final l in labels) [l],
    ];
    for (final chrome in _chrome) {
      if (widest(single, labelSize) <= room(chrome)) {
        return make(chrome, labelSize, single);
      }
    }
    final tight = _chrome.last;
    final broken = [
      for (final l in labels) labelBreaks[l] ?? [l],
    ];
    var size = labelSize;
    while (widest(broken, size) > room(tight) &&
        scaler.scale(size - .25) >= minEffectiveLabelSize) {
      size -= .25;
    }
    return make(tight, size, broken);
  }

  /// Tab widths for the given reveal values: a tab showing (part of) its label
  /// gets exactly the room for it; the rest share what is left equally.
  @visibleForTesting
  static List<double> slotWidths(
    List<double> reveal,
    PillNavLayout layout,
    double track,
  ) {
    final n = reveal.length;
    final out = List<double>.filled(n, 0);
    var used = 0.0, free = 0;
    for (var i = 0; i < n; i++) {
      if (reveal[i] <= 0) {
        free++;
        continue;
      }
      out[i] = math.max(
        minTabWidth,
        2 * layout.pad +
            iconSize +
            reveal[i] * (layout.gap + layout.labelWidths[i]),
      );
      used += out[i];
    }
    final share = free == 0 ? 0.0 : math.max(minTabWidth, (track - used) / free);
    for (var i = 0; i < n; i++) {
      if (reveal[i] <= 0) out[i] = share;
    }
    return out;
  }

  @override
  State<SocialBottomBar> createState() => _SocialBottomBarState();
}

class _SocialBottomBarState extends State<SocialBottomBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _move = AnimationController(
    vsync: this,
    value: 1,
  );
  late List<double> _from = _targets(widget.selectedIndex);

  /// The pill's horizontal edges when the current change began (null before
  /// the first change: it simply sits under its tab).
  (double, double)? _pillFrom;
  (double, double) _pillNow = (0, 0);

  List<double> _targets(int selected) => [
    for (var i = 0; i < AppShell.destinations.length; i++)
      i == selected ? 1.0 : 0.0,
  ];

  double get _t => Curves.easeOutCubic.transform(_move.value);

  List<double> _reveal() {
    final to = _targets(widget.selectedIndex);
    return [for (var i = 0; i < to.length; i++) _from[i] + (to[i] - _from[i]) * _t];
  }

  @override
  void didUpdateWidget(SocialBottomBar old) {
    super.didUpdateWidget(old);
    if (old.selectedIndex == widget.selectedIndex) return;
    // Start from what is on screen now (also mid-change after a quick tap).
    final to = _targets(old.selectedIndex);
    _from = [for (var i = 0; i < to.length; i++) _from[i] + (to[i] - _from[i]) * _t];
    _pillFrom = _pillNow;
    _move.duration = TwonMotion.of(context, TwonMotion.base);
    _move.forward(from: 0);
  }

  @override
  void dispose() {
    _move.dispose();
    super.dispose();
  }

  /// The pill's edges at this frame: both ease together from where they
  /// began to the selected tab's slot.
  (double, double) _pill(double left, double right) {
    final from = _pillFrom;
    if (from == null || _move.value >= 1) return (left, right);
    final t = _t;
    final l = from.$1 + (left - from.$1) * t;
    final r = from.$2 + (right - from.$2) * t;
    return (l, math.max(r, l));
  }

  @override
  Widget build(BuildContext c) {
    final dark = Theme.of(c).brightness == Brightness.dark;
    final count = AppShell.destinations.length;
    final scaler = MediaQuery.textScalerOf(c);
    final labels = [for (final d in AppShell.destinations) d.$2];
    final screen = MediaQuery.sizeOf(c).width;
    final layout = SocialBottomBar.layoutFor(
      labels,
      scaler,
      screen,
      base: DefaultTextStyle.of(c).style,
    );
    // The floating dock is navy in both themes: it sits over the feed.
    const muted = Color(0xffa9bdd6);
    // Concentric with the pill: its radius plus the navy around it.
    final radius = layout.pillRadius + SocialBottomBar.pillInset;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(layout.margin, 6, layout.margin, 8),
        child: DecoratedBox(
          key: const ValueKey('nav-bar'),
          decoration: BoxDecoration(
            color: TwonPalette.navy,
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: TwonPalette.moonBlue.withValues(alpha: dark ? .18 : .26),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: dark ? .32 : .18),
                blurRadius: 18,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Padding(
            // Inside the 1 dp border (a border doesn't pad its child).
            padding: EdgeInsets.symmetric(
              horizontal: layout.inset + 1,
              vertical: 1,
            ),
            child: LayoutBuilder(
              builder: (c, box) => SizedBox(
                height: layout.trackHeight,
                child: AnimatedBuilder(
                  animation: _move,
                  builder: (c, _) {
                    final reveal = _reveal();
                    final slots = SocialBottomBar.slotWidths(
                      reveal,
                      layout,
                      box.maxWidth,
                    );
                    final lefts = <double>[];
                    var x = 0.0;
                    for (final w in slots) {
                      lefts.add(x);
                      x += w;
                    }
                    // The pill glides to where the selected tab ends up (the
                    // tabs ease there on the same curve), so it never dips.
                    final sel = widget.selectedIndex;
                    final end = SocialBottomBar.slotWidths(
                      _targets(sel),
                      layout,
                      box.maxWidth,
                    );
                    final endLeft = end.take(sel).fold(0.0, (a, b) => a + b);
                    _pillNow = _pill(endLeft, endLeft + end[sel]);
                    return Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned(
                          key: const ValueKey('nav-pill'),
                          left: _pillNow.$1,
                          width: _pillNow.$2 - _pillNow.$1,
                          top: SocialBottomBar.pillInset,
                          bottom: SocialBottomBar.pillInset,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(
                                layout.pillRadius,
                              ),
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  TwonPalette.crimson,
                                  Color.lerp(
                                    TwonPalette.crimson,
                                    TwonPalette.navy,
                                    .38,
                                  )!,
                                ],
                              ),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: .10),
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: TwonPalette.crimson.withValues(
                                    alpha: dark ? .28 : .22,
                                  ),
                                  blurRadius: 12,
                                  offset: const Offset(0, 3),
                                ),
                              ],
                            ),
                          ),
                        ),
                        // UX-4D: tab semantics as Material's NavigationBar
                        // gives them: a tab bar of tabs, each one node with its
                        // name once (shown or not), selected state and position.
                        Positioned.fill(
                          child: Semantics(
                            role: SemanticsRole.tabBar,
                            container: true,
                            explicitChildNodes: true,
                            child: Stack(
                              children: [
                                for (var i = 0; i < count; i++)
                                  Positioned(
                                    left: lefts[i],
                                    width: slots[i],
                                    top: 0,
                                    bottom: 0,
                                    child: _tab(c, i, reveal[i], layout, muted),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tab(
    BuildContext c,
    int i,
    double reveal,
    PillNavLayout layout,
    Color muted,
  ) {
    final item = AppShell.destinations[i];
    final selected = i == widget.selectedIndex;
    final count = AppShell.destinations.length;
    // The label shows only in the second half of its growth (and leaves in
    // the first half of its contraction), so it never draws squeezed.
    final label = ((reveal - .5) / .5).clamp(0.0, 1.0);
    final ink = Color.lerp(muted, Colors.white, reveal)!;
    return MergeSemantics(
      child: Semantics(
        role: SemanticsRole.tab,
        button: true,
        selected: selected,
        label: item.$2,
        hint: MaterialLocalizations.of(
          c,
        ).tabLabel(tabIndex: i + 1, tabCount: count),
        child: Tooltip(
          message: item.$2,
          excludeFromSemantics: true,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey('tab-${item.$1}'),
              customBorder: const StadiumBorder(),
              // No ripple or press highlight: the pill's move is the
              // feedback. A keyboard focus ring is kept for accessibility.
              splashFactory: NoSplash.splashFactory,
              highlightColor: Colors.transparent,
              overlayColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.focused)
                    ? Colors.white.withValues(alpha: .12)
                    : Colors.transparent,
              ),
              onTap: () {
                // Re-tapping the live tab is a no-op rather than a
                // re-navigation. The haptic lives in AppShell.
                if (selected) return;
                widget.onSelect(i);
              },
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      reveal > .5 ? item.$4 : item.$3,
                      size: SocialBottomBar.iconSize,
                      color: ink,
                    ),
                    if (reveal > 0) ...[
                      SizedBox(width: layout.gap * reveal),
                      ClipRect(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          widthFactor: reveal,
                          child: Opacity(
                            opacity: label,
                            child: ExcludeSemantics(
                              child: SizedBox(
                                width: layout.labelWidths[i],
                                child: Text(
                                  layout.lines[i].join('\n'),
                                  maxLines: layout.lines[i].length,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: SocialBottomBar.labelStyle(
                                    layout.fontSize,
                                  ).copyWith(color: Colors.white),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class TwonDrawer extends StatefulWidget {
  const TwonDrawer({super.key, required this.path});
  final String path;
  @override
  State<TwonDrawer> createState() => _TwonDrawerState();
}

class _TwonDrawerState extends State<TwonDrawer>
    with SingleTickerProviderStateMixin {
  /// One ticker drives the whole cascade: each row animates its own slice of
  /// this controller rather than owning a separate animation.
  late final AnimationController _reveal = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    // Read here, not initState: MediaQuery is inherited and cannot be looked
    // up while this element is still building.
    if (MediaQuery.disableAnimationsOf(context)) {
      _reveal.value = 1;
    } else {
      _reveal.forward();
    }
  }

  @override
  void dispose() {
    _reveal.dispose();
    super.dispose();
  }

  /// Fades and slides one row in, offset by its position so the drawer
  /// cascades instead of appearing all at once.
  Widget _enter(int index, Widget child) {
    final start = (index * 0.05).clamp(0.0, 0.4);
    final curve = CurvedAnimation(
      parent: _reveal,
      curve: Interval(
        start,
        (start + 0.6).clamp(0.0, 1.0),
        curve: Curves.easeOutCubic,
      ),
    );
    return AnimatedBuilder(
      animation: curve,
      child: child,
      builder: (context, kid) => Opacity(
        opacity: curve.value,
        child: Transform.translate(
          offset: Offset(-20 * (1 - curve.value), 0),
          child: kid,
        ),
      ),
    );
  }

  void navigate(BuildContext c, String target) {
    Navigator.pop(c);
    if (widget.path == target) return;
    if (AppShell.destinations.any((d) => d.$1 == target)) {
      c.go(target);
    } else {
      c.push(target);
    }
  }

  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    // Position counter for the cascade, consumed in build order.
    var step = 0;
    Widget enter(Widget child) => _enter(step++, child);

    return Drawer(
      width: MediaQuery.sizeOf(c).width.clamp(0, 350) - 20,
      backgroundColor: Theme.of(c).scaffoldBackgroundColor,
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            enter(
              Row(
                children: [
                  const Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: BrandWordmark(width: 112),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close menu',
                    onPressed: () => Navigator.pop(c),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            enter(
              BlocBuilder<AuthCubit, AuthState>(
                builder: (_, s) => Material(
                  color: scheme.primary.withValues(alpha: .08),
                  borderRadius: BorderRadius.circular(22),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(22),
                    onTap: () => navigate(c, '/profile'),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          MemberAvatar(s.user ?? {}, radius: 27),
                          const SizedBox(width: 13),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${s.user?['fullName'] ?? 'Pack member'}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 16,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '@${s.user?['handle'] ?? ''}',
                                  style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Icon(Icons.chevron_right_rounded),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 22),
            enter(_label(c, 'Community')),
            for (final d in AppShell.destinations.where(
              (d) => d.$1 != '/merch',
            ))
              enter(
                // UX-4 Batch C (S9): the same names as the bottom bar.
                _item(c, d.$1, d.$2, d.$3),
              ),
            enter(
              _item(
                c,
                '/notifications',
                'Your Signals',
                Icons.notifications_none_rounded,
              ),
            ),
            const SizedBox(height: 14),
            enter(_label(c, 'Discover')),
            enter(
              _group(c, 'Gear', Icons.shopping_bag_outlined, [
                ('/merch', 'Shop & basket', Icons.storefront_outlined),
                ('/orders', 'My orders', Icons.receipt_long_outlined),
                ('/lookbook', 'Lookbook', Icons.photo_library_outlined),
              ]),
            ),
            const SizedBox(height: 14),
            enter(
              _group(c, 'Pack Points', Icons.military_tech_outlined, [
                ('/points', 'Points & rankings', Icons.leaderboard_outlined),
              ]),
            ),
            const SizedBox(height: 14),
            enter(_label(c, 'Account')),
            enter(
              _group(c, 'Settings & privacy', Icons.settings_outlined, [
                ('/settings', 'All settings', Icons.tune_rounded),
                ('/settings/security', 'Security', Icons.lock_outline_rounded),
                (
                  '/settings/blocked',
                  'Blocked accounts',
                  Icons.person_off_outlined,
                ),
              ]),
            ),
            enter(
              _item(
                c,
                '/verification',
                'Identity verification',
                Icons.verified_outlined,
              ),
            ),
            enter(
              _item(
                c,
                '/support',
                'Help & support',
                Icons.support_agent_rounded,
              ),
            ),
            const SizedBox(height: 20),
            enter(
              ActionButton(
                label: 'Sign out',
                icon: Icons.logout_rounded,
                tonal: true,
                confirmation: 'Sign out of this device?',
                action: () => c.read<AuthCubit>().logout(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _label(BuildContext c, String label) => Padding(
    padding: const EdgeInsets.only(left: 12, bottom: 8),
    child: Text(
      label,
      style: TextStyle(
        color: Theme.of(c).colorScheme.onSurfaceVariant,
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: .3,
      ),
    ),
  );
  Widget _item(
    BuildContext c,
    String target,
    String label,
    IconData icon,
  ) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: ListTile(
      minTileHeight: 52,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      selected: widget.path == target,
      selectedTileColor: Theme.of(c).colorScheme.primary.withValues(alpha: .12),
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: Theme.of(
            c,
          ).colorScheme.surfaceContainer.withValues(alpha: .65),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, size: 20),
      ),
      title: Text(
        label,
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
      onTap: () => navigate(c, target),
    ),
  );
  Widget _group(
    BuildContext c,
    String title,
    IconData icon,
    List<(String, String, IconData)> entries,
  ) => Theme(
    data: Theme.of(c).copyWith(dividerColor: Colors.transparent),
    child: ExpansionTile(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      collapsedShape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
      ),
      backgroundColor: Theme.of(c).colorScheme.surface,
      collapsedBackgroundColor: Theme.of(c).colorScheme.surface,
      leading: Icon(icon, size: 23),
      title: Text(
        title,
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
      ),
      initiallyExpanded: entries.any((e) => widget.path == e.$1),
      children: entries
          .map(
            (d) => Padding(
              padding: const EdgeInsets.only(left: 12),
              child: _item(c, d.$1, d.$2, d.$3),
            ),
          )
          .toList(),
    ),
  );
}

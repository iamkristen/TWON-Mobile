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
          GoRoute(
            path: '/settings/preferences',
            builder: (_, _) => const PreferencesPage(),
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

  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final primary = navigationShell != null;
    final titledPrimary = primary && path != '/feed' && title.isNotEmpty;
    final compactTitle = titledPrimary && MediaQuery.sizeOf(c).width < 360;
    final postEditor =
        path == '/posts/new' || RegExp(r'^/posts/[^/]+/edit$').hasMatch(path);
    if (postEditor) return Scaffold(body: SafeArea(child: child));

    final scaffold = Scaffold(
      key: _scaffold,
      onDrawerChanged: (open) => setState(() => _drawerOpen = open),
      appBar: AppBar(
        leading: !primary && c.canPop()
            ? BackButton(onPressed: () => c.pop())
            : null,
        // UX-4D: on a narrow phone (under 360 dp) a titled tab page trims only
        // padding: the leading slot to its 48 dp button, the title gaps and
        // the trailing spacer, so "Gatherings" fits whole. Every action and
        // its 48 dp target is kept.
        leadingWidth: compactTitle ? 48 : null,
        titleSpacing: compactTitle ? 4 : (titledPrimary ? 16 : 0),
        title: titledPrimary
            ? ShellTitle(title)
            : const BrandWordmark(width: 104),
        actions: [
          IconButton(
            tooltip: path == '/messages' ? 'Search chats' : 'Find members',
            onPressed: () => path == '/messages'
                ? searchConversations(c)
                : c.push('/search'),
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
      ),
      floatingActionButton: path == '/messages'
          ? FloatingActionButton(
              tooltip: 'New message',
              onPressed: () => c.push('/messages/new'),
              child: const Icon(Icons.add_rounded),
            )
          : null,
      drawer: TwonDrawer(path: path),
      body: SafeArea(top: false, bottom: !primary, child: child),
      bottomNavigationBar: primary
          ? SocialBottomBar(
              selectedIndex: navigationShell!.currentIndex,
              onSelect: (index) {
                HapticFeedback.selectionClick();
                navigationShell!.goBranch(index);
              },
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

/// A11Y-FINAL (R1): how the bottom bar draws its labels at the user's text
/// size: one font size for every label (before text scaling), each label's
/// lines, and the tab widths.
@immutable
class NavLabelFit {
  const NavLabelFit({
    required this.fontSize,
    required this.lines,
    required this.slots,
  });
  final double fontSize;
  final List<List<String>> lines;
  final List<double> slots;
  int get maxLines => lines.fold(1, (m, l) => math.max(m, l.length));
}

class SocialBottomBar extends StatelessWidget {
  const SocialBottomBar({
    super.key,
    required this.selectedIndex,
    required this.onSelect,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelect;

  /// Fixed so the sliding pill has a stable track to travel along; the tab
  /// content is laid out to fit exactly this height.
  static const double _trackHeight = 54;

  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final reduceMotion = MediaQuery.disableAnimationsOf(c);
    // Shared Wolf motion: the same duration and easing as page transitions
    // and buttons, so the pill glides rather than bounces.
    final duration = TwonMotion.of(c, TwonMotion.slow);
    final curve = reduceMotion ? Curves.linear : TwonMotion.curve;
    final spring = curve;

    final count = AppShell.destinations.length;
    final labelStyle = TextStyle(fontSize: 12, height: 1.1);

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Container(
          decoration: BoxDecoration(
            color: scheme.surface,
            borderRadius: BorderRadius.circular(26),
            border: Border.all(
              color: Theme.of(c).brightness == Brightness.dark
                  ? TwonPalette.moonBlue.withValues(alpha: .18)
                  : scheme.outlineVariant.withValues(alpha: .45),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(
                  alpha: Theme.of(c).brightness == Brightness.dark
                      ? 0.15
                      : 0.04,
                ),
                blurRadius: 18,
                offset: const Offset(0, -2),
              ),
            ],
          ),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: LayoutBuilder(
            builder: (c, constraints) {
              // UX-4 Batch C: each label keeps its full word. Tabs are equal while
              // every label fits; otherwise a tab gets the width its label needs.
              // A11Y-FINAL (R1): with large text a long label breaks onto two
              // lines, then the labels ease down together to the floor, and the
              // track grows to hold them (see [fitLabels]).
              final textScaler = MediaQuery.textScalerOf(c);
              final fit = fitLabels(
                [for (final d in AppShell.destinations) d.$2],
                labelStyle,
                textScaler,
                constraints.maxWidth,
              );
              final slots = fit.slots;
              var pillLeft = 0.0;
              for (var i = 0; i < selectedIndex; i++) {
                pillLeft += slots[i];
              }
              return SizedBox(
                height: trackHeightFor(fit, textScaler),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // One pill that slides across the whole bar, instead of five
                    // independent backgrounds fading in place.
                    AnimatedPositioned(
                      key: const ValueKey('nav-pill'),
                      duration: duration,
                      curve: spring,
                      left: pillLeft,
                      width: slots[selectedIndex],
                      top: 0,
                      bottom: 0,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: scheme.primary.withValues(alpha: .13),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: scheme.primary.withValues(alpha: .18),
                            ),
                          ),
                        ),
                      ),
                    ),
                    // UX-4D: tab semantics as Material's NavigationBar gives
                    // them: a tab bar of tabs, each one node announcing its
                    // name once, its selected state and its position. The
                    // tooltip stays visual (it repeated the name before).
                    Semantics(
                      role: SemanticsRole.tabBar,
                      container: true,
                      explicitChildNodes: true,
                      child: Row(
                        children: List.generate(count, (i) {
                          final item = AppShell.destinations[i];
                          final selected = i == selectedIndex;
                          return SizedBox(
                            width: slots[i],
                            child: MergeSemantics(
                              child: Semantics(
                                role: SemanticsRole.tab,
                                button: true,
                                selected: selected,
                                // The whole name, even when it is drawn on two
                                // lines ("Gather-" / "ings") or cut short.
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
                                      borderRadius: BorderRadius.circular(20),
                                      onTap: () {
                                        // Re-tapping the live tab is a no-op rather
                                        // than a re-navigation. The haptic lives in
                                        // AppShell, which owns the branch switching.
                                        if (selected) return;
                                        onSelect(i);
                                      },
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          AnimatedScale(
                                            scale: selected ? 1.1 : 1,
                                            duration: duration,
                                            curve: spring,
                                            child: Icon(
                                              selected ? item.$4 : item.$3,
                                              size: 23,
                                              color: selected
                                                  ? scheme.primary
                                                  : scheme.onSurfaceVariant,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          // AnimatedDefaultTextStyle so the weight and
                                          // colour cross-fade instead of snapping.
                                          AnimatedDefaultTextStyle(
                                            duration: duration,
                                            curve: curve,
                                            style: labelStyle.copyWith(
                                              fontWeight: selected
                                                  ? FontWeight.w800
                                                  : FontWeight.w500,
                                              color: selected
                                                  ? scheme.primary
                                                  : scheme.onSurfaceVariant,
                                            ),
                                            child: ExcludeSemantics(
                                              child: Text(
                                                fit.lines[i].join('\n'),
                                                // Applied at once, not cross-faded: a
                                                // text-size change must never pass
                                                // through sizes the track was not
                                                // measured for.
                                                style: TextStyle(
                                                  fontSize: fit.fontSize,
                                                ),
                                                maxLines: fit.lines[i].length,
                                                textAlign: TextAlign.center,
                                                overflow: TextOverflow.ellipsis,
                                              ),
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
                        }),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  /// The width a tab needs to show its whole label (at the selected weight, the
  /// widest), plus a little breathing room, at the user's text size.
  @visibleForTesting
  static double labelSlotWidth(
    String label,
    TextStyle style,
    TextScaler textScaler,
  ) {
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: style.copyWith(fontWeight: FontWeight.w800),
      ),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width + 10;
  }

  /// Where a label may break onto a second line, as a hyphenated word. Only
  /// labels too long for a narrow tab need one.
  static const Map<String, List<String>> labelBreaks = {
    'Gatherings': ['Gather-', 'ings'],
  };

  /// The narrowest a tab may be: a 48 dp touch target.
  static const double minTabWidth = 48;

  /// Labels never ease below this rendered size; past it they ellipsise (the
  /// full name stays in the tab's semantics and tooltip).
  static const double minEffectiveLabelSize = 14;

  /// A11Y-FINAL (R1): in order of preference,
  /// 1. every label whole on one line at the user's size (unchanged behaviour);
  /// 2. long labels on two lines ([labelBreaks]), still at the user's size;
  /// 3. then all labels eased down together, only as far as they must and never
  ///    below [minEffectiveLabelSize] as rendered;
  /// 4. past that floor, equal tabs and an ellipsis, as before.
  @visibleForTesting
  static NavLabelFit fitLabels(
    List<String> labels,
    TextStyle style,
    TextScaler textScaler,
    double total,
  ) {
    // Every tab keeps at least a 48 dp touch target, however short its label.
    double need(List<String> lines, double size) => lines
        .map(
          (l) => labelSlotWidth(l, style.copyWith(fontSize: size), textScaler),
        )
        .fold(minTabWidth, math.max);
    bool fits(List<double> needs) => needs.fold(0.0, (a, b) => a + b) <= total;

    final base = style.fontSize ?? 12;
    final single = [
      for (final l in labels) [l],
    ];
    var needs = [for (final l in single) need(l, base)];
    if (fits(needs)) {
      return NavLabelFit(
        fontSize: base,
        lines: single,
        slots: slotWidths(needs, total),
      );
    }
    final broken = [
      for (final l in labels) labelBreaks[l] ?? [l],
    ];
    var size = base;
    while (true) {
      needs = [for (final l in broken) need(l, size)];
      if (fits(needs) || textScaler.scale(size - .25) < minEffectiveLabelSize) {
        return NavLabelFit(
          fontSize: size,
          lines: broken,
          slots: slotWidths(needs, total),
        );
      }
      size -= .25;
    }
  }

  /// The track holds the icon, the gap and every label line; never shorter
  /// than the usual track, so normal text sizes look exactly as before.
  @visibleForTesting
  static double trackHeightFor(NavLabelFit fit, TextScaler textScaler) {
    final line = textScaler.scale(fit.fontSize) * 1.1;
    final content = 23 + 4 + fit.maxLines * line + 2;
    return math.max(_trackHeight, content.ceilToDouble());
  }

  /// Splits [total] between tabs. Equal while every tab's [needs] fits its
  /// share; otherwise a tab that needs more keeps exactly its need and the
  /// rest share what is left equally. When even that cannot fit (very large
  /// text), tabs stay equal and the label ellipsises; its full name stays in
  /// the tab's semantics label and tooltip.
  @visibleForTesting
  static List<double> slotWidths(List<double> needs, double total) {
    final n = needs.length;
    final equal = List<double>.filled(n, total / n);
    if (needs.every((w) => w <= total / n)) return equal;
    if (needs.fold(0.0, (a, b) => a + b) >= total) return equal;
    final fixed = List<bool>.filled(n, false);
    while (true) {
      var remaining = total;
      var free = 0;
      for (var i = 0; i < n; i++) {
        if (fixed[i]) {
          remaining -= needs[i];
        } else {
          free++;
        }
      }
      final share = remaining / free;
      var changed = false;
      for (var i = 0; i < n; i++) {
        if (!fixed[i] && needs[i] > share) {
          fixed[i] = true;
          changed = true;
        }
      }
      if (!changed) {
        return [for (var i = 0; i < n; i++) fixed[i] ? needs[i] : share];
      }
    }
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
                (
                  '/settings/preferences',
                  'Notifications & privacy',
                  Icons.shield_outlined,
                ),
                ('/settings/password', 'Password', Icons.lock_outline_rounded),
                (
                  '/settings/2fa',
                  'Two-step verification',
                  Icons.verified_user_outlined,
                ),
                (
                  '/settings/sessions',
                  'Signed-in devices',
                  Icons.devices_outlined,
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

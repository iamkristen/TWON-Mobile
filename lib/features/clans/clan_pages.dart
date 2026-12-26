import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/theme.dart';
import '../../core/models.dart';
import '../../core/api.dart';
import '../../core/collection_cubit.dart';
import '../auth/auth_cubit.dart';
import '../../shared/widgets.dart';
import '../../shared/brand_motion.dart';
import '../../shared/forms.dart';
import '../feed/feed_pages.dart';
import '../account/account_pages.dart';

const clanTitles = [
  'Alpha',
  'Beta Alpha',
  'Den Master',
  'Pack Captain',
  'Howler',
  'Pathrunner',
  'Bloodrunner',
  'Denmate',
  'Pup',
];

/// Clan membership changed in this app: a clan was joined (or an invitation
/// accepted) or left. The Clans tab listens and reads `clans/me` once more, so
/// it never shows a former clan as yours. Server confirmation comes first: this
/// is only told after the request succeeded.
class ClanMembershipChanges extends ChangeNotifier {
  /// The clan most recently left, until a later join.
  String? left;
  void joined() {
    left = null;
    notifyListeners();
  }

  void leftClan(String id) {
    left = id;
    notifyListeners();
  }
}

final clanMembershipChanges = ClanMembershipChanges();

/// The Clans tab. Members land on their own clan (with Explore clans one tap
/// away); everyone else lands on the Explore grid. The tab waits briefly for
/// `clans/me` so a member never sees Explore flash first; if the answer is slow
/// or fails, Explore opens and a late answer only adds the "Your clan" shortcut.
class ClansPage extends StatefulWidget {
  const ClansPage({super.key});

  /// How long the tab waits for membership before opening Explore anyway.
  static const membershipGrace = Duration(seconds: 4);
  @override
  State<ClansPage> createState() => _ClansPageState();
}

class _ClansPageState extends State<ClansPage> with WidgetsBindingObserver {
  String q = '';
  String? _account;

  /// A new loader (fresh, no stale answer) each time membership changes here.
  int _generation = 0;

  /// The member chose Explore clans from their clan.
  bool _exploring = false;

  /// The wait for membership is over (answer, failure or [ClansPage.membershipGrace]).
  bool _graceOver = false;
  Timer? _grace;

  /// The current `clans/me` loader (for the refresh on resume).
  DetailCubit? _me;

  @override
  void initState() {
    super.initState();
    clanMembershipChanges.addListener(_membershipChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _grace?.cancel();
    clanMembershipChanges.removeListener(_membershipChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Membership may have changed on another device while the app was in the
  /// background: read `clans/me` once on resume (never while a read is already
  /// running, so no duplicate requests; no polling). The answer updates the tab
  /// in place, without a loader and without leaving the page being viewed.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshOnResume();
  }

  Future<void> _refreshOnResume() async {
    final me = _me;
    if (!mounted || me == null || me.isClosed || me.state.loading) return;
    // Only a known answer can be compared (the first read covers the rest).
    if (me.state.item == null) return;
    var before = _MyClan.of(me.state);
    if (before.id == clanMembershipChanges.left) before = const _MyClan({}, {});
    await me.load();
    if (!mounted || me.isClosed || me.state.error != null) return;
    // A fresh answer after resume is current: it decides from now on.
    clanMembershipChanges.left = null;
    final after = _MyClan.of(me.state);
    if (after.id == before.id) return; // unchanged: nothing to show
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() {
      // Became a member elsewhere: stay on Explore (the shortcut appears);
      // no longer a member: the tab shows Explore. Pages opened on top of the
      // tab (another clan, a post) stay where they are.
      _exploring = after.isMember && !before.isMember;
    });
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          after.isMember
              ? 'You are now a member of ${after.name}.'
              : "You're no longer a member of ${before.name}.",
        ),
      ),
    );
  }

  void _startGrace() {
    _grace?.cancel();
    _graceOver = false;
    _grace = Timer(ClansPage.membershipGrace, () {
      if (mounted) setState(() => _graceOver = true);
    });
  }

  /// After a confirmed join or leave: read membership again from scratch. After
  /// leaving, Explore shows straight away (never the former clan).
  void _membershipChanged() {
    if (!mounted) return;
    setState(() {
      _generation++;
      _exploring = false;
      if (clanMembershipChanges.left == null) _startGrace();
    });
  }

  /// UX-5B4m: the viewer's own clan (`clans/me`) decides what the tab shows and
  /// Create clan eligibility. It loads once per signed-in account and once after
  /// each membership change made here; a new account gets a new loader, and the
  /// old one is closed, so a late answer for a previous account is dropped.
  @override
  Widget build(BuildContext c) {
    final account = c.select((AuthCubit auth) => auth.userId);
    if (account != _account) {
      _account = account;
      _exploring = false;
      _startGrace();
    }
    return BlocProvider<DetailCubit>(
      key: ValueKey('clans-me:$account:$_generation'),
      create: (c) => _me = DetailCubit(repository(c), 'clans/me')..load(),
      child: BlocBuilder<DetailCubit, DetailState>(
        builder: (c, me) {
          var mine = _MyClan.of(me);
          // A clan just left is never shown as yours, even from a stale answer.
          if (mine.id.isNotEmpty && mine.id == clanMembershipChanges.left) {
            mine = const _MyClan({}, {});
          }
          final known = me.item != null || me.error != null;
          // Explore opened without an answer: stay there; a late answer only
          // adds the "Your clan" shortcut, so the screen never switches under you.
          if (!known && _graceOver) _exploring = true;
          if (!known && !_graceOver && clanMembershipChanges.left == null) {
            return Center(
              child: Semantics(
                label: 'Loading clans',
                child: const MoonPulseLoader(),
              ),
            );
          }
          if (mine.isMember && !_exploring) return _myClan(c, mine);
          return _directory(c, mine);
        },
      ),
    );
  }

  /// The member's own clan, in the tab, with Explore clans above it.
  Widget _myClan(BuildContext c, _MyClan mine) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
        // Wraps with large text rather than overflowing.
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Your clan', style: Theme.of(c).textTheme.titleSmall),
            TextButton.icon(
              key: const ValueKey('explore-clans'),
              onPressed: () => setState(() => _exploring = true),
              icon: const Icon(Icons.explore_outlined),
              label: const Text('Explore clans'),
            ),
          ],
        ),
      ),
      Expanded(
        child: ClanPage(
          mine.id,
          key: ValueKey('my-clan:${mine.id}'),
          embedded: true,
          // Pull-to-refresh also re-reads membership (changes made elsewhere).
          onRefresh: () {
            final me = c.read<DetailCubit>();
            if (!me.isClosed) me.load();
          },
        ),
      ),
    ],
  );

  /// Opens [route] and, when the visit could have changed membership (creating,
  /// joining or leaving a clan), reads `clans/me` again on return. No polling.
  Future<void> _open(
    BuildContext c,
    String route, {
    required bool recheck,
  }) async {
    final me = c.read<DetailCubit>();
    await c.push(route);
    if (mounted && recheck && !me.isClosed) me.load();
  }

  Widget _directory(BuildContext c, _MyClan mine) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                decoration: const InputDecoration(
                  hintText: 'Search clans',
                  // A11Y-FINAL (R4): with large text the hint wraps rather than
                  // being cut to "Search cl…".
                  hintMaxLines: 2,
                  prefixIcon: Icon(Icons.search),
                ),
                onSubmitted: (v) => setState(() => q = v.trim()),
              ),
            ),
            const SizedBox(width: 8),
            // Members can't start a second clan (the server enforces it too). Until
            // membership is known, or if it can't be read, the action stays available.
            mine.isMember
                ? Semantics(
                    button: true,
                    enabled: false,
                    label: 'Create clan',
                    hint: "Unavailable. You're already in a clan.",
                    excludeSemantics: true,
                    child: IconButton.filled(
                      tooltip: "You're already in a clan",
                      style: TwonButtonStyles.filledIcon(),
                      onPressed: null,
                      icon: const Icon(Icons.add),
                    ),
                  )
                : IconButton.filled(
                    tooltip: 'Create clan',
                    style: TwonButtonStyles.filledIcon(),
                    onPressed: () => _open(c, '/clans/new', recheck: true),
                    icon: const Icon(Icons.add),
                  ),
          ],
        ),
      ),
      Expanded(
        child: CollectionView(
          // A11Y-FINAL (V2): the shortcut scrolls with the directory, so with
          // large text a long name can wrap in full instead of overflowing the
          // fixed area above the list. Shown while loading, empty or searching.
          header:
              // The shortcut block grows in (no jump) when membership arrives; it is empty
              // for non-members, while loading and on error, so it takes no space then.
              AnimatedSize(
                duration: MediaQuery.disableAnimationsOf(c)
                    ? Duration.zero
                    : const Duration(milliseconds: 200),
                curve: Curves.easeOut,
                alignment: Alignment.topCenter,
                child: mine.isMember
                    ? Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              "You're already in a clan.",
                              textAlign: TextAlign.end,
                              style: Theme.of(c).textTheme.bodySmall,
                            ),
                            const SizedBox(height: 6),
                            _YourClanShortcut(
                              mine,
                              onTap: () => setState(() => _exploring = false),
                            ),
                          ],
                        ),
                      )
                    : const SizedBox(width: double.infinity),
              ),
          key: ValueKey(q),
          path: 'clans',
          emptyAsset: 'no-clan-found',
          query: {if (q.isNotEmpty) 'q': q},
          empty: q.isEmpty
              ? 'No pack has claimed this territory yet.'
              : 'No clans found.',
          // WebApp-style grid: two cards per row on phones, one when the screen
          // is narrow or text is enlarged, more on tablets.
          columns: (width) =>
              clanGridColumns(width, MediaQuery.textScalerOf(c).scale(1)),
          builder: (d, clan, r) => ClanGridCard(
            clan,
            mine: clan.id == mine.id,
            // Membership can only change by visiting your own clan (leave) or, for
            // a non-member or unknown state, any clan (join); recheck only then.
            onTap: () => _open(
              d,
              '/clans/${clan.id}',
              recheck: !mine.isMember || clan.id == mine.id,
            ),
          ),
        ),
      ),
    ],
  );
}

/// UX-5B4m: what `clans/me` says about the viewer. Not a member while loading, on
/// error or for the API's empty answer, so nothing is claimed before it is known.
class _MyClan {
  const _MyClan(this.clan, this.membership);
  factory _MyClan.of(DetailState s) {
    final me = s.item;
    return _MyClan(
      me?.object('clan') ?? const {},
      me?.object('membership') ?? const {},
    );
  }
  final Json clan;
  final Json membership;
  String get id => entityId(clan);
  bool get isMember => id.isNotEmpty;
  String get name => '${clan['name'] ?? ''}';
  String get logo => '${clan['logo'] ?? ''}';
  String get title => '${membership['title'] ?? ''}';
}

/// UX-5B4m: shortcut to the viewer's own clan, above the directory. One button
/// whose spoken name is the full clan name and title; the logo is decorative.
class _YourClanShortcut extends StatelessWidget {
  const _YourClanShortcut(this.mine, {required this.onTap});
  final _MyClan mine;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final detail = mine.title.isEmpty
        ? mine.name
        : '${mine.name} · ${mine.title}';
    return Card(
      key: const ValueKey('your-clan-shortcut'),
      margin: EdgeInsets.zero,
      child: Semantics(
        button: true,
        label: 'Your clan, $detail',
        onTap: onTap,
        excludeSemantics: true,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 8,
          ),
          leading: ClanLogo(mine.logo, name: mine.name, size: 40, radius: 20),
          title: Text(
            'Your clan',
            style: Theme.of(c).textTheme.labelMedium?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
          // A11Y-FINAL (V2): at normal text sizes a very long name is still
          // clamped to two lines; once the text is enlarged the full name and
          // title wrap and the card grows, rather than being cut to "…".
          subtitle: Text(
            detail,
            maxLines: MediaQuery.textScalerOf(c).scale(1) > 1 ? null : 2,
            overflow: MediaQuery.textScalerOf(c).scale(1) > 1
                ? TextOverflow.visible
                : TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: onTap,
        ),
      ),
    );
  }
}

/// Clan directory columns for a content [width]: as many cards as fit at a
/// minimum of 150 px each (grown with the text scale), from 1 up to 4. Two on
/// usual phones (360 px and wider), one on narrow screens or with large text.
int clanGridColumns(double width, double textScale) {
  final minCard = 150 * textScale.clamp(1.0, 2.5);
  return ((width + 12) / (minCard + 12)).floor().clamp(1, 4);
}

/// The clan's join mode in words (not colour alone), as on the WebApp directory.
({String label, Color fg, Color bg}) clanJoinMode(Entity clan, ThemeData t) {
  final dark = t.brightness == Brightness.dark;
  if (!clan.flag('isRecruiting')) {
    return (
      label: 'Invite only',
      fg: t.colorScheme.onSurfaceVariant,
      bg: t.colorScheme.surfaceContainerHigh,
    );
  }
  if (clan.object('joinRequirements')['requireApproval'] == true) {
    return (
      label: 'Approval required',
      fg: dark ? const Color(0xffc9dbef) : const Color(0xff1d3a63),
      bg: dark
          ? TwonPalette.moonBlue.withValues(alpha: .2)
          : const Color(0xffe4ecf7),
    );
  }
  return (
    label: 'Open to join',
    fg: dark ? const Color(0xff86dcae) : const Color(0xff146a42),
    bg: dark ? const Color(0x2633b073) : const Color(0xffe0f4e8),
  );
}

/// A clan's logo, the same everywhere: an image for a URL or upload path, the
/// emoji (or text) itself otherwise, and the clan's initial when there is no
/// logo or the image can't be loaded, never a broken-image icon. Decorative:
/// the clan's name is always announced next to it.
class ClanLogo extends StatelessWidget {
  const ClanLogo(
    this.logo, {
    super.key,
    required this.name,
    this.size = 40,
    this.radius = 10,
  });
  final String logo;
  final String name;
  final double size;
  final double radius;

  static final _image = RegExp(r'^(https?://|/)');
  static bool isImage(String logo) => _image.hasMatch(logo.trim());

  @override
  Widget build(BuildContext c) {
    final value = logo.trim();
    Widget glyph(String text, double scale) => Center(
      child: Text(
        text,
        maxLines: 1,
        textScaler: TextScaler.noScaling, // sized to the tile, not the text
        style: TextStyle(
          fontSize: size * scale,
          height: 1,
          fontWeight: FontWeight.w800,
          color: Colors.white,
        ),
      ),
    );
    final initial = glyph(
      name.trim().isEmpty ? 'P' : name.trim().substring(0, 1).toUpperCase(),
      .45,
    );
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: SizedBox.square(
          dimension: size,
          child: ColoredBox(
            color: TwonPalette.midnight,
            child: isImage(value)
                ? BrandImage(
                    value,
                    height: size,
                    width: size,
                    fallback: initial,
                  )
                : value.isNotEmpty
                ? glyph(value, .55)
                : initial,
          ),
        ),
      ),
    );
  }
}

/// The clan page's banner: the logo image when there is one; otherwise (an
/// emoji, no logo, or an image that can't load) the clan's colour band with
/// its logo tile, as on the directory card.
class ClanBanner extends StatelessWidget {
  const ClanBanner(this.clan, {super.key, this.height = 160});
  final Entity clan;
  final double height;

  static Color? _hex(String value) {
    final v = value.trim().replaceFirst('#', '');
    final n = v.length == 6 ? int.tryParse(v, radix: 16) : null;
    return n == null ? null : Color(0xff000000 | n);
  }

  @override
  Widget build(BuildContext c) {
    final logo = clan.text('logo').trim();
    final band = _hex(clan.text('color')) ?? TwonPalette.moonBlue;
    final banded = ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [band, Color.lerp(band, const Color(0xff020617), .55)!],
            ),
          ),
          child: Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: Theme.of(c).colorScheme.surface,
                  width: 3,
                ),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x40000000),
                    blurRadius: 10,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: ClanLogo(
                ClanLogo.isImage(logo) ? '' : logo,
                name: clan.text('name'),
                size: 76,
                radius: 17,
              ),
            ),
          ),
        ),
      ),
    );
    if (logo.isEmpty) {
      return SizedBox(height: height, child: const WolfLandscape());
    }
    return ClanLogo.isImage(logo)
        ? BrandImage(logo, height: height, fallback: banded)
        : banded;
  }
}

/// A clan in the directory grid: the clan's colour band with its logo, name and
/// handle, membership status, a short description, and members / level / city as
/// icons with values. The whole card is one button that opens the clan, announced
/// as one phrase that says what each figure is; joining stays on the clan page.
class ClanGridCard extends StatefulWidget {
  const ClanGridCard(
    this.clan, {
    super.key,
    required this.mine,
    required this.onTap,
  });
  final Entity clan;
  final bool mine;
  final VoidCallback onTap;

  @override
  State<ClanGridCard> createState() => _ClanGridCardState();
}

class _ClanGridCardState extends State<ClanGridCard> {
  bool _pressed = false;

  static Color? _hex(String value) {
    final v = value.trim().replaceFirst('#', '');
    final n = v.length == 6 ? int.tryParse(v, radix: 16) : null;
    return n == null ? null : Color(0xff000000 | n);
  }

  @override
  Widget build(BuildContext c) {
    final clan = widget.clan;
    final t = Theme.of(c);
    final scheme = t.colorScheme;
    final dark = t.brightness == Brightness.dark;
    final name = clan.text('name');
    final handle = clan.text('handle');
    final logo = clan.text('logo');
    final description = clan.text('description');
    final city = clan.text('cityId');
    final country = clan.text('country');
    final joinMode = clanJoinMode(clan, t);
    // Membership status: your own clan, otherwise how others can join.
    final status = widget.mine
        ? (
            label: 'Your clan',
            fg: dark ? const Color(0xffffc4d1) : const Color(0xff8a1a2e),
            bg: dark
                ? TwonPalette.crimson.withValues(alpha: .22)
                : const Color(0xffffe3eb),
          )
        : joinMode;
    final members = clan.number('memberCount');
    final level = clan.number('level');
    final band = _hex(clan.text('color')) ?? TwonPalette.moonBlue;
    final place = city.isNotEmpty ? city : country;
    final fullPlace = [
      city,
      if (country != city) country,
    ].where((p) => p.isNotEmpty).join(', ');
    final spoken = [
      name,
      if (handle.isNotEmpty) '@$handle',
      if (widget.mine) 'Your clan',
      joinMode.label,
      '$members ${members == 1 ? 'member' : 'members'}',
      'Level $level',
      if (fullPlace.isNotEmpty) 'City: $fullPlace',
      if (description.isNotEmpty) description,
    ].join('. ');

    final Widget logoContent = ClanLogo(logo, name: name, size: 40);
    final meta = scheme.onSurfaceVariant;

    return Semantics(
      button: true,
      label: spoken,
      hint: 'Opens the clan',
      onTap: widget.onTap,
      excludeSemantics: true,
      // Tactile press, as on the app's buttons (none with reduced motion).
      child: AnimatedScale(
        scale: _pressed ? .97 : 1,
        duration: TwonMotion.of(c, TwonMotion.fast),
        curve: TwonMotion.curve,
        child: Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            onHighlightChanged: (v) => setState(() => _pressed = v),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // The colour band with the logo overlapping its lower edge.
                SizedBox(
                  height: 70,
                  child: Stack(
                    children: [
                      Positioned(
                        left: 0,
                        right: 0,
                        top: 0,
                        height: 48,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                band,
                                Color.lerp(band, const Color(0xff020617), .55)!,
                              ],
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 12,
                        top: 24,
                        child: Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            color: TwonPalette.midnight,
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(color: scheme.surface, width: 3),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x40000000),
                                blurRadius: 8,
                                offset: Offset(0, 3),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: logoContent,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            height: 1.25,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -.1,
                            color: scheme.onSurface,
                          ),
                        ),
                        if (handle.isNotEmpty)
                          Text(
                            '@$handle',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.3,
                              color: meta,
                            ),
                          ),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: status.bg,
                            borderRadius: BorderRadius.circular(
                              TwonRadius.chip,
                            ),
                            border: Border.all(
                              color: status.fg.withValues(alpha: .28),
                            ),
                          ),
                          child: Text(
                            status.label.toUpperCase(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              letterSpacing: .6,
                              color: status.fg,
                            ),
                          ),
                        ),
                        if (description.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text(
                            description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.35,
                              color: meta,
                            ),
                          ),
                        ],
                        // Cards in a row share one height; the figures sit at the bottom.
                        const Spacer(),
                        const SizedBox(height: 10),
                        // Members and level, then the city on its own line, so every card
                        // reads the same way and nothing overlaps; the city is shortened
                        // only if it is wider than the card.
                        Row(
                          children: [
                            _figure(
                              Icons.pets_rounded,
                              _compact(members),
                              meta,
                              scheme,
                            ),
                            const SizedBox(width: 12),
                            _figure(
                              Icons.military_tech_outlined,
                              '$level',
                              meta,
                              scheme,
                            ),
                          ],
                        ),
                        if (place.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Icon(Icons.place_outlined, size: 14, color: meta),
                              const SizedBox(width: 3),
                              Flexible(
                                child: Text(
                                  place,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.onSurface,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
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

  /// Member counts shown short (1.2K, 15K) so the city keeps its room; screen
  /// readers hear the full number.
  static String _compact(int n) {
    if (n < 1000) return '$n';
    final k = n / 1000;
    return k < 10 && k != k.truncateToDouble()
        ? '${k.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}K'
        : '${k.floor()}K';
  }

  Widget _figure(IconData icon, String value, Color meta, ColorScheme scheme) =>
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: meta),
          const SizedBox(width: 3),
          Text(
            value,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      );
}

/// The clan's membership state for the viewer (`clans/:id/membership`). Its own type so
/// it sits beside the clan's [DetailCubit], above the scrolling list: the header can be
/// built again while scrolling without reading membership again.
class _MembershipCubit extends DetailCubit {
  _MembershipCubit(super.repository, super.path);
}

/// A clan: the header (banner, identity, status, actions, progress) and, below it in the
/// same scrolling list, the clan's own posts (`posts?clanId=`), page by page with the
/// Den's [PostCard]. The clan and membership are read once above the list.
class ClanPage extends StatelessWidget {
  const ClanPage(this.id, {super.key, this.embedded = false, this.onRefresh});
  final String id;

  /// Shown inside the Clans tab as the member's own clan (not a pushed page).
  final bool embedded;
  final VoidCallback? onRefresh;

  /// A confirmed leave: membership is re-read and Explore clans opens. A pushed
  /// page goes to the Clans tab; inside the tab, the tab switches by itself.
  void _left(BuildContext c) {
    clanMembershipChanges.leftClan(id);
    if (!embedded && c.mounted) c.go('/clans');
  }

  @override
  Widget build(BuildContext c) => MultiBlocProvider(
    providers: [
      BlocProvider<DetailCubit>(
        create: (c) =>
            DetailCubit(repository(c), 'clans/$id')..load(cached: true),
      ),
      BlocProvider<_MembershipCubit>(
        create: (c) =>
            _MembershipCubit(repository(c), 'clans/$id/membership')
              ..load(cached: true),
      ),
    ],
    child: BlocBuilder<DetailCubit, DetailState>(
      builder: (c, state) {
        Future<void> refreshClan() async {
          onRefresh?.call();
          await Future.wait([
            c.read<DetailCubit>().load(),
            c.read<_MembershipCubit>().load(),
          ]);
        }

        final clan = state.item;
        if (clan == null) {
          return state.loading
              ? const Center(child: MoonPulseLoader())
              : ErrorPanel(state.error ?? 'Not found.', retry: refreshClan);
        }
        return CollectionView(
          key: ValueKey('clan-posts:$id'),
          path: 'posts',
          query: {'clanId': id},
          onRefresh: refreshClan,
          empty: 'No clan posts yet.',
          header: _ClanHeader(
            page: this,
            clan: clan,
            error: state.error,
            refreshClan: refreshClan,
          ),
          // No "Posted in" row here: every post is from this clan.
          builder: (d, post, refresh) => PostCard(post: post, refresh: refresh),
        );
      },
    ),
  );
}

/// The clan hero, as the top identity section of the WebApp, scaled for
/// phones: only the logo, a small "Clan" label, the name, handle, place and
/// level, on the clan's colour fading into Midnight navy (always dark, so the
/// white text keeps its contrast in both themes). Clans without a colour use
/// the WebApp's blue. On narrow widths or with large text the logo sits above
/// the text so the name and handle always have room to wrap.
class _ClanHero extends StatelessWidget {
  const _ClanHero({
    required this.clan,
    required this.handle,
    required this.place,
  });
  final Entity clan;
  final String handle, place;

  @override
  Widget build(BuildContext c) {
    final band = ClanBanner._hex(clan.text('color')) ?? const Color(0xff3b82f6);
    final level = clan.number('level');
    const muted = Color(0xffc3d1df);
    return Container(
      key: const ValueKey('clan-hero'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white.withValues(alpha: .10)),
      ),
      child: DecoratedBox(
        key: const ValueKey('clan-hero-wash'),
        decoration: BoxDecoration(
          color: band,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.lerp(band, Colors.black, .10)!,
              Color.lerp(band, TwonPalette.midnight, .62)!,
              TwonPalette.midnight,
            ],
            stops: const [0, .5, 1],
          ),
        ),
        child: LayoutBuilder(
          builder: (c, box) {
            final scale = MediaQuery.textScalerOf(c).scale(16) / 16;
            final stacked = box.maxWidth < 300 || scale > 1.4;
            // Proportional to the phone's width, within comfortable bounds.
            final size = (box.maxWidth * .17).clamp(52.0, 68.0);
            final logo = DecoratedBox(
              key: const ValueKey('clan-hero-logo'),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(size * .24),
                // A faint light edge keeps the tile readable on any colour.
                border: Border.all(
                  color: Colors.white.withValues(alpha: .18),
                  width: 1.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: .35),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              // Image, upload, emoji, or the initial when missing or broken.
              child: ClanLogo(
                clan.text('logo'),
                name: clan.text('name'),
                size: size,
                radius: size * .22,
              ),
            );
            final text = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const ExcludeSemantics(
                  child: Text(
                    'CLAN',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1,
                      color: Color(0xffb7c6d6),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                // Only the name is a heading (its own node); details follow.
                Semantics(
                  container: true,
                  header: true,
                  child: Text(
                    clan.text('name'),
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -.4,
                      height: 1.15,
                      color: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                // Handle, place and level, read as one phrase in visual order.
                Semantics(
                  key: const ValueKey('clan-hero-meta'),
                  container: true,
                  label: [
                    if (handle.isNotEmpty) '@$handle',
                    if (place.isNotEmpty) place,
                    'Level $level',
                  ].join(' · '),
                  child: ExcludeSemantics(
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (handle.isNotEmpty)
                          Text(
                            '@$handle',
                            style: const TextStyle(
                              color: Color(0xffff9fab),
                              fontWeight: FontWeight.w600,
                              fontSize: 13.5,
                            ),
                          ),
                        if (place.isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.place_outlined,
                                size: 15,
                                color: muted,
                              ),
                              const SizedBox(width: 3),
                              Flexible(
                                child: Text(
                                  place,
                                  style: const TextStyle(
                                    color: muted,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0x1afacc15),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: const Color(0x4dfacc15)),
                          ),
                          child: Text(
                            'Lvl $level',
                            style: const TextStyle(
                              color: Color(0xfffde047),
                              fontWeight: FontWeight.w600,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
            return Padding(
              padding: EdgeInsets.fromLTRB(16, stacked ? 16 : 20, 16, 16),
              child: stacked
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [logo, const SizedBox(height: 10), text],
                    )
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        logo,
                        const SizedBox(width: 14),
                        Expanded(child: text),
                      ],
                    ),
            );
          },
        ),
      ),
    );
  }
}

class _ClanHeader extends StatelessWidget {
  const _ClanHeader({
    required this.page,
    required this.clan,
    required this.error,
    required this.refreshClan,
  });
  final ClanPage page;
  final Entity clan;
  final String? error;
  final Future<void> Function() refreshClan;

  String get id => page.id;

  Future<void> _compose(BuildContext c) async {
    final published = await c.push<bool>(
      Uri(path: '/posts/new', queryParameters: {'clan': id}).toString(),
    );
    if (c.mounted && published == true) {
      await c.read<CollectionCubit>().load();
    }
  }

  Future<void> _leave(BuildContext c) async {
    if (!await confirm(
      c,
      'Leave clan',
      'Leave this clan? Your clan membership will end.',
    )) {
      return;
    }
    if (!c.mounted) return;
    try {
      await repository(c).request('clans/$id/leave', method: 'DELETE');
      // Only after the server confirmed; on failure the page and membership stay.
      if (c.mounted) page._left(c);
    } catch (e) {
      if (c.mounted) notice(c, e.toString());
    }
  }

  /// After joining or accepting: the clan, membership and posts (clan-only posts may now show).
  void _afterJoin(BuildContext c) {
    c.read<DetailCubit>().load();
    c.read<_MembershipCubit>().load();
    c.read<CollectionCubit>().load();
  }

  @override
  Widget build(BuildContext c) {
    final t = Theme.of(c);
    final scheme = t.colorScheme;
    final dark = t.brightness == Brightness.dark;
    return BlocBuilder<_MembershipCubit, DetailState>(
      builder: (c, ms) {
        final membership = ms.item;
        final member = membership?.flag('isMember') ?? false;
        final leader = membership?.flag('isLeader') ?? false;
        final handle = clan.text('handle');
        final description = clan.text('description').trim();
        final rules = clan.text('clanRules').trim();
        final broadcast = '${clan.object('broadcastMessage')['body'] ?? ''}'
            .trim();
        final activities = clan.rows('activities');
        final requireApproval =
            clan.object('joinRequirements')['requireApproval'] == true;
        final invited = membership?.text('inviteStatus') == 'pending';
        final requested = membership?.text('requestStatus') == 'pending';
        // Membership status as text (not colour alone), as on the WebApp.
        final title = membership?.text('title') ?? '';
        final statusText = member
            ? (leader
                  ? 'You lead this clan'
                  : "You're a member${title.isNotEmpty ? ' · $title' : ''}")
            : invited
            ? "You've been invited to join this clan"
            : requested
            ? 'Request sent · waiting for Alpha approval'
            : !clan.flag('isRecruiting')
            ? 'Invite only · not recruiting right now'
            : requireApproval
            ? 'Open to requests · Alpha approval required'
            : 'Open to join';
        final statusFg = member
            ? (dark ? const Color(0xffffc4d1) : const Color(0xff8a1a2e))
            : scheme.onSurface;
        final statusIcon = member
            ? Icons.verified_user_outlined
            : invited
            ? Icons.mark_email_read_outlined
            : requested
            ? Icons.schedule_rounded
            : Icons.person_add_alt_outlined;
        final members = clan.number('memberCount');
        final place = [
          clan.text('cityId'),
          if (clan.text('country') != clan.text('cityId')) clan.text('country'),
        ].where((p) => p.isNotEmpty).join(', ');

        Widget more(Entity membership) => _MoreClanActions(
          membership: membership,
          onSelected: (value) {
            switch (value) {
              case 'settings':
                c.push('/clans/$id/edit', extra: clan.data);
              case 'invite':
                c.push('/clans/$id/invite');
              case 'requests':
                c.push('/clans/$id/requests');
              case 'promotions':
                c.push('/clans/$id/promotions');
              case 'broadcast':
                c.push('/clans/$id/broadcast');
              case 'gathering':
                c.push('/events/new');
              case 'report':
                showReport(c, 'clan', id);
              case 'leave':
                _leave(c);
            }
          },
        );
        final actions = <Widget>[
          if (membership == null)
            ms.loading
                ? const SizedBox(
                    height: 44,
                    width: 44,
                    child: Center(
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                : TextButton.icon(
                    onPressed: () => c.read<_MembershipCubit>().load(),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Retry membership'),
                  )
          else if (member) ...[
            FilledButton.icon(
              onPressed: () => _compose(c),
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Write a post'),
            ),
            if (clan.text('chatConversationId').isNotEmpty)
              OutlinedButton.icon(
                onPressed: () =>
                    c.push('/messages/${clan.text('chatConversationId')}'),
                icon: const Icon(Icons.forum_outlined, size: 18),
                label: const Text('Clan chat'),
              ),
            OutlinedButton.icon(
              onPressed: () =>
                  c.push('/clans/$id/members', extra: membership.data),
              icon: const Icon(Icons.group_outlined, size: 18),
              label: const Text('Members'),
            ),
            more(membership),
          ] else ...[
            if (membership.text('inviteStatus') == 'pending') ...[
              ActionButton(
                label: 'Accept invitation',
                action: () => repository(
                  c,
                ).request('clans/$id/invites/accept', method: 'POST'),
                onSuccess: (_) {
                  _afterJoin(c);
                  clanMembershipChanges.joined();
                },
              ),
              ActionButton(
                label: 'Decline invitation',
                tonal: true,
                action: () => repository(
                  c,
                ).request('clans/$id/invites/decline', method: 'POST'),
                onSuccess: (_) => c.read<_MembershipCubit>().load(),
              ),
            ] else
              ActionButton(
                label: requested
                    ? 'Request sent'
                    : !clan.flag('isRecruiting')
                    ? 'Invite only'
                    : requireApproval
                    ? 'Request to join'
                    : 'Join clan',
                enabled:
                    membership.text('requestStatus') != 'pending' &&
                    clan.flag('isRecruiting'),
                action: () => repository(c).request(
                  'clans/$id/${clan.object('joinRequirements')['requireApproval'] == true ? 'requests' : 'join'}',
                  method: 'POST',
                ),
                onSuccess: (_) {
                  // A request awaiting approval is not membership yet.
                  if (clan.object('joinRequirements')['requireApproval'] !=
                      true) {
                    _afterJoin(c);
                    clanMembershipChanges.joined();
                  } else {
                    c.read<DetailCubit>().load();
                    c.read<_MembershipCubit>().load();
                  }
                },
              ),
            // Report (and nothing else for visitors) lives in More, as for members.
            more(membership),
          ],
        ];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (error != null) ErrorPanel(error!, retry: refreshClan),
            // The coloured hero holds the identity only (as at the top of the
            // WebApp's clan page); status, details and actions follow below.
            _ClanHero(clan: clan, handle: handle, place: place),
            const SizedBox(height: 12),
            _ClanPanel(
              key: const ValueKey('clan-summary'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (membership != null)
                        Semantics(
                          key: const ValueKey('clan-hero-status'),
                          container: true,
                          liveRegion: true,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: member
                                  ? (dark
                                        ? TwonPalette.crimson.withValues(
                                            alpha: .22,
                                          )
                                        : const Color(0xffffe3eb))
                                  : scheme.onSurface.withValues(
                                      alpha: dark ? .08 : .05,
                                    ),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(statusIcon, size: 16, color: statusFg),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    statusText,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: statusFg,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      Semantics(
                        container: true,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.groups_outlined,
                              size: 17,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                '$members members',
                                style: t.textTheme.bodyMedium?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (description.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    // A11Y-FINAL (V3): its own node, read after the name and details.
                    Semantics(
                      container: true,
                      child: Text(
                        description,
                        style: t.textTheme.bodyMedium?.copyWith(height: 1.45),
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Wrap(
                    key: const ValueKey('clan-actions'),
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: actions,
                  ),
                ],
              ),
            ),
            if (broadcast.isNotEmpty) ...[
              const SizedBox(height: 12),
              _ClanPanel(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.campaign_outlined, color: scheme.primary),
                    const SizedBox(width: 10),
                    Expanded(child: Text(broadcast)),
                  ],
                ),
              ),
            ],
            if (member) ...[
              const SizedBox(height: 12),
              _ClanPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Your title · ${membership!.text('title', 'Pup')}',
                      style: t.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${membership.number('titleScore')} promotion points',
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                    if (membership.text('nextTitle').isNotEmpty &&
                        membership.data['nextTitle'] != null)
                      Text(
                        '${membership.number('pointsToNext')} points to ${membership.text('nextTitle')}',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        minHeight: 6,
                        value:
                            (membership.data['titleProgress'] as num? ?? 0)
                                .toDouble()
                                .clamp(0, 100) /
                            100,
                      ),
                    ),
                    if (membership.flag('canRequestPromotion')) ...[
                      const SizedBox(height: 10),
                      ActionButton(
                        label: 'Request promotion',
                        tonal: true,
                        action: () => repository(
                          c,
                        ).request('clans/$id/title-requests', method: 'POST'),
                        onSuccess: (_) => c.read<_MembershipCubit>().load(),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            if (rules.isNotEmpty || activities.isNotEmpty) ...[
              const SizedBox(height: 12),
              _ClanPanel(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    if (rules.isNotEmpty)
                      ExpansionTile(
                        key: const ValueKey('clan-rules'),
                        leading: const Icon(Icons.gavel_rounded),
                        title: const Text('Clan rules'),
                        shape: const Border(),
                        collapsedShape: const Border(),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          16,
                          0,
                          16,
                          16,
                        ),
                        expandedAlignment: Alignment.centerLeft,
                        children: [Text(rules)],
                      ),
                    if (rules.isNotEmpty && activities.isNotEmpty)
                      Divider(
                        height: 1,
                        color: scheme.outlineVariant.withValues(alpha: .35),
                      ),
                    if (activities.isNotEmpty)
                      ExpansionTile(
                        key: const ValueKey('clan-activities'),
                        leading: const Icon(Icons.flag_outlined),
                        title: Text('Clan Activities (${activities.length})'),
                        shape: const Border(),
                        collapsedShape: const Border(),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          16,
                          0,
                          16,
                          12,
                        ),
                        children: [
                          for (final a in activities) _ActivityRow(Entity(a)),
                        ],
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 22),
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 12),
              child: Semantics(
                header: true,
                container: true,
                child: Text(
                  'Clan posts',
                  style: t.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Secondary clan actions for members, by permission (settings, invites, requests,
/// promotions, broadcasts, gatherings), then Report and Leave.
class _MoreClanActions extends StatelessWidget {
  const _MoreClanActions({required this.membership, required this.onSelected});
  final Entity membership;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext c) {
    PopupMenuItem<String> item(String value, IconData icon, String label) =>
        PopupMenuItem(
          value: value,
          child: Row(
            children: [
              Icon(icon, size: 20),
              const SizedBox(width: 12),
              Flexible(child: Text(label)),
            ],
          ),
        );
    return PopupMenuButton<String>(
      key: const ValueKey('clan-more'),
      tooltip: 'More clan actions',
      onSelected: onSelected,
      icon: const Icon(Icons.more_horiz_rounded),
      itemBuilder: (_) => [
        if (membership.flag('canEditClan'))
          item('settings', Icons.tune, 'Clan settings'),
        if (membership.flag('canInvite'))
          item('invite', Icons.person_add_outlined, 'Invite a member'),
        if (membership.flag('canApproveJoinRequests'))
          item('requests', Icons.how_to_reg_outlined, 'Join requests'),
        if (membership.flag('canManageMembers'))
          item(
            'promotions',
            Icons.workspace_premium_outlined,
            'Promotion requests',
          ),
        if (membership.flag('canBroadcast'))
          item('broadcast', Icons.campaign_outlined, 'Broadcast to clan'),
        if (membership.flag('canHostEvents'))
          item('gathering', Icons.event_outlined, 'Publish a gathering'),
        item('report', Icons.flag_outlined, 'Report clan'),
        if (membership.flag('isMember') && !membership.flag('isLeader'))
          item('leave', Icons.logout_rounded, 'Leave clan'),
      ],
    );
  }
}

class _ClanPanel extends StatelessWidget {
  const _ClanPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
  });
  final Widget child;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    return Container(
      clipBehavior: Clip.antiAlias,
      padding: padding,
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: .35)),
      ),
      child: child,
    );
  }
}

/// A clan activity (read only): type, title, description, progress and reward.
class _ActivityRow extends StatelessWidget {
  const _ActivityRow(this.activity);
  final Entity activity;
  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final target = activity.number('target');
    final progress = activity.number('progress');
    final hasProgress = activity.data['progress'] != null && target > 0;
    final reward = activity.text('reward');
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            activity.text('type').toUpperCase(),
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
              letterSpacing: .8,
              color: scheme.primary,
            ),
          ),
          Text(
            activity.text('title'),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          if (activity.text('description').isNotEmpty)
            Text(
              activity.text('description'),
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
            ),
          if (hasProgress) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  '$progress/$target',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                if (reward.isNotEmpty)
                  Flexible(
                    child: Text(
                      reward,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Semantics(
              label: '${activity.text('title')} progress',
              value: '${progress.clamp(0, target)} of $target',
              child: ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: LinearProgressIndicator(
                  minHeight: 6,
                  value: (progress / target).clamp(0, 1).toDouble(),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class ClanEditor extends StatelessWidget {
  const ClanEditor({super.key, this.id, this.initial});
  final String? id;
  final Json? initial;
  @override
  Widget build(BuildContext c) {
    final requirements = asJson(initial?['joinRequirements']);
    return FeatureForm(
      title: id == null ? 'Build your pack' : 'Clan settings',
      fields: [
        FieldSpec('name', 'Clan name', initial: initial?['name']),
        FieldSpec(
          'handle',
          'Handle',
          initial: initial?['handle'],
          maxLength: 30,
        ),
        FieldSpec(
          'description',
          'About this clan',
          initial: initial?['description'],
          kind: FieldKind.multiline,
        ),
        FieldSpec(
          'clanRules',
          'Clan rules',
          initial: initial?['clanRules'],
          kind: FieldKind.multiline,
          required: false,
        ),
        FieldSpec(
          'country',
          'Country',
          kind: FieldKind.country,
          initial: initial?['country'],
        ),
        FieldSpec('cityId', 'City', initial: initial?['cityId']),
        FieldSpec(
          'logo',
          'Clan logo',
          kind: FieldKind.image,
          required: false,
          initial: initial?['logo'],
        ),
        FieldSpec(
          'isRecruiting',
          'Open to new members',
          kind: FieldKind.toggle,
          initial: initial?['isRecruiting'] ?? true,
        ),
        FieldSpec(
          'requireApproval',
          'Approve join requests',
          kind: FieldKind.toggle,
          initial: requirements['requireApproval'] ?? true,
        ),
        FieldSpec(
          'sameCity',
          'Members must be in the same city',
          kind: FieldKind.toggle,
          initial: requirements['sameCity'],
        ),
        FieldSpec(
          'sameCountry',
          'Members must be in the same country',
          kind: FieldKind.toggle,
          initial: requirements['sameCountry'],
        ),
        FieldSpec(
          'requireVerified',
          'Members must have verified email',
          kind: FieldKind.toggle,
          initial: requirements['requireVerified'],
        ),
        FieldSpec(
          'minPackPoints',
          'Minimum pack points',
          kind: FieldKind.integer,
          initial: '${requirements['minPackPoints'] ?? 0}',
        ),
        FieldSpec(
          'minAccountDays',
          'Minimum account age (days)',
          kind: FieldKind.integer,
          initial: '${requirements['minAccountDays'] ?? 0}',
        ),
      ],
      submit: (v) {
        final keys = [
          'requireApproval',
          'sameCity',
          'sameCountry',
          'requireVerified',
          'minPackPoints',
          'minAccountDays',
        ];
        final requirements = {for (final key in keys) key: v.remove(key)};
        return repository(c).request(
          id == null ? 'clans' : 'clans/$id',
          method: id == null ? 'POST' : 'PATCH',
          body: {...v, 'joinRequirements': requirements},
        );
      },
      onSuccess: (_) => c.pop(),
    );
  }
}

class ClanMembersPage extends StatelessWidget {
  const ClanMembersPage(this.id, {super.key, this.membership = const {}});
  final String id;
  final Json membership;
  @override
  Widget build(BuildContext c) => CollectionView(
    path: 'clans/$id/members',
    builder: (d, row, refresh) {
      final user = row.object('userId');
      final uid = entityId(user);
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              ListTile(
                leading: MemberAvatar(user),
                title: Text('${user['fullName'] ?? ''}'),
                subtitle: Text(
                  '${row.text('title')} · ${row.text('role')}\n${row.number('titleScore')} points',
                ),
                onTap: () => c.push('/members/${user['handle']}'),
              ),
              if (membership['canManageMembers'] == true)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => showModalBottomSheet(
                        context: c,
                        isScrollControlled: true,
                        builder: (sheet) => SizedBox(
                          height: 480,
                          child: FeatureForm(
                            title: 'Manage ${user['fullName']}',
                            fields: [
                              FieldSpec(
                                'role',
                                'Role',
                                kind: FieldKind.select,
                                options: const ['admin', 'officer', 'member'],
                                initial: row.text('role') == 'leader'
                                    ? 'admin'
                                    : row.text('role'),
                              ),
                              FieldSpec(
                                'title',
                                'Title',
                                kind: FieldKind.select,
                                options: clanTitles,
                                initial: row.text('title', 'Pup'),
                              ),
                              // G2 (handoff A): required when lowering a title.
                              const FieldSpec(
                                'reason',
                                'Reason (required when lowering the title; the member sees it)',
                                kind: FieldKind.multiline,
                                required: false,
                                maxLength: 500,
                              ),
                            ],
                            submit: (v) => saveMemberChange(
                              repository(c),
                              clanId: id,
                              memberId: uid,
                              currentRole: row.text('role') == 'leader'
                                  ? 'admin'
                                  : row.text('role'),
                              currentTitle: row.text('title', 'Pup'),
                              values: v,
                            ),
                            onSuccess: (_) {
                              Navigator.pop(sheet);
                              refresh();
                            },
                          ),
                        ),
                      ),
                      child: const Text('Manage'),
                    ),
                    ActionButton(
                      label: 'Remove',
                      tonal: true,
                      confirmation: 'Remove ${user['fullName']} from the clan?',
                      action: () => repository(
                        c,
                      ).request('clans/$id/members/$uid', method: 'DELETE'),
                      onSuccess: (_) => refresh(),
                    ),
                    if (membership['isLeader'] == true)
                      ActionButton(
                        label: 'Transfer leadership',
                        tonal: true,
                        confirmation:
                            'Make ${user['fullName']} the clan leader? You will give up leadership.',
                        action: () => repository(c).request(
                          'clans/$id/transfer-leader',
                          method: 'POST',
                          body: {'memberId': uid},
                        ),
                        onSuccess: (_) => refresh(),
                      ),
                  ],
                ),
            ],
          ),
        ),
      );
    },
  );
}

class ClanRequestsPage extends StatelessWidget {
  const ClanRequestsPage(this.id, {super.key, this.promotions = false});
  final String id;
  final bool promotions;
  @override
  Widget build(BuildContext c) {
    final resource = promotions ? 'title-requests' : 'requests';
    return CollectionView(
      path: 'clans/$id/$resource',
      empty: 'No pending requests.',
      builder: (d, row, r) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                row.object('userId')['fullName']?.toString() ?? 'Pack member',
                style: Theme.of(c).textTheme.titleMedium,
              ),
              Text(
                promotions
                    ? 'Requested title: ${row.text('requestedTitle')}'
                    : dateLabel(row.text('createdAt')),
              ),
              Text(row.text('status')),
              if (row.text('status') == 'pending')
                Wrap(
                  spacing: 8,
                  children: [
                    ActionButton(
                      label: 'Approve',
                      action: () => repository(c).request(
                        'clans/$id/$resource/${row.id}/approve',
                        method: 'POST',
                      ),
                      onSuccess: (_) => r(),
                    ),
                    if (promotions)
                      // G7 (handoff F): a denial needs a reason the member sees.
                      TextButton(
                        onPressed: () => showModalBottomSheet(
                          context: c,
                          isScrollControlled: true,
                          builder: (sheet) => SizedBox(
                            height: 380,
                            child: FeatureForm(
                              title: 'Decline this title request',
                              button: 'Decline',
                              fields: const [
                                FieldSpec(
                                  'reason',
                                  'Reason (5–500 characters; the member sees it)',
                                  kind: FieldKind.multiline,
                                  maxLength: 500,
                                ),
                              ],
                              submit: (v) => denyTitleRequest(
                                repository(c),
                                clanId: id,
                                requestId: row.id,
                                reason: '${v['reason'] ?? ''}',
                              ),
                              onSuccess: (_) {
                                Navigator.pop(sheet);
                                r();
                              },
                            ),
                          ),
                        ),
                        child: const Text('Decline'),
                      )
                    else
                      ActionButton(
                        label: 'Decline',
                        tonal: true,
                        action: () => repository(c).request(
                          'clans/$id/$resource/${row.id}/deny',
                          method: 'POST',
                        ),
                        onSuccess: (_) => r(),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class ClanActionPage extends StatelessWidget {
  const ClanActionPage(this.id, this.action, {super.key});
  final String id, action;
  @override
  Widget build(BuildContext c) => FeatureForm(
    title: action == 'invite' ? 'Invite a member' : 'Clan broadcast',
    fields: action == 'invite'
        ? const [FieldSpec('handle', 'Member handle')]
        : const [
            FieldSpec('message', 'Announcement', kind: FieldKind.multiline),
            FieldSpec(
              'durationDays',
              'Show for (days)',
              kind: FieldKind.integer,
              initial: '3',
            ),
          ],
    button: action == 'invite' ? 'Send invitation' : 'Publish broadcast',
    submit: (v) =>
        repository(c).request('clans/$id/$action', method: 'POST', body: v),
    onSuccess: (_) => c.pop(),
  );
}

class ClanFeedPage extends StatelessWidget {
  const ClanFeedPage(this.id, {super.key});
  final String id;
  @override
  Widget build(BuildContext c) => FeedPage(clanId: id);
}

/// G2 (handoff A): only what changed is sent. Lowering a title needs a reason;
/// `expectedTitle` lets the backend refuse a stale change (409 CLAN_TITLE_STALE).
Future<dynamic> saveMemberChange(
  AppRepository repo, {
  required String clanId,
  required String memberId,
  required String currentRole,
  required String currentTitle,
  required Json values,
}) async {
  final role = '${values['role'] ?? currentRole}';
  final title = '${values['title'] ?? currentTitle}';
  final reason = '${values['reason'] ?? ''}'.trim();
  final lowering =
      clanTitles.contains(currentTitle) &&
      clanTitles.indexOf(title) > clanTitles.indexOf(currentTitle);
  if (title != currentTitle && lowering && reason.isEmpty) {
    throw const AppFailure(
      'Give a reason when lowering a title. The member will see it.',
      code: 'CLAN_DEMOTION_REASON_REQUIRED',
    );
  }
  if (reason.length > 500) {
    throw const AppFailure('Keep the reason under 500 characters.');
  }
  if (role == currentRole && title == currentTitle) {
    throw const AppFailure('Nothing changed.');
  }
  dynamic result;
  if (role != currentRole) {
    result = await repo.request(
      'clans/$clanId/members/$memberId/role',
      method: 'PATCH',
      body: {'role': role},
    );
  }
  if (title != currentTitle) {
    result = await repo.request(
      'clans/$clanId/members/$memberId/title',
      method: 'PATCH',
      body: {
        'title': title,
        'expectedTitle': currentTitle,
        if (reason.isNotEmpty) 'reason': reason,
      },
    );
  }
  return result;
}

/// G7 (handoff F): `{ reason }` is required (5–500 characters).
Future<dynamic> denyTitleRequest(
  AppRepository repo, {
  required String clanId,
  required String requestId,
  required String reason,
}) {
  final r = reason.trim();
  if (r.length < 5 || r.length > 500) {
    return Future.error(
      const AppFailure(
        'Give a reason (5–500 characters). The member will see it.',
        code: 'CLAN_DENIAL_REASON_REQUIRED',
      ),
    );
  }
  return repo.request(
    'clans/$clanId/title-requests/$requestId/deny',
    method: 'POST',
    body: {'reason': r},
  );
}

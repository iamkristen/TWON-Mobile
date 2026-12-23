import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/theme.dart';
import '../../core/models.dart';
import '../../core/api.dart';
import '../../core/collection_cubit.dart';
import '../auth/auth_cubit.dart';
import '../../shared/widgets.dart';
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

class ClansPage extends StatefulWidget {
  const ClansPage({super.key});
  @override
  State<ClansPage> createState() => _ClansPageState();
}

class _ClansPageState extends State<ClansPage> {
  String q = '';

  /// UX-5B4m: the viewer's own clan (`clans/me`) drives the "Your clan" shortcut
  /// and Create clan eligibility. It loads once per signed-in account, beside the
  /// directory (which never waits for it); a new account gets a new loader, and the
  /// old one is closed, so a late answer for a previous account is dropped.
  @override
  Widget build(BuildContext c) {
    final account = c.select((AuthCubit auth) => auth.userId);
    return BlocProvider<DetailCubit>(
      key: ValueKey('clans-me:$account'),
      create: (c) => DetailCubit(repository(c), 'clans/me')..load(),
      child: BlocBuilder<DetailCubit, DetailState>(
        builder: (c, me) => _directory(c, _MyClan.of(me)),
      ),
    );
  }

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
            const SizedBox(width: 10),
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
                              onTap: () =>
                                  _open(c, '/clans/${mine.id}', recheck: true),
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
          builder: (d, clan, r) => Card(
            child: ListTile(
              contentPadding: const EdgeInsets.all(16),
              // A11Y-FINAL (R3): the avatar's initial letter is decoration; the
              // card is announced by the clan's name first, not "O, Open Pack".
              leading: ExcludeSemantics(
                child: MemberAvatar({
                  'avatar': clan.text('logo'),
                  'fullName': clan.text('name'),
                }),
              ),
              title: Text(
                clan.text('name'),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: Text(
                '${clan.text('country')} · ${clan.number('memberCount')} members',
              ),

              trailing: const Icon(Icons.chevron_right),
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
          leading: MemberAvatar({'avatar': mine.logo, 'fullName': mine.name}),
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

class ClanPage extends StatelessWidget {
  const ClanPage(this.id, {super.key});
  final String id;
  @override
  Widget build(BuildContext c) => DetailView(
    path: 'clans/$id',
    builder: (d, clan, refresh) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // A11Y-FINAL (V3): the banner is decorative (the clan's name is the
        // heading just below). Unlabelled, its image role merged into the
        // name/description group, which TalkBack then read as one large image.
        ExcludeSemantics(
          child: clan.text('logo').isEmpty
              ? const SizedBox(height: 160, child: WolfLandscape())
              : BrandImage(clan.text('logo'), height: 160),
        ),
        const SizedBox(height: 16),
        PageHeading(
          clan.text('name'),
          '${clan.number('memberCount')} members · ${clan.text('country')}',
        ),
        // A11Y-FINAL (V3): its own node, read after the name and member count.
        Semantics(container: true, child: Text(clan.text('description'))),
        const SizedBox(height: 16),
        if (clan.text('clanRules').isNotEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Clan rules\n${clan.text('clanRules')}'),
            ),
          ),
        if (clan.object('broadcastMessage').isNotEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                '📣 ${clan.object('broadcastMessage')['body'] ?? ''}',
              ),
            ),
          ),
        ResourcePanel(
          path: 'clans/$id/membership',
          builder: (m, membership, refreshMembership) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!membership.flag('isMember')) ...[
                if (membership.text('inviteStatus') == 'pending')
                  Wrap(
                    spacing: 8,
                    children: [
                      ActionButton(
                        label: 'Accept invitation',
                        action: () => repository(
                          c,
                        ).request('clans/$id/invites/accept', method: 'POST'),
                        onSuccess: (_) {
                          refresh();
                          refreshMembership();
                        },
                      ),
                      ActionButton(
                        label: 'Decline invitation',
                        tonal: true,
                        action: () => repository(
                          c,
                        ).request('clans/$id/invites/decline', method: 'POST'),
                        onSuccess: (_) => refreshMembership(),
                      ),
                    ],
                  )
                else
                  ActionButton(
                    label:
                        clan.object('joinRequirements')['requireApproval'] ==
                            true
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
                      refresh();
                      refreshMembership();
                    },
                  ),
                if (membership.text('requestStatus') == 'pending')
                  const Text('Your join request is awaiting approval.'),
              ],
              if (membership.flag('isMember')) ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Your title · ${membership.text('title', 'Pup')}',
                          style: Theme.of(c).textTheme.titleMedium,
                        ),
                        Text(
                          '${membership.number('titleScore')} promotion points',
                        ),
                        if (membership.text('nextTitle').isNotEmpty &&
                            membership.data['nextTitle'] != null)
                          Text(
                            '${membership.number('pointsToNext')} points to ${membership.text('nextTitle')}',
                          ),
                        const SizedBox(height: 8),
                        LinearProgressIndicator(
                          value:
                              (membership.data['titleProgress'] as num? ?? 0)
                                  .toDouble()
                                  .clamp(0, 100) /
                              100,
                        ),
                        if (membership.flag('canRequestPromotion'))
                          ActionButton(
                            label: 'Request promotion',
                            action: () => repository(c).request(
                              'clans/$id/title-requests',
                              method: 'POST',
                            ),
                            onSuccess: (_) => refreshMembership(),
                          ),
                      ],
                    ),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.dynamic_feed_outlined),
                  title: const Text('Clan posts'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => c.push('/clans/$id/feed'),
                ),
                if (clan.text('chatConversationId').isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.forum_outlined),
                    title: const Text('Clan chat'),
                    onTap: () =>
                        c.push('/messages/${clan.text('chatConversationId')}'),
                  ),
                ListTile(
                  leading: const Icon(Icons.group_outlined),
                  title: const Text('Members'),
                  onTap: () =>
                      c.push('/clans/$id/members', extra: membership.data),
                ),
                if (membership.flag('canEditClan'))
                  ListTile(
                    leading: const Icon(Icons.tune),
                    title: const Text('Clan settings'),
                    onTap: () => c.push('/clans/$id/edit', extra: clan.data),
                  ),
                if (membership.flag('canInvite'))
                  ListTile(
                    leading: const Icon(Icons.person_add_outlined),
                    title: const Text('Invite a member'),
                    onTap: () => c.push('/clans/$id/invite'),
                  ),
                if (membership.flag('canApproveJoinRequests'))
                  ListTile(
                    leading: const Icon(Icons.how_to_reg_outlined),
                    title: const Text('Join requests'),
                    onTap: () => c.push('/clans/$id/requests'),
                  ),
                if (membership.flag('canManageMembers'))
                  ListTile(
                    leading: const Icon(Icons.workspace_premium_outlined),
                    title: const Text('Promotion requests'),
                    onTap: () => c.push('/clans/$id/promotions'),
                  ),
                if (membership.flag('canBroadcast'))
                  ListTile(
                    leading: const Icon(Icons.campaign_outlined),
                    title: const Text('Broadcast to clan'),
                    onTap: () => c.push('/clans/$id/broadcast'),
                  ),
                if (membership.flag('canHostEvents'))
                  ListTile(
                    leading: const Icon(Icons.event_outlined),
                    title: const Text('Publish a gathering'),
                    onTap: () => c.push('/events/new'),
                  ),
                if (!membership.flag('isLeader'))
                  ActionButton(
                    label: 'Leave clan',
                    tonal: true,
                    confirmation:
                        'Leave this clan? Your clan membership will end.',
                    action: () => repository(
                      c,
                    ).request('clans/$id/leave', method: 'DELETE'),
                    onSuccess: (_) {
                      refresh();
                      refreshMembership();
                    },
                  ),
              ],
              TextButton(
                onPressed: () => showReport(c, 'clan', id),
                child: const Text('Report clan'),
              ),
            ],
          ),
        ),
      ],
    ),
  );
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

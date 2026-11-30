import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../core/models.dart';
import '../../core/theme.dart';
import '../../shared/widgets.dart';
import '../../shared/forms.dart';
import '../auth/auth_cubit.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});
  @override
  Widget build(BuildContext c) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      const PageHeading('Settings', ''),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: BlocBuilder<ThemeCubit, ThemeMode>(
            builder: (d, mode) => DropdownButtonFormField<ThemeMode>(
              initialValue: mode,
              decoration: const InputDecoration(labelText: 'Appearance'),
              items: ThemeMode.values
                  .map(
                    (v) => DropdownMenuItem(
                      value: v,
                      child: Text(
                        v.name[0].toUpperCase() + v.name.substring(1),
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (v) => d.read<ThemeCubit>().change(v!),
            ),
          ),
        ),
      ),
      Card(
        child: Column(
          children:
              [
                (
                  Icons.gavel_rounded,
                  'Chat moderation decisions',
                  '/settings/moderation',
                ),
                (
                  Icons.notifications_outlined,
                  'Notifications & privacy',
                  '/settings/preferences',
                ),
                (Icons.lock_outline, 'Password', '/settings/password'),
                (
                  Icons.verified_user_outlined,
                  'Two-step verification',
                  '/settings/2fa',
                ),
                (
                  Icons.devices_outlined,
                  'Signed-in devices',
                  '/settings/sessions',
                ),
                (Icons.support_agent, 'Support', '/support'),
                (
                  Icons.person_remove_outlined,
                  'Account deletion',
                  '/settings/deletion',
                ),
              ].map((row) {
                // Account deletion is destructive: shown in the error
                // colour so it never reads like an ordinary setting.
                final danger = row.$3 == '/settings/deletion';
                final color = danger ? Theme.of(c).colorScheme.error : null;
                return ListTile(
                  leading: Icon(row.$1, color: color),
                  title: Text(row.$2, style: TextStyle(color: color)),
                  trailing: Icon(Icons.chevron_right, color: color),
                  onTap: () => c.push(row.$3),
                );
              }).toList(),
        ),
      ),
      ActionButton(
        label: 'Sign out',
        tonal: true,
        confirmation: 'Sign out of TWON on this device?',
        action: () => c.read<AuthCubit>().logout(),
      ),
    ],
  );
}

class PreferencesPage extends StatelessWidget {
  const PreferencesPage({super.key});
  @override
  Widget build(BuildContext c) => ResourcePanel(
    path: 'users/me',
    builder: (d, user, r) {
      final prefs = user.object('preferences');
      final n = asJson(prefs['notifications']), p = asJson(prefs['privacy']);
      final ranking = asJson(prefs['ranking']);
      final quiet = asJson(n['quietHours']);
      return FeatureForm(
        title: 'Notifications & privacy',

        fields: [
          // D-N5: no "In-app notifications" switch here. The shared `inApp`
          // preference only controls WebApp pop-up alerts (Mobile has none), so
          // it is not shown or sent from Mobile; its stored value is kept.
          FieldSpec(
            'mentions',
            'Mentions',
            kind: FieldKind.toggle,
            initial: n['mentions'] ?? true,
          ),
          FieldSpec(
            'messages',
            'Messages',
            kind: FieldKind.toggle,
            initial: n['messages'] ?? true,
          ),
          // CHAT-5: push for messages. A notification never shows message text.
          FieldSpec(
            'push',
            'Push notifications for messages',
            kind: FieldKind.toggle,
            initial: n['push'] ?? true,
          ),
          FieldSpec(
            'pushPreview',
            'What a notification shows',
            kind: FieldKind.select,
            options: const ['generic', 'sender'],
            initial: n['pushPreview'] ?? 'generic',
            hint: 'generic: only "New message". sender: who it is from.',
          ),
          FieldSpec(
            'quietEnabled',
            'Quiet hours',
            kind: FieldKind.toggle,
            initial: quiet['enabled'] == true,
          ),
          FieldSpec(
            'quietStart',
            'Quiet from (HH:MM)',
            initial: quiet['start'] ?? '22:00',
            maxLength: 5,
          ),
          FieldSpec(
            'quietEnd',
            'Quiet until (HH:MM)',
            initial: quiet['end'] ?? '07:00',
            maxLength: 5,
          ),
          FieldSpec(
            'quietZone',
            'Time zone',
            initial: quiet['timezone'] ?? 'Asia/Kathmandu',
            maxLength: 64,
            hint: 'For example Asia/Kathmandu or Europe/London.',
          ),
          FieldSpec(
            'showOnline',
            'Show that I am online (direct messages)',
            kind: FieldKind.select,
            options: const ['nobody', 'following', 'everyone'],
            initial: p['showOnline'] ?? 'nobody',
            hint:
                'Off unless you choose; you only see others\' if you share yours.',
          ),
          FieldSpec(
            'showTyping',
            'Show when I am typing',
            kind: FieldKind.toggle,
            initial: p['showTyping'] == true,
          ),
          FieldSpec(
            'showLocation',
            'Show location on my profile',
            kind: FieldKind.toggle,
            initial: p['showLocation'] ?? true,
          ),
          // CHAT-2: existing conversations are not affected.
          FieldSpec(
            'whoCanMessage',
            'Who can message me',
            kind: FieldKind.select,
            options: const ['everyone', 'following', 'nobody'],
            initial: p['whoCanMessage'] ?? 'everyone',
            hint:
                'Following: people you follow; others send a request. Nobody: no one new.',
          ),
          // G3 (handoff B): off by default; off hides you from leaderboards
          // and your total from others at once.
          FieldSpec(
            'rankingPublic',
            'Show me on public leaderboards and show my Pack Points on my profile',
            kind: FieldKind.toggle,
            initial: ranking['public'] == true,
            hint:
                'When off, you are hidden from leaderboards and others see your points as private.',
          ),
        ],
        submit: (v) => repository(c).request(
          'users/me',
          method: 'PATCH',
          body: {
            'preferences': {
              'notifications': {
                'mentions': v['mentions'],
                'messages': v['messages'],
                'push': v['push'],
                'pushPreview': v['pushPreview'],
                'quietHours': {
                  'enabled': v['quietEnabled'] == true,
                  'start': '${v['quietStart']}'.trim(),
                  'end': '${v['quietEnd']}'.trim(),
                  'timezone': '${v['quietZone']}'.trim(),
                },
              },
              'privacy': {
                'showLocation': v['showLocation'],
                'whoCanMessage': v['whoCanMessage'],
                'showOnline': v['showOnline'],
                'showTyping': v['showTyping'],
              },
              'ranking': {'public': v['rankingPublic'] == true},
            },
          },
        ),
        onSuccess: (_) {
          c.read<AuthCubit>().refreshProfile();
          notice(c, 'Preferences saved.');
        },
      );
    },
  );
}

class PasswordPage extends StatelessWidget {
  const PasswordPage({super.key});
  @override
  Widget build(BuildContext c) => FeatureForm(
    title: 'Change password',
    description: 'Your other sessions will be signed out.',
    fields: const [
      FieldSpec(
        'currentPassword',
        'Current password',
        kind: FieldKind.password,
      ),
      FieldSpec('newPassword', 'New password', kind: FieldKind.password),
      FieldSpec(
        'confirmation',
        'Confirm new password',
        kind: FieldKind.password,
      ),
    ],
    submit: (v) async {
      if (v['newPassword'] != v['confirmation']) {
        throw const AppFailure('New passwords do not match.');
      }
      if ((v['newPassword'] as String).length < 8) {
        throw const AppFailure('Use at least 8 characters.');
      }
      return repository(c).request(
        'auth/change-password',
        method: 'POST',
        body: {
          'currentPassword': v['currentPassword'],
          'newPassword': v['newPassword'],
        },
      );
    },
    onSuccess: (v) async {
      await c.read<AuthCubit>().accept(asJson(v));
      if (c.mounted) {
        notice(c, 'Password updated.');
        c.pop();
      }
    },
  );
}

class SessionsPage extends StatelessWidget {
  const SessionsPage({super.key});
  @override
  Widget build(BuildContext c) => CollectionView(
    path: 'auth/sessions',
    header: const PageHeading(
      'Signed-in devices',
      'Remove access for any device you do not recognize.',
    ),
    builder: (d, s, r) => Card(
      child: ListTile(
        leading: const Icon(Icons.devices),
        title: Text(s.text('deviceLabel', 'Device')),
        subtitle: Text(
          '${s.text('ip')}\nLast active ${dateLabel(s.text('lastSeenAt'))}',
        ),
        trailing: ActionButton(
          label: 'Sign out',
          tonal: true,
          confirmation:
              'Sign this session out? This can include your current device.',
          // SEC-021: the stable session id; older servers only list the jti.
          action: () =>
              repository(c).request(sessionRevokePath(s), method: 'DELETE'),
          onSuccess: (_) => r(),
        ),
      ),
    ),
  );
}

class TwoFactorPage extends StatefulWidget {
  const TwoFactorPage({super.key});
  @override
  State<TwoFactorPage> createState() => _TwoFactorPageState();
}

class _TwoFactorPageState extends State<TwoFactorPage> {
  Json? setup;
  List<String> recovery = [];
  int revision = 0;
  // SEC-007: setup and enable both need the current password. Entered once for
  // setup, kept only in memory for the confirming step, then cleared.
  String? setupPassword;
  @override
  Widget build(BuildContext c) => ResourcePanel(
    key: ValueKey(revision),
    path: 'auth/2fa/status',
    builder: (d, status, r) => ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const PageHeading(
          'Two-step verification',
          'Protect your account with an authenticator app.',
        ),
        if (recovery.isNotEmpty) ...[
          const Text(
            'Save these recovery codes somewhere safe. Each can be used once.',
          ),
          SelectableText(recovery.join('\n')),
          TextButton(
            onPressed: () => setState(() => recovery = []),
            child: const Text('I saved my codes'),
          ),
        ] else if (status.flag('enabled'))
          SizedBox(
            height: 420,
            child: FeatureForm(
              title: 'Disable verification',
              description: 'You will need to sign in again afterwards.',
              fields: const [
                FieldSpec('password', 'Password', kind: FieldKind.password),
                FieldSpec(
                  'token',
                  'Authenticator code or recovery code (XXXX-XXXX)',
                ),
              ],
              submit: (v) => repository(
                c,
              ).request('auth/2fa/disable', method: 'POST', body: v),
              onSuccess: (_) async {
                await c.read<AuthCubit>().logout();
              },
            ),
          )
        else if (setup == null)
          SizedBox(
            height: 320,
            child: FeatureForm(
              title: 'Set up authenticator',
              description: 'Confirm your password to start.',
              button: 'Continue',
              fields: const [
                FieldSpec(
                  'currentPassword',
                  'Current password',
                  kind: FieldKind.password,
                ),
              ],
              submit: (v) {
                setupPassword = v['currentPassword'] as String?;
                return repository(
                  c,
                ).request('auth/2fa/setup', method: 'POST', body: v);
              },
              onSuccess: (v) => setState(() => setup = asJson(v)),
            ),
          )
        else ...[
          Center(
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(16),
              child: QrImageView(
                data: setup!['otpauthUrl'] as String,
                size: 200,
              ),
            ),
          ),
          const SizedBox(height: 16),
          const Text('Scan this QR code, or enter this secret manually:'),
          SelectableText('${setup!['secret']}'),
          SizedBox(
            height: 320,
            child: FeatureForm(
              title: 'Confirm setup',
              fields: const [
                FieldSpec('token', 'Six-digit code', maxLength: 6),
              ],
              submit: (v) => repository(c).request(
                'auth/2fa/enable',
                method: 'POST',
                body: {...v, 'currentPassword': setupPassword ?? ''},
              ),
              onSuccess: (v) async {
                final result = asJson(v);
                // Every earlier session ended; keep this device signed in.
                await c.read<AuthCubit>().accept(result);
                if (!mounted) return;
                setState(() {
                  recovery = List<String>.from(result['recoveryCodes'] ?? []);
                  setup = null;
                  setupPassword = null;
                  revision++;
                });
              },
            ),
          ),
        ],
      ],
    ),
  );
}

class DeletionPage extends StatelessWidget {
  const DeletionPage({super.key});
  @override
  Widget build(BuildContext c) => DetailView(
    path: 'users/me',
    builder: (d, user, r) {
      final deletion = user.object('deletion');
      final pending =
          deletion['requestedAt'] != null ||
          user.data['accountDeletionRequestedAt'] != null;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PageHeading(
            'Account deletion',
            'A deletion request is reviewed by support after the grace period.',
          ),
          const Text(
            'Request deletion only if you want to close your TWON account. You can cancel until the request is processed.',
          ),
          const SizedBox(height: 24),
          if (pending)
            ActionButton(
              label: 'Cancel deletion request',
              confirmation: 'Keep your account and cancel deletion?',
              action: () => repository(
                c,
              ).request('users/me/delete-request', method: 'DELETE'),
              onSuccess: (_) async {
                r();
                await c.read<AuthCubit>().refreshProfile();
              },
            )
          else
            // SEC-020: confirmed with the password and, with 2FA on, a code.
            FeatureForm(
              embedded: true,
              title: 'Request account deletion',
              description: 'Confirm it is you. You will be signed out.',
              button: 'Request account deletion',
              fields: [
                const FieldSpec(
                  'currentPassword',
                  'Current password',
                  kind: FieldKind.password,
                ),
                if (user.flag('twoFactorEnabled'))
                  const FieldSpec(
                    'token',
                    'Authenticator code or recovery code (XXXX-XXXX)',
                    maxLength: 9,
                  ),
              ],
              submit: (v) => repository(c).request(
                'users/me/delete-request',
                method: 'POST',
                body: deletionRequestBody(v),
              ),
              onSuccess: (_) => c.read<AuthCubit>().logout(),
            ),
        ],
      );
    },
  );
}

/// SEC-020: the deletion request body; the code is sent only when entered.
Json deletionRequestBody(Json values) {
  final token = '${values['token'] ?? ''}'.trim();
  return {
    'currentPassword': '${values['currentPassword'] ?? ''}',
    if (token.isNotEmpty) 'token': token,
  };
}

/// SEC-021: devices are revoked by their stable session id; older servers list only the jti.
String sessionRevokePath(Entity session) {
  final id = session.text('id');
  return 'auth/sessions/${id.isEmpty ? session.text('jti') : id}';
}

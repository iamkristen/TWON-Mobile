import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../core/device_time_zone.dart';
import '../../core/models.dart';
import '../../core/theme.dart';
import '../../shared/widgets.dart';
import '../../shared/forms.dart';
import '../auth/auth_cubit.dart';

/// Settings, aligned with the WebApp Settings page (its sections, names and
/// order), built from native rows. Shared settings are read from and saved to
/// `users/me` (the same `preferences` the WebApp uses); each change is saved
/// on its own, as on the web, and the screen refreshes the profile when it
/// opens so changes made on another device show up.
///
/// Not shown on Mobile, by design:
/// * "In-app Alerts" (`inApp`) and "Messages" (`messages`): on the WebApp they
///   only control its pop-up alerts and sounds; Mobile has neither and the
///   server does not use them. Their stored values are never sent from here.
/// * "Notifications on this browser": a per-browser push subscription; this
///   app has no device push yet.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

enum _SaveState { idle, saving }

class _SettingsPageState extends State<SettingsPage>
    with WidgetsBindingObserver {
  /// Values chosen here and not yet confirmed by the server, as
  /// `group.key` -> value, so a switch moves at once and stays put.
  final Map<String, Object?> _pending = {};
  _SaveState _save = _SaveState.idle;
  int _decisions = 0;

  /// The device's IANA time zone: the starting quiet-hours zone when none is
  /// saved, as on the WebApp (which uses the browser's). Read only; opening
  /// this page never saves it.
  String? _deviceZone;
  bool _deviceZoneRead = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Another device may have changed something since the session was saved.
    context.read<AuthCubit>().refreshProfile();
    _loadDecisions();
    _readDeviceZone();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// The device's zone may have changed while the app was in the background.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _readDeviceZone();
  }

  Future<void> _readDeviceZone() async {
    final zone = await DeviceTimeZone.read();
    if (mounted) {
      setState(() {
        _deviceZone = zone;
        _deviceZoneRead = true;
      });
    }
  }

  /// CHAT-2: like the WebApp, the decisions entry appears only when there are some.
  Future<void> _loadDecisions() async {
    try {
      final rows = await repository(context).request('moderation/mine');
      if (mounted && rows is List) setState(() => _decisions = rows.length);
    } catch (_) {
      // Optional entry: without the list it simply stays hidden.
    }
  }

  Future<void> _update(String group, String key, Object? value) async {
    final api = repository(context);
    final auth = context.read<AuthCubit>();
    setState(() {
      _pending['$group.$key'] = value;
      _save = _SaveState.saving;
    });
    try {
      await api.request(
        'users/me',
        method: 'PATCH',
        body: {
          'preferences': {
            group: {key: value},
          },
        },
      );
      await auth.refreshProfile();
      if (!mounted) return;
      setState(() {
        _pending.remove('$group.$key');
        _save = _SaveState.idle;
      });
      notice(context, 'Settings saved.');
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _pending.remove('$group.$key');
        _save = _SaveState.idle;
      });
      notice(
        context,
        error is AppFailure
            ? error.message
            : 'Unable to save. Please try again.',
      );
    }
  }

  @override
  Widget build(BuildContext c) => BlocBuilder<AuthCubit, AuthState>(
    builder: (c, auth) {
      final user = auth.user ?? const <String, dynamic>{};
      final prefs = asJson(user['preferences']);
      Object? pref(String group, String key, Object? fallback) {
        if (_pending.containsKey('$group.$key')) return _pending['$group.$key'];
        return asJson(prefs[group])[key] ?? fallback;
      }

      final busy = _save == _SaveState.saving;
      final quiet = asJson(pref('notifications', 'quietHours', null));
      final quietOn = quiet['enabled'] == true;
      // A saved zone is always kept; without one, the device's zone (or UTC
      // when it cannot be read) is shown, and saved only with a change the
      // user makes to quiet hours.
      final savedZone = '${quiet['timezone'] ?? ''}'.trim();
      final zone = savedZone.isNotEmpty
          ? savedZone
          : _deviceZone ?? DeviceTimeZone.fallback;
      final String? zoneNote;
      if (savedZone.isEmpty) {
        zoneNote = _deviceZone != null
            ? 'This device’s time zone'
            : _deviceZoneRead
            ? 'This device’s time zone is unavailable; using UTC'
            : null;
      } else {
        zoneNote = _deviceZone != null && _deviceZone != savedZone
            ? 'This device is set to $_deviceZone'
            : null;
      }
      Json quietWith(Json patch) => {
        'enabled': quietOn,
        'start': quiet['start'] ?? '22:00',
        'end': quiet['end'] ?? '07:00',
        'timezone': zone,
        ...patch,
      };
      final blocked = (user['blockedUserIds'] as List?)?.length ?? 0;
      final verified = user['isIdentityVerified'] == true;
      final email = '${user['email'] ?? ''}';
      final deletionFor = '${user['accountDeletionScheduledFor'] ?? ''}';
      final deletionPending =
          deletionFor.isNotEmpty || user['accountDeletionRequestedAt'] != null;

      return ListTileTheme(
        data: _rowTheme(c),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            const PageHeading('Settings', ''),
            _Section(
              title: 'Account',
              children: [
                _LinkRow(
                  icon: Icons.edit_outlined,
                  title: 'Edit profile',
                  onTap: () => c.push('/profile/edit', extra: user),
                ),
                _InfoRow(
                  icon: Icons.mail_outline_rounded,
                  title: 'Email',
                  value: email,
                ),
                _LinkRow(
                  icon: Icons.lock_outline_rounded,
                  title: 'Security',
                  onTap: () => c.push('/settings/security'),
                ),
                _LinkRow(
                  icon: verified
                      ? Icons.verified_rounded
                      : Icons.verified_user_outlined,
                  iconColor: verified ? Colors.green.shade600 : null,
                  title: 'Identity verification',
                  value: verified ? 'Verified' : 'Not verified',
                  onTap: () => c.push('/verification'),
                ),
              ],
            ),
            _Section(
              title: 'Appearance',
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Semantics(
                    container: true,
                    label: 'Theme on this device',
                    child: BlocBuilder<ThemeCubit, ThemeMode>(
                      builder: (d, mode) {
                        // At large text sizes the labels need the room the
                        // icons take, so "System" never breaks mid-word.
                        final roomy = !_largeText(d);
                        ButtonSegment<ThemeMode> segment(
                          ThemeMode value,
                          IconData icon,
                          String label,
                        ) => ButtonSegment(
                          value: value,
                          icon: roomy ? Icon(icon, size: 18) : null,
                          label: Text(label, softWrap: false),
                        );
                        return SegmentedButton<ThemeMode>(
                          showSelectedIcon: false,
                          expandedInsets: EdgeInsets.zero,
                          segments: [
                            segment(
                              ThemeMode.light,
                              Icons.light_mode_outlined,
                              'Light',
                            ),
                            segment(
                              ThemeMode.dark,
                              Icons.dark_mode_outlined,
                              'Dark',
                            ),
                            segment(
                              ThemeMode.system,
                              Icons.brightness_auto_outlined,
                              'System',
                            ),
                          ],
                          selected: {mode},
                          onSelectionChanged: (s) =>
                              d.read<ThemeCubit>().change(s.first),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
            _Section(
              title: 'Notifications',
              children: [
                _SwitchRow(
                  icon: Icons.alternate_email_rounded,
                  title: 'Mentions',
                  value: pref('notifications', 'mentions', true) == true,
                  onChanged: busy
                      ? null
                      : (v) => _update('notifications', 'mentions', v),
                ),
              ],
            ),
            _Section(
              title: 'Messages & privacy',
              children: [
                _SwitchRow(
                  icon: Icons.notifications_none_rounded,
                  title: 'Push notifications',
                  value: pref('notifications', 'push', true) == true,
                  onChanged: busy
                      ? null
                      : (v) => _update('notifications', 'push', v),
                ),
                _ChoiceRow(
                  icon: Icons.visibility_outlined,
                  title: 'Notification preview',
                  sheetTitle: 'What a notification shows',
                  note: 'Message text is never shown in a notification.',
                  value: '${pref('notifications', 'pushPreview', 'generic')}',
                  options: const {
                    'generic': 'Only “New message”',
                    'sender': 'Who it is from',
                  },
                  short: const {'generic': 'New message', 'sender': 'Sender'},
                  enabled: !busy,
                  onChanged: (v) => _update('notifications', 'pushPreview', v),
                ),
                _SwitchRow(
                  icon: Icons.bedtime_outlined,
                  title: 'Quiet hours',
                  value: quietOn,
                  onChanged: busy
                      ? null
                      : (v) => _update(
                          'notifications',
                          'quietHours',
                          quietWith({'enabled': v}),
                        ),
                ),
                if (quietOn) ...[
                  _TimeRow(
                    title: 'From',
                    value: '${quiet['start'] ?? '22:00'}',
                    enabled: !busy,
                    onChanged: (v) => _update(
                      'notifications',
                      'quietHours',
                      quietWith({'start': v}),
                    ),
                  ),
                  _TimeRow(
                    title: 'Until',
                    value: '${quiet['end'] ?? '07:00'}',
                    enabled: !busy,
                    onChanged: (v) => _update(
                      'notifications',
                      'quietHours',
                      quietWith({'end': v}),
                    ),
                  ),
                  _TextRow(
                    title: 'Time zone',
                    value: zone,
                    note: zoneNote,
                    hint: 'For example Asia/Kathmandu or Europe/London.',
                    enabled: !busy,
                    onChanged: (v) => _update(
                      'notifications',
                      'quietHours',
                      quietWith({'timezone': v}),
                    ),
                  ),
                ],
                _ChoiceRow(
                  icon: Icons.circle_outlined,
                  title: 'Online status',
                  sheetTitle: 'Show that I am online (direct messages)',
                  value: '${pref('privacy', 'showOnline', 'nobody')}',
                  options: const {
                    'nobody': 'Nobody',
                    'following': 'People I follow',
                    'everyone': 'Everyone I chat with',
                  },
                  short: const {
                    'nobody': 'Nobody',
                    'following': 'Following',
                    'everyone': 'Everyone',
                  },
                  enabled: !busy,
                  onChanged: (v) => _update('privacy', 'showOnline', v),
                ),
                _SwitchRow(
                  icon: Icons.keyboard_outlined,
                  title: 'Typing indicator',
                  value: pref('privacy', 'showTyping', false) == true,
                  onChanged: busy
                      ? null
                      : (v) => _update('privacy', 'showTyping', v),
                ),
              ],
            ),
            if (_decisions > 0)
              _Section(
                title: 'Chat moderation decisions',
                children: [
                  _LinkRow(
                    icon: Icons.gavel_rounded,
                    title: _decisions == 1
                        ? '1 decision about your messages'
                        : '$_decisions decisions about your messages',
                    onTap: () async {
                      await c.push('/settings/moderation');
                      _loadDecisions();
                    },
                  ),
                ],
              ),
            _Section(
              title: 'Privacy',
              children: [
                _SwitchRow(
                  icon: Icons.location_on_outlined,
                  title: 'Show location',
                  value: pref('privacy', 'showLocation', true) == true,
                  onChanged: busy
                      ? null
                      : (v) => _update('privacy', 'showLocation', v),
                ),
                _ChoiceRow(
                  icon: Icons.chat_bubble_outline_rounded,
                  title: 'Who can message me',
                  note: 'Your existing conversations are not affected.',
                  value: '${pref('privacy', 'whoCanMessage', 'everyone')}',
                  options: const {
                    'everyone': 'Everyone',
                    'following': 'People I follow (others send a request)',
                    'nobody': 'Nobody new',
                  },
                  short: const {
                    'everyone': 'Everyone',
                    'following': 'Following',
                    'nobody': 'Nobody new',
                  },
                  enabled: !busy,
                  onChanged: (v) => _update('privacy', 'whoCanMessage', v),
                ),
                _SwitchRow(
                  icon: Icons.leaderboard_outlined,
                  title: 'Show on leaderboards',
                  value: pref('ranking', 'public', false) == true,
                  onChanged: busy
                      ? null
                      : (v) => _update('ranking', 'public', v),
                ),
                _LinkRow(
                  icon: Icons.person_off_outlined,
                  title: 'Blocked accounts',
                  value: blocked > 0 ? '$blocked' : null,
                  onTap: () => c.push('/settings/blocked'),
                ),
              ],
            ),
            _Section(
              title: 'Help',
              children: [
                _LinkRow(
                  icon: Icons.help_outline_rounded,
                  title: 'Help & support',
                  onTap: () => c.push('/support'),
                ),
              ],
            ),
            _Section(
              title: 'Danger zone',
              danger: true,
              children: [
                _LinkRow(
                  icon: Icons.logout_rounded,
                  title: 'Sign out',
                  danger: true,
                  onTap: () async {
                    final auth = c.read<AuthCubit>();
                    if (await confirm(
                      c,
                      'Sign out',
                      'Sign out of TWON on this device?',
                    )) {
                      await auth.logout();
                    }
                  },
                ),
                _LinkRow(
                  icon: Icons.person_remove_outlined,
                  title: deletionPending
                      ? 'Cancel deletion request'
                      : 'Request account deletion',
                  subtitle: deletionPending
                      ? (deletionFor.isEmpty
                            ? 'Scheduled for deletion'
                            : 'Review after ${dateLabel(deletionFor)}')
                      : null,
                  danger: true,
                  onTap: () => c.push('/settings/deletion'),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

/// Compact rows: 52 dp minimum (never a fixed height, so large text grows the
/// row instead of clipping it), 20 dp muted leading icons, 16 dp insets.
ListTileThemeData _rowTheme(BuildContext c) {
  final scheme = Theme.of(c).colorScheme;
  return ListTileThemeData(
    minTileHeight: 52,
    minVerticalPadding: 8,
    contentPadding: const EdgeInsets.symmetric(horizontal: 16),
    horizontalTitleGap: 14,
    minLeadingWidth: 20,
    iconColor: scheme.onSurfaceVariant,
    titleTextStyle: Theme.of(
      c,
    ).textTheme.bodyLarge?.copyWith(color: scheme.onSurface, height: 1.3),
    subtitleTextStyle: Theme.of(
      c,
    ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
  );
}

/// Large text or a narrow screen: short values move under the title instead
/// of squeezing it from the right.
bool _largeText(BuildContext c) =>
    MediaQuery.textScalerOf(c).scale(14) > 14 * 1.3;

bool _stackValue(BuildContext c) =>
    _largeText(c) || MediaQuery.sizeOf(c).width < 360;

/// A muted value beside the trailing glyph, or nothing when it is stacked.
Widget _trailing(BuildContext c, String? value, IconData glyph, Color? tint) {
  final scheme = Theme.of(c).colorScheme;
  final icon = Icon(glyph, size: 20, color: tint ?? scheme.onSurfaceVariant);
  if (value == null || value.isEmpty || _stackValue(c)) return icon;
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(c).width * .34),
        child: Text(
          value,
          textAlign: TextAlign.end,
          style: Theme.of(c).textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
      const SizedBox(width: 4),
      icon,
    ],
  );
}

/// A titled group of rows: a small muted heading over one card.
class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.children,
    this.danger = false,
  });
  final String title;
  final List<Widget> children;
  final bool danger;
  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            // Its own node, so the heading is not merged with the rows below.
            child: Semantics(
              container: true,
              header: true,
              child: Text(
                title,
                style: Theme.of(c).textTheme.labelLarge?.copyWith(
                  color: danger ? scheme.error : scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i > 0) const Divider(height: 1, indent: 50, endIndent: 0),
                  children[i],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LinkRow extends StatelessWidget {
  const _LinkRow({
    required this.icon,
    required this.title,
    required this.onTap,
    this.value,
    this.subtitle,
    this.iconColor,
    this.danger = false,
  });
  final IconData icon;
  final String title;

  /// A short status shown at the end of the row (under the title when the
  /// text is large).
  final String? value;

  /// Essential status only, always under the title.
  final String? subtitle;
  final Color? iconColor;
  final bool danger;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext c) {
    final color = danger ? Theme.of(c).colorScheme.error : null;
    final stacked = value != null && value!.isNotEmpty && _stackValue(c);
    final below = subtitle ?? (stacked ? value : null);
    return ListTile(
      leading: Icon(icon, size: 20, color: iconColor ?? color),
      title: Text(title, style: TextStyle(color: color)),
      subtitle: below == null ? null : Text(below),
      trailing: _trailing(c, value, Icons.chevron_right_rounded, null),
      onTap: onTap,
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.title,
    required this.value,
  });
  final IconData icon;
  final String title, value;
  @override
  Widget build(BuildContext c) => ListTile(
    leading: Icon(icon, size: 20),
    title: Text(title),
    subtitle: value.isEmpty ? null : Text(value),
  );
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.icon,
    required this.title,
    required this.value,
    required this.onChanged,
  });
  final IconData icon;
  final String title;
  final bool value;
  final ValueChanged<bool>? onChanged;
  @override
  Widget build(BuildContext c) => SwitchListTile(
    secondary: Icon(icon, size: 20),
    title: Text(title),
    value: value,
    onChanged: onChanged,
  );
}

/// One choice from a short list, picked in a bottom sheet. The row shows a
/// short label; the sheet carries the full wording and any note.
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    required this.icon,
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
    this.short = const {},
    this.sheetTitle,
    this.enabled = true,
    this.note,
  });
  final IconData icon;
  final String title, value;
  final String? sheetTitle, note;
  final Map<String, String> options, short;
  final bool enabled;
  final ValueChanged<String> onChanged;
  @override
  Widget build(BuildContext c) {
    final key = options.containsKey(value) ? value : options.keys.first;
    final label = short[key] ?? options[key]!;
    final stacked = _stackValue(c);
    return ListTile(
      enabled: enabled,
      leading: Icon(icon, size: 20),
      title: Text(title),
      subtitle: stacked ? Text(label) : null,
      trailing: _trailing(c, label, Icons.unfold_more_rounded, null),
      onTap: () async {
        final picked = await showModalBottomSheet<String>(
          context: c,
          showDragHandle: true,
          builder: (s) => SafeArea(
            child: RadioGroup<String>(
              groupValue: value,
              onChanged: (v) => Navigator.pop(s, v),
              child: ListView(
                shrinkWrap: true,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(
                            sheetTitle ?? title,
                            style: Theme.of(s).textTheme.titleMedium,
                          ),
                        ),
                        if (note != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            note!,
                            style: Theme.of(s).textTheme.bodySmall?.copyWith(
                              color: Theme.of(s).colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  for (final o in options.entries)
                    RadioListTile<String>(value: o.key, title: Text(o.value)),
                ],
              ),
            ),
          ),
        );
        if (picked != null && picked != value) onChanged(picked);
      },
    );
  }
}

/// Indented under Quiet hours, aligned with the row titles above.
const _subRowPadding = EdgeInsets.only(left: 50, right: 16);

class _TimeRow extends StatelessWidget {
  const _TimeRow({
    required this.title,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });
  final String title, value;
  final bool enabled;
  final ValueChanged<String> onChanged;
  @override
  Widget build(BuildContext c) => ListTile(
    enabled: enabled,
    contentPadding: _subRowPadding,
    title: Text(title),
    trailing: Text(
      value,
      style: Theme.of(c).textTheme.bodyLarge?.copyWith(
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    ),
    onTap: () async {
      final parts = value.split(':');
      final picked = await showTimePicker(
        context: c,
        initialTime: TimeOfDay(
          hour: int.tryParse(parts.first) ?? 22,
          minute: int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0,
        ),
        builder: (d, child) => MediaQuery(
          data: MediaQuery.of(d).copyWith(alwaysUse24HourFormat: true),
          child: child!,
        ),
      );
      if (picked == null) return;
      String two(int n) => n.toString().padLeft(2, '0');
      final next = '${two(picked.hour)}:${two(picked.minute)}';
      if (next != value) onChanged(next);
    },
  );
}

class _TextRow extends StatelessWidget {
  const _TextRow({
    required this.title,
    required this.value,
    required this.onChanged,
    this.hint,
    this.note,
    this.enabled = true,
  });
  final String title, value;
  final String? hint;

  /// Where the value comes from, when that is not obvious (a second line).
  final String? note;
  final bool enabled;
  final ValueChanged<String> onChanged;
  @override
  Widget build(BuildContext c) => ListTile(
    enabled: enabled,
    contentPadding: _subRowPadding,
    title: Text(title),
    subtitle: Text(note == null ? value : '$value\n$note'),
    trailing: const Icon(Icons.edit_outlined, size: 20),
    onTap: () async {
      final next = await showDialog<String>(
        context: c,
        builder: (_) => _TextDialog(title: title, value: value, hint: hint),
      );
      if (next != null && next.isNotEmpty && next != value) onChanged(next);
    },
  );
}

class _TextDialog extends StatefulWidget {
  const _TextDialog({required this.title, required this.value, this.hint});
  final String title, value;
  final String? hint;
  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final text = TextEditingController(text: widget.value);
  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: text,
      autofocus: true,
      maxLength: 64,
      decoration: InputDecoration(helperText: widget.hint),
      onSubmitted: (v) => Navigator.pop(c, v.trim()),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(c),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(c, text.text.trim()),
        child: const Text('Save'),
      ),
    ],
  );
}

/// The WebApp's Security page as a native hub: password, two-factor
/// authentication and login activity, each on its own screen.
class SecurityPage extends StatelessWidget {
  const SecurityPage({super.key});
  @override
  Widget build(BuildContext c) => BlocBuilder<AuthCubit, AuthState>(
    builder: (c, auth) {
      final twoFactor = auth.user?['twoFactorEnabled'];
      return ListTileTheme(
        data: _rowTheme(c),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            const PageHeading(
              'Security',
              'Password, two-factor authentication, login activity',
            ),
            _Section(
              title: 'Sign-in protection',
              children: [
                _LinkRow(
                  icon: Icons.password_rounded,
                  title: 'Change password',
                  subtitle: 'Your other sessions will be signed out',
                  onTap: () => c.push('/settings/password'),
                ),
                _LinkRow(
                  icon: Icons.shield_outlined,
                  title: 'Two-factor authentication',
                  value: switch (twoFactor) {
                    true => 'On',
                    false => 'Off',
                    _ => null,
                  },
                  subtitle: twoFactor is bool
                      ? null
                      : 'Protect your account with an authenticator app',
                  onTap: () => c.push('/settings/2fa'),
                ),
                _LinkRow(
                  icon: Icons.devices_outlined,
                  title: 'Login activity',
                  subtitle: 'See and sign out devices that use your account',
                  onTap: () => c.push('/settings/sessions'),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

/// SEC-BLOCK-1: people I have blocked, from `GET users/me/blocked-users`,
/// each unblocked with `DELETE users/me/blocked-users/:id` after a confirmation.
class BlockedAccountsPage extends StatefulWidget {
  const BlockedAccountsPage({super.key});
  @override
  State<BlockedAccountsPage> createState() => _BlockedAccountsPageState();
}

class _BlockedAccountsPageState extends State<BlockedAccountsPage> {
  final _reload = ValueNotifier(0);
  @override
  void dispose() {
    _reload.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => CollectionView(
    path: 'users/me/blocked-users',
    reload: _reload,
    empty:
        'You haven’t blocked anyone. When you block someone from their profile, they’ll appear here so you can unblock them later.',
    header: const PageHeading(
      'Blocked accounts',
      'People you block can’t find your profile, see your posts or message you. They aren’t told when you block or unblock them.',
    ),
    builder: (d, account, refresh) {
      final unavailable = account.flag('unavailable');
      final name = account.text('fullName').isNotEmpty
          ? account.text('fullName')
          : account.text('handle').isNotEmpty
          ? '@${account.text('handle')}'
          : 'Unavailable account';
      return Card(
        child: ListTile(
          leading: MemberAvatar(account.data),
          title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: account.text('handle').isEmpty || unavailable
              ? (unavailable ? const Text('Account unavailable') : null)
              : Text('@${account.text('handle')}'),
          trailing: _UnblockButton(
            id: account.id,
            name: name,
            unavailable: unavailable,
            onDone: () {
              _reload.value++;
              c.read<AuthCubit>().refreshProfile();
            },
          ),
        ),
      );
    },
  );
}

class _UnblockButton extends StatelessWidget {
  const _UnblockButton({
    required this.id,
    required this.name,
    required this.unavailable,
    required this.onDone,
  });
  final String id, name;
  final bool unavailable;
  final VoidCallback onDone;
  @override
  Widget build(BuildContext c) => ActionButton(
    semanticLabel: 'Unblock $name',
    label: 'Unblock',
    tonal: true,
    confirmation: unavailable
        ? 'This account isn’t available any more. Unblocking removes it from your list.'
        : 'They’ll be able to find your profile and posts and message you again. They won’t be notified.',
    action: () =>
        repository(c).request('users/me/blocked-users/$id', method: 'DELETE'),
    onSuccess: (_) {
      notice(c, '$name unblocked');
      onDone();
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
      'Login activity',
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
          'Two-factor authentication',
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

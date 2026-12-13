import '../../core/models.dart';
import 'auth_cubit.dart';

/// TWON-UX-4 (S10): reopens the page sign-in interrupted instead of always
/// landing on the feed.
///
/// The router's redirect hands every decision to [redirect]. While the app is
/// starting or signed out, a protected location (a cold- or warm-start deep
/// link, or the page open when a session expired) is remembered in memory —
/// never persisted — and restored after the next successful sign-in.
///
/// Guards:
/// * only known in-app sections are restored; anything else uses the feed;
/// * credential-bearing query parameters are dropped, except the identity
///   pairing token on the pairing route, which the backend binds to the account
///   that created it;
/// * a deliberate sign-out forgets the destination, so the next account starts
///   on the feed;
/// * a destination remembered when a session expired is restored only to the
///   same account.
class AuthReturn {
  static const fallback = '/feed';

  /// First path segments of the signed-in app (see `_router` in app.dart).
  static const sections = {
    'feed',
    'clans',
    'messages',
    'events',
    'merch',
    'posts',
    'orders',
    'points',
    'saved',
    'lookbook',
    'profile',
    'members',
    'search',
    'notifications',
    'verification',
    'identity',
    'pair',
    'support',
    'settings',
  };

  static const _sensitive = {
    'token',
    't',
    'code',
    'temptoken',
    'access_token',
    'refresh_token',
    'id_token',
    'session_id',
    'password',
    'otp',
  };

  static const _pairingRoutes = {'/pair', '/identity/pair'};

  String? _pending;
  String? _owner;
  String? _lastUser;
  AuthStatus? _last;

  /// The destination waiting for sign-in, if any (for tests and diagnostics).
  String? get pending => _pending;

  /// A safe in-app location for [uri], or null when it must not be restored.
  static String? safeTarget(Uri uri) {
    // Only in-app locations: no other app's or website's address, ever. The
    // platform hands app deep links (twon://identity/pair) over as a path.
    if (uri.hasAuthority && uri.scheme != 'twon') return null;
    if (uri.hasScheme && uri.scheme != 'twon') return null;
    final path = uri.path;
    if (path.length > 512 || !path.startsWith('/') || path.startsWith('//')) {
      return null;
    }
    if (path.contains(r'\') ||
        RegExp(r'%(2f|5c|00)', caseSensitive: false).hasMatch(path) ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(path)) {
      return null;
    }
    final segments = path.split('/').skip(1).toList();
    // Empty segments ("/clans//x") are refused; a single trailing slash is fine.
    if (segments.first.isEmpty ||
        segments.take(segments.length - 1).any((s) => s.isEmpty)) {
      return null;
    }
    if (segments.any((s) => s == '.' || s == '..')) return null;
    if (!sections.contains(segments.first)) return null;
    // Capture needs the session handed over in memory; reopen its start page.
    if (path.startsWith('/verification/capture')) return '/verification';
    final pairing = _pairingRoutes.contains(path);
    final kept = <String, String>{};
    uri.queryParameters.forEach((key, value) {
      final k = key.toLowerCase();
      if (pairing ? k == 't' : !_sensitive.contains(k)) kept[key] = value;
    });
    return Uri(
      path: path,
      queryParameters: kept.isEmpty ? null : kept,
    ).toString();
  }

  /// go_router redirect: where [here] should go for [state], or null to stay.
  String? redirect(AuthState state, Uri here) {
    final status = state.status;
    final previous = _last;
    _last = status;
    final path = here.path;
    final atLogin = path.startsWith('/auth');

    if (status == AuthStatus.starting) {
      if (path == '/starting') return null;
      _remember(here, owner: null);
      return '/starting';
    }

    if (status == AuthStatus.authenticated) {
      final user = entityId(state.user);
      if (user.isNotEmpty) _lastUser = user;
      if (!atLogin && path != '/starting') {
        // go_router can re-evaluate a stale /starting or /auth location after
        // the destination itself was evaluated (bootstrap emits authenticated,
        // then again after the profile refresh). Keep the destination while
        // the router is on it, so that re-evaluation resolves to the same
        // page; any other page means it has been used.
        if (_pending != null && safeTarget(here) != _pending) {
          _pending = null;
          _owner = null;
        }
        return null;
      }
      final target = _pending, owner = _owner;
      if (target != null && (owner == null || owner == user)) return target;
      _pending = null;
      _owner = null;
      return fallback;
    }

    // Signed out, or part-way through two-step sign-in.
    if (atLogin) return null;
    if (previous == AuthStatus.authenticated && !state.expired) {
      // A deliberate sign-out: the next account starts fresh.
      _pending = null;
      _owner = null;
    } else if (path != '/starting') {
      _remember(
        here,
        owner: previous == AuthStatus.authenticated ? _lastUser : _owner,
      );
    }
    return '/auth/login';
  }

  void _remember(Uri here, {required String? owner}) {
    final target = safeTarget(here);
    if (target == null) return;
    _pending = target;
    _owner = owner;
  }
}

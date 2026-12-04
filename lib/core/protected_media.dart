import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'api.dart';
import 'models.dart';
import 'post_media.dart';

/// POST-4B (F1, F6): media of clan-only and private posts.
///
/// - **Memory only.** Their bytes never reach the disk image cache: they are held
///   in a bounded in-memory store for the signed-in account and decoded through
///   Flutter's in-memory image cache.
/// - **One account at a time.** The store is cleared when the account or
///   sign-in changes, on sign-out and session expiry, and after the user's own
///   actions that can end access (leaving a clan, blocking someone, requesting
///   account deletion). Every entry is also keyed by the viewer and sign-in the
///   server bound its link to, so one account can never be shown another's copy.
/// - **Links are not stored.** A link lives only in the response that carried
///   it, in widget state and in this store's key; nothing writes it to disk or
///   to a log.
/// - **Expired links are renewed, never extended.** When the server refuses a
///   link, the post (or its comments) is read again through the normal
///   authenticated route, which re-checks audience, membership, blocks and the
///   session, and only a link the server minted again is used. One renewal per
///   image; then the image is shown as unavailable.

/// What a private link says about itself. Read without the key; this decides
/// nothing about access (the server re-checks every opening).
@immutable
class PrivateLink {
  const PrivateLink({
    required this.ref,
    this.viewer,
    this.session,
    this.expiresAt,
    this.staffGrant = false,
  });

  /// The stored file (`/api/v1/post-media/…`), the same in every link to it.
  final String ref;

  /// ANON-MEDIA-1: the file itself (`images/<id>.webp`), the same whether a link names
  /// it in the older form (`…/<account>/<id>`) or the opaque one (`…/v2/<id>`).
  String get file {
    final m = RegExp(
      r'^/api/v1/post-media/(?:v2/)?(images|videos)/(?:[0-9a-f]{24}/)?([0-9a-f-]{36}\.[a-z0-9]+)$',
    ).firstMatch(ref);
    return m == null ? ref : '${m.group(1)}/${m.group(2)}';
  }

  /// The account and sign-in the link was minted for (null: signed out).
  final String? viewer, session;
  final DateTime? expiresAt;

  /// A staff case or appeal link: renewed only through the staff case, never here.
  final bool staffGrant;

  /// Same file, same viewer, same sign-in.
  String get identity => '${viewer ?? '-'}|${session ?? '-'}|$file';

  bool expiredAt(DateTime now) =>
      expiresAt != null && !now.isBefore(expiresAt!);
}

const _openPath = '/api/v1/post-media/open/';

/// The link's own description, or null when [url] is not a private post-media
/// link (or its format is unknown: such a link is still shown memory-only, but
/// cannot be matched for renewal).
PrivateLink? readPrivateLink(String url) {
  final path = Uri.tryParse(url)?.path ?? url;
  final at = path.indexOf(_openPath);
  if (at < 0) return null;
  final token = path.substring(at + _openPath.length).split('/').first;
  final payload = token.split('.').first;
  if (payload.isEmpty) return null;
  try {
    final data = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(payload))),
    );
    if (data is! Map || data['r'] is! String) return null;
    final ref = data['r'] as String;
    if (!ref.startsWith('/api/v1/post-media/') || ref.startsWith(_openPath)) {
      return null;
    }
    final expires = data['e'];
    return PrivateLink(
      ref: ref,
      viewer: data['u'] is String ? data['u'] as String : null,
      session: data['s'] is String ? data['s'] as String : null,
      expiresAt: expires is num
          ? DateTime.fromMillisecondsSinceEpoch(
              (expires * 1000).round(),
              isUtc: true,
            )
          : null,
      staffGrant: data['g'] != null,
    );
  } catch (_) {
    return null;
  }
}

/// The server refused the link: expired, or access has ended (one answer for every reason).
class ProtectedMediaRefused implements Exception {
  const ProtectedMediaRefused(this.status);
  final int status;
  @override
  String toString() => 'Media unavailable ($status)';
}

/// The file could not be reached (offline, timeout, server busy). Not a refusal.
class ProtectedMediaUnreachable implements Exception {
  const ProtectedMediaUnreachable();
  @override
  String toString() => 'Media could not be loaded';
}

/// The store was cleared while this load was running (sign-out, another account).
class ProtectedMediaDiscarded implements Exception {
  const ProtectedMediaDiscarded();
  @override
  String toString() => 'Media discarded';
}

typedef BytesFetcher = Future<Uint8List> Function(String url);

/// Bounded, in-memory store of private post media bytes for the signed-in account.
class ProtectedMediaStore extends ChangeNotifier {
  ProtectedMediaStore({
    this.maxBytes = 32 << 20,
    this.maxEntries = 80,
    this.maxEntryBytes = 16 << 20,
    BytesFetcher? fetch,
  }) : _fetch = fetch ?? _defaultFetch;

  final int maxBytes, maxEntries, maxEntryBytes;
  BytesFetcher _fetch;

  @visibleForTesting
  set fetcher(BytesFetcher value) => _fetch = value;

  String? _account;
  int _epoch = 0;
  final _bytes = <String, Uint8List>{};
  final _loading = <String, Future<Uint8List>>{};
  int _total = 0;

  /// The account media are held for (null: signed out).
  String? get account => _account;

  /// Changes whenever the store is cleared; loads started before are discarded.
  int get epoch => _epoch;
  int get length => _bytes.length;
  int get totalBytes => _total;
  bool holds(String identity) => _bytes.containsKey(identity);

  /// Called with every session change: another account (or none) clears everything.
  void useAccount(String? account) {
    final next = (account == null || account.isEmpty) ? null : account;
    if (next == _account) return;
    _account = next;
    purge();
  }

  /// Drops every protected image: bytes, loads in progress, and decoded images.
  /// Images still on screen reload, and the server re-checks access.
  void purge() {
    _epoch++;
    _bytes.clear();
    _loading.clear();
    _total = 0;
    try {
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
    } catch (_) {
      // No Flutter binding (plain Dart tests): nothing has been decoded.
    }
    notifyListeners();
  }

  /// Memory pressure: drop the kept bytes (decoded images follow Flutter's own cache).
  void trim() {
    _bytes.clear();
    _total = 0;
  }

  /// The file's bytes: kept ones, a load already running, or a new download.
  Future<Uint8List> load(String url, String identity) {
    final kept = _bytes.remove(identity);
    if (kept != null) {
      _bytes[identity] = kept; // most recently used
      return SynchronousFuture(kept);
    }
    final running = _loading[identity];
    if (running != null) return running;
    final epoch = _epoch;
    final future = _fetch(url).then((bytes) {
      if (epoch != _epoch) throw const ProtectedMediaDiscarded();
      _keep(identity, bytes);
      return bytes;
    });
    _loading[identity] = future;
    future.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_loading[identity], future)) _loading.remove(identity);
    });
    return future;
  }

  void _keep(String identity, Uint8List bytes) {
    if (bytes.length > maxEntryBytes) return; // shown once, not kept
    final old = _bytes.remove(identity);
    if (old != null) _total -= old.length;
    _bytes[identity] = bytes;
    _total += bytes.length;
    while (_bytes.length > maxEntries || _total > maxBytes) {
      final first = _bytes.keys.first;
      _total -= _bytes.remove(first)!.length;
    }
  }

  /// No interceptors: a link carries no Bearer token, and nothing is cached or logged.
  static final _client = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
      responseType: ResponseType.bytes,
      followRedirects: false,
      validateStatus: (status) => status == 200,
    ),
  );

  static Future<Uint8List> _defaultFetch(String url) async {
    try {
      final response = await _client.get<List<int>>(url);
      final data = response.data;
      if (data == null) throw const ProtectedMediaUnreachable();
      return data is Uint8List ? data : Uint8List.fromList(data);
    } on DioException catch (error) {
      throw classifyMediaFailure(error.response?.statusCode);
    }
  }
}

/// A refusal (the link or access is no longer valid) versus anything else.
Exception classifyMediaFailure(int? status) =>
    status != null && const [401, 403, 404, 410].contains(status)
    ? ProtectedMediaRefused(status)
    : const ProtectedMediaUnreachable();

/// The user's own successful actions that can end their access to private post
/// media: leaving a clan, blocking someone, requesting account deletion.
bool endsMediaAccess(String method, String path) {
  final p = path.split('?').first.replaceAll(RegExp(r'^/+'), '');
  return (method == 'DELETE' && RegExp(r'^clans/[^/]+/leave$').hasMatch(p)) ||
      (method == 'POST' && p == 'users/me/blocked-users') ||
      p == 'users/me/delete-request';
}

/// The app-wide store (cleared by the session in [DioRepository]).
final protectedMedia = ProtectedMediaStore();

/// A private post image, decoded from memory (near [cacheWidth] when given).
/// Equal for the same file, viewer, sign-in, size and store generation, so a
/// renewed link reuses the decoded image while a cleared store or another
/// account never does. A failed load is not kept in the image cache.
@immutable
class ProtectedImage extends ImageProvider<ProtectedImage> {
  const ProtectedImage(
    this.url,
    this.identity,
    this.epoch,
    this.store, {
    this.cacheWidth,
  });
  final String url;
  final String identity;
  final int epoch;
  final ProtectedMediaStore store;
  final int? cacheWidth;

  @override
  Future<ProtectedImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    ProtectedImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _decode(key, decode),
    scale: 1,
    debugLabel: 'protected post media',
  );

  static Future<ui.Codec> _decode(
    ProtectedImage key,
    ImageDecoderCallback decode,
  ) async {
    try {
      if (key.epoch != key.store.epoch) throw const ProtectedMediaDiscarded();
      final bytes = await key.store.load(key.url, key.identity);
      final width = key.cacheWidth;
      return await decode(
        await ui.ImmutableBuffer.fromUint8List(bytes),
        getTargetSize: width == null
            ? null
            : (w, _) => w > width
                  ? ui.TargetImageSize(width: width)
                  : const ui.TargetImageSize(),
      );
    } catch (_) {
      // Like NetworkImage: a failure is retried, never served from the cache.
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is ProtectedImage &&
      other.identity == identity &&
      other.epoch == epoch &&
      other.cacheWidth == cacheWidth &&
      identical(other.store, store);

  @override
  int get hashCode =>
      Object.hash(identity, epoch, cacheWidth, identityHashCode(store));

  @override
  String toString() => 'ProtectedImage(#$epoch)'; // never the link
}

/// Where a renewed link can be read: a post (`posts/<id>`), its comments
/// (`posts/<id>/comments`) or one comment. All are the normal authenticated
/// reads, so every access rule is applied again.
@immutable
class ProtectedMediaSource {
  const ProtectedMediaSource.post(String postId) : path = 'posts/$postId';
  const ProtectedMediaSource.comments(String postId)
    : path = 'posts/$postId/comments';

  /// POST-4C: one comment (`posts/<id>/comments/<commentId>`): a small read, the same checks.
  const ProtectedMediaSource.comment(String postId, String commentId)
    : path = 'posts/$postId/comments/$commentId';
  final String path;
}

/// Renews private links by reading their post again. Reads for the same post
/// are shared and reused for [reuseFor], so a post with several images costs one
/// request, and a screen cannot hammer the server.
class ProtectedLinkRefresher {
  ProtectedLinkRefresher(
    this.read,
    this.store, {
    this.reuseFor = const Duration(seconds: 20),
    String? origin,
    DateTime Function()? clock,
  }) : _origin = origin,
       _now = clock ?? DateTime.now;

  /// The authenticated read (the repository's `request`).
  final Future<dynamic> Function(String path) read;
  final ProtectedMediaStore store;
  final Duration reuseFor;
  final String? _origin;
  final DateTime Function() _now;
  final _recent =
      <String, ({DateTime at, Future<Map<String, String>> links})>{};
  int reads = 0;

  static final _instances = Expando<ProtectedLinkRefresher>();
  static ProtectedLinkRefresher of(AppRepository api) => _instances[api] ??=
      ProtectedLinkRefresher((path) => api.request(path), protectedMedia);

  /// A new link to the same file for the current account, or null when the
  /// server no longer gives one (access ended, post gone, signed out meanwhile).
  /// Throws [ProtectedMediaUnreachable] when the post could not be read.
  Future<String?> renew(ProtectedMediaSource source, PrivateLink link) async {
    // Staff links are renewed through their case only.
    if (link.staffGrant) return null;
    final epoch = store.epoch;
    final account = store.account;
    final links = await _linksFor(source, epoch);
    if (store.epoch != epoch || store.account != account) return null;
    final url = links[link.file];
    final fresh = url == null ? null : readPrivateLink(url);
    // Only a link minted for this same account (never another's, never staff).
    final mine = fresh != null && !fresh.staffGrant && fresh.viewer == account;
    return mine ? url : null;
  }

  Future<Map<String, String>> _linksFor(
    ProtectedMediaSource source,
    int epoch,
  ) {
    final key = '$epoch|${source.path}';
    final now = _now();
    final kept = _recent[key];
    if (kept != null && now.difference(kept.at) < reuseFor) return kept.links;
    _recent.removeWhere((_, v) => now.difference(v.at) >= reuseFor);
    final links = _read(source);
    _recent[key] = (at: now, links: links);
    // A failed read is not reused: the next attempt may succeed.
    links.then<void>(
      (_) {},
      onError: (_) {
        if (identical(_recent[key]?.links, links)) _recent.remove(key);
      },
    );
    return links;
  }

  Future<Map<String, String>> _read(ProtectedMediaSource source) async {
    reads++;
    final dynamic data;
    try {
      data = await read(source.path);
    } on AppFailure catch (error) {
      // Gone or not allowed: no link. Anything else: could not check now.
      if (const [401, 403, 404, 410].contains(error.status)) return const {};
      throw const ProtectedMediaUnreachable();
    }
    final out = <String, String>{};
    void scan(Object? value, int depth) {
      if (depth > 8 || value == null) return;
      if (value is String) {
        if (!isPrivatePostMediaLink(value)) return;
        final link = readPrivateLink(value);
        if (link != null) out[link.file] = postMediaUrl(value, apiUrl: _origin);
      } else if (value is List) {
        for (final v in value) {
          scan(v, depth + 1);
        }
      } else if (value is Map) {
        for (final v in value.values) {
          scan(v, depth + 1);
        }
      }
    }

    scan(data, 0);
    return out;
  }
}

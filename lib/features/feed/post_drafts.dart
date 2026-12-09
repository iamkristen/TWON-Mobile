import 'dart:convert';
import 'dart:math';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../../core/models.dart';
import 'post_limits.dart';

/// POST-4E (D-P18 a): post drafts live on this device only. Nothing is sent to
/// the server until the member publishes, and only then through the editor.
///
/// - Per account: drafts carry their account; another account signing in keeps
///   only its own, signing out removes them all (as CHAT-5's outbox), so nothing
///   typed by one person is left for the next. Encrypted device storage.
/// - Text and choices only: photos and videos are never kept, never uploaded from
///   a draft and never published from it; a resumed draft has no attachments.
/// - Bounded: [postDraftsMax] per account, [postDraftMaxAge] old at most, the
///   post text limit. Malformed entries are dropped on read; a failed write is
///   reported to the caller, never thrown into the editor.
/// - Explicit: a draft is removed only when the member deletes it or after its
///   post was published.
const postDraftsMax = 20;
const postDraftMaxAge = Duration(days: 30);

const _types = {'general', 'housing', 'visa', 'fraud', 'scam', 'help'};
const _visibilities = {'public', 'clan', 'private'};
final _id = RegExp(r'^[A-Za-z0-9-]{8,64}$');
final _objectId = RegExp(r'^[a-fA-F0-9]{24}$');

class PostDraft {
  const PostDraft({
    required this.id,
    required this.account,
    required this.body,
    required this.type,
    required this.visibility,
    required this.anonymous,
    required this.clanId,
    required this.updatedAt,
  });
  final String id, account, body, type, visibility;
  final bool anonymous;
  final String? clanId;
  final DateTime updatedAt;

  Json toJson() => {
    'id': id,
    'account': account,
    'body': body,
    'type': type,
    'visibility': visibility,
    'isAnonymous': anonymous,
    'clanId': clanId,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  /// Only well-formed drafts are read back (anything else is dropped).
  static PostDraft? fromJson(Object? raw, DateTime now) {
    if (raw is! Map) return null;
    final j = asJson(raw);
    final id = j['id'], account = j['account'], body = j['body'];
    final type = j['type'], visibility = j['visibility'], clan = j['clanId'];
    final at = DateTime.tryParse('${j['updatedAt']}');
    if (id is! String || !_id.hasMatch(id)) return null;
    if (account is! String || !_objectId.hasMatch(account)) return null;
    if (body is! String || body.length > postTextMax) return null;
    if (!_types.contains(type) || !_visibilities.contains(visibility)) {
      return null;
    }
    if (j['isAnonymous'] is! bool) return null;
    if (clan != null && (clan is! String || !_objectId.hasMatch(clan))) {
      return null;
    }
    if (at == null || now.difference(at) > postDraftMaxAge) return null;
    return PostDraft(
      id: id,
      account: account,
      body: body,
      type: type as String,
      visibility: visibility as String,
      anonymous: j['isAnonymous'] as bool,
      clanId: clan as String?,
      updatedAt: at,
    );
  }
}

abstract class PostDraftStore {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> clear();
}

class SecurePostDraftStore implements PostDraftStore {
  final _storage = const FlutterSecureStorage();
  static const key = 'twon.post-drafts.v1';
  @override
  Future<String?> read() => _storage.read(key: key);
  @override
  Future<void> write(String value) => _storage.write(key: key, value: value);
  @override
  Future<void> clear() => _storage.delete(key: key);
}

class MemoryPostDraftStore implements PostDraftStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> clear() async => value = null;
}

enum DraftSave { saved, empty, full, failed, signedOut }

class PostDrafts {
  PostDrafts(this.store, {DateTime Function()? clock})
    : _now = clock ?? DateTime.now;
  final PostDraftStore store;
  final DateTime Function() _now;

  static PostDrafts shared = PostDrafts(MemoryPostDraftStore());

  Future<List<PostDraft>> _all() async {
    try {
      final raw = await store.read();
      if (raw == null) return [];
      final now = _now();
      return [
        for (final e in jsonDecode(raw) as List) ?PostDraft.fromJson(e, now),
      ];
    } catch (_) {
      return [];
    }
  }

  Future<bool> _write(List<PostDraft> drafts) async {
    try {
      if (drafts.isEmpty) {
        await store.clear();
      } else {
        await store.write(jsonEncode([for (final d in drafts) d.toJson()]));
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// This account's drafts for one composer (home: [clanId] null), newest first.
  Future<List<PostDraft>> list(String account, {String? clanId}) async {
    if (account.isEmpty) return [];
    final mine =
        (await _all())
            .where((d) => d.account == account && d.clanId == clanId)
            .toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return mine.take(postDraftsMax).toList();
  }

  /// Saves (or, with [id], updates) a draft of this account. Never media.
  Future<(DraftSave, PostDraft?)> save(
    String account, {
    String? id,
    required String body,
    required String type,
    required String visibility,
    required bool anonymous,
    String? clanId,
  }) async {
    if (account.isEmpty) return (DraftSave.signedOut, null);
    final text = body.length > postTextMax
        ? body.substring(0, postTextMax)
        : body;
    if (text.trim().isEmpty) return (DraftSave.empty, null);
    final all = await _all();
    final mine = all.where((d) => d.account == account).toList();
    final existing = id == null
        ? null
        : mine.where((d) => d.id == id).firstOrNull;
    if (existing == null && mine.length >= postDraftsMax) {
      return (DraftSave.full, null);
    }
    final draft = PostDraft(
      id: existing?.id ?? newDraftId(),
      account: account,
      body: text,
      type: _types.contains(type) ? type : 'general',
      visibility: _visibilities.contains(visibility) ? visibility : 'public',
      anonymous: anonymous,
      clanId: clanId,
      updatedAt: _now(),
    );
    final next = [draft, ...all.where((d) => d.id != draft.id)];
    return await _write(next)
        ? (DraftSave.saved, draft)
        : (DraftSave.failed, null);
  }

  /// Deletes one draft of this account (explicitly, or after its post was published).
  Future<bool> delete(String account, String id) async {
    final all = await _all();
    return _write(
      all.where((d) => !(d.account == account && d.id == id)).toList(),
    );
  }

  /// Another account signed in on this device: only its own drafts are kept.
  Future<void> keepOnly(String account) async {
    final all = await _all();
    final mine = all.where((d) => d.account == account).toList();
    if (mine.length != all.length) await _write(mine);
  }

  /// Sign-out: no draft of any account stays on this device.
  Future<void> clear() async {
    try {
      await store.clear();
    } catch (_) {
      /* storage unavailable: nothing stored either */
    }
  }
}

final _random = Random.secure();

/// A random id (not derived from any account or content).
String newDraftId() =>
    'd-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-'
    '${List.generate(10, (_) => _random.nextInt(36).toRadixString(36)).join()}';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../core/api.dart';
import '../../core/models.dart';
import 'clan_pages.dart' show ClanLogo;

/// Public clan identity (name, handle, logo) for a post's "Posted in" row.
///
/// Posts carry only `clanId`, so the clan is read from `GET clans/:id` (public profile).
/// One lookup per clan, shared by every card and kept for [ttl]. A clan that is gone or
/// cannot be read resolves to `null` (no row); a failed read is forgotten so a later card
/// may try again.
class ClanIdentityCache {
  ClanIdentityCache(
    this.repository, {
    this.ttl = const Duration(minutes: 5),
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;
  final AppRepository repository;
  final Duration ttl;
  final DateTime Function() _now;
  final _entries = <String, ({Future<Entity?> future, DateTime at})>{};
  final _resolved = <String, Entity?>{};

  static final _byRepository = Expando<ClanIdentityCache>('clanIdentity');

  /// The cache for this app's repository (one per repository instance).
  static ClanIdentityCache of(BuildContext context) {
    final repository = context.read<AppRepository>();
    return _byRepository[repository] ??= ClanIdentityCache(repository);
  }

  bool _fresh(String id) {
    final entry = _entries[id];
    return entry != null && _now().difference(entry.at) < ttl;
  }

  /// Already resolved and fresh: the clan (or `null` for none). Otherwise `false`.
  Object? peek(String id) =>
      _fresh(id) && _resolved.containsKey(id) ? _resolved[id] : false;

  Future<Entity?> lookup(String id) {
    if (_fresh(id)) return _entries[id]!.future;
    final future = _read(id);
    _entries[id] = (future: future, at: _now());
    return future;
  }

  Future<Entity?> _read(String id) async {
    try {
      final clan = Entity(asJson(await repository.request('clans/$id')));
      final ok = clan.text('name').trim().isNotEmpty;
      _resolved[id] = ok ? clan : null;
      return ok ? clan : null;
    } on AppFailure catch (error) {
      if (error.status == 404 || error.status == 403) {
        _resolved[id] = null; // gone or not visible: never shown
      } else {
        _entries.remove(id); // offline / server error: try again later
      }
      return null;
    } catch (_) {
      _entries.remove(id);
      return null;
    }
  }
}

/// Den: compact "Posted in [clan] ›" row between the author header and the post text.
/// Opens the clan. While the clan loads, a same-height placeholder avoids a jump; when the
/// clan is gone or unreadable the row is not shown.
class ClanAttributionRow extends StatefulWidget {
  const ClanAttributionRow(this.clanId, {super.key});
  final String clanId;

  @override
  State<ClanAttributionRow> createState() => _ClanAttributionRowState();
}

class _ClanAttributionRowState extends State<ClanAttributionRow> {
  Entity? clan;
  bool loading = true;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(ClanAttributionRow old) {
    super.didUpdateWidget(old);
    if (old.clanId != widget.clanId) _resolve();
  }

  void _resolve() {
    final cache = ClanIdentityCache.of(context);
    final known = cache.peek(widget.clanId);
    if (known != false) {
      clan = known as Entity?;
      loading = false;
      return;
    }
    clan = null;
    loading = true;
    final id = widget.clanId;
    unawaited(
      cache.lookup(id).then((value) {
        if (!mounted || widget.clanId != id) return;
        setState(() {
          clan = value;
          loading = false;
        });
      }),
    );
  }

  // The pill is 32 high; the tappable area adds 8 above and below (48, Android target size).
  static const _rowPadding = EdgeInsets.fromLTRB(16, 2, 16, 0);

  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final dark = Theme.of(c).brightness == Brightness.dark;
    final tint = dark
        ? Colors.white.withValues(alpha: .05)
        : scheme.onSurface.withValues(alpha: .035);
    final border = scheme.outlineVariant.withValues(alpha: dark ? .35 : .55);
    if (loading) {
      return Padding(
        key: const ValueKey('clan-attribution-placeholder'),
        padding: _rowPadding,
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                height: 32,
                width: 176,
                decoration: BoxDecoration(
                  color: tint,
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
        ),
      );
    }
    final found = clan;
    // No row: keep the usual 14 between header and text (the card gives 6 when a row is shown).
    if (found == null) return const SizedBox(height: 8);
    final name = found.text('name').trim();
    void open() => c.push('/clans/${widget.clanId}');
    final muted = TextStyle(
      fontSize: 12,
      color: scheme.onSurfaceVariant,
      height: 1.2,
    );
    return Padding(
      padding: _rowPadding,
      child: Align(
        alignment: Alignment.centerLeft,
        child: Semantics(
          container: true,
          link: true,
          onTap: open,
          label: 'Posted in $name',
          hint: 'Opens the clan',
          excludeSemantics: true,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: const ValueKey('clan-attribution'),
              borderRadius: BorderRadius.circular(10),
              onTap: open,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 32),
                  padding: const EdgeInsets.fromLTRB(6, 5, 8, 5),
                  decoration: BoxDecoration(
                    color: tint,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: border),
                  ),
                  child: LayoutBuilder(
                    builder: (context, box) {
                      // "Posted in" stays whole unless the clan name would get less than
                      // ~6 characters; only then may it shrink too (very large text).
                      final scaler = MediaQuery.textScalerOf(context);
                      final label = TextPainter(
                        text: TextSpan(text: 'Posted in', style: muted),
                        textScaler: scaler,
                        maxLines: 1,
                        textDirection: Directionality.of(context),
                      )..layout();
                      const fixed = 8 + 20 + 7 + 4 + 16; // gaps, logo, chevron
                      final squeezed =
                          label.width + fixed + scaler.scale(12.5) * 6 >
                          box.maxWidth;
                      label.dispose();
                      final postedIn = Text(
                        'Posted in',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        softWrap: false,
                        style: muted,
                      );
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          squeezed ? Flexible(child: postedIn) : postedIn,
                          const SizedBox(width: 8),
                          ClanLogo(
                            found.text('logo'),
                            name: name,
                            size: 20,
                            radius: 6,
                          ),
                          const SizedBox(width: 7),
                          Flexible(
                            flex: 2,
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurface,
                                height: 1.2,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 16,
                            color: scheme.onSurfaceVariant,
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
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'core/api.dart';
import 'core/responsive_media.dart';
import 'core/legacy_media_cache.dart';
import 'core/env_config.dart';
import 'core/token_store.dart';
import 'app.dart';
import 'features/chat/chat_outbox.dart';
import 'features/feed/post_drafts.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Task 14: bounded decoded-image memory.
  PaintingBinding.instance.imageCache
    ..maximumSize = imageCacheMaxImages
    ..maximumSizeBytes = imageCacheMaxBytes;
  AppConfig.validate();
  final preferences = await SharedPreferences.getInstance();
  // POST-4B (F1): private images older builds left in the disk cache, before any image loads.
  await cleanLegacyMediaCache(preferences);
  // CHAT-5: unsent messages survive the app being closed (encrypted storage).
  ChatOutbox.shared = ChatOutbox(SecureOutboxStore());
  // POST-4E: post drafts stay on this device only, per account (encrypted storage).
  PostDrafts.shared = PostDrafts(SecurePostDraftStore());
  final api = DioRepository(
    baseUrl: AppConfig.apiUrl,
    store: SecureSessionStore(),
  );
  runApp(TwonApp(api: api, preferences: preferences));
}

import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// POST-4B migration (F1). Builds before POST-4B showed private post images
/// through the disk image cache: their bytes stay in `<temporary>/libCachedImageData/`
/// and the signed links in its index (`<application support>/libCachedImageData.db`)
/// until the cache ages them out. A link expiring does not delete the bytes.
///
/// Once per install, before any image is shown, both are deleted outright
/// (deleting files rather than rows, so nothing survives in free database pages).
/// Public images are simply downloaded again. Runs again on the next start if
/// it could not finish.
const legacyMediaCacheCleanupVersion = 1;
const _marker = 'post4b.legacyMediaCacheCleanup';
const _cacheKey = 'libCachedImageData';

Future<bool> cleanLegacyMediaCache(
  SharedPreferences preferences, {
  Future<Directory> Function()? temporary,
  Future<Directory> Function()? support,
}) async {
  if ((preferences.getInt(_marker) ?? 0) >= legacyMediaCacheCleanupVersion) {
    return false;
  }
  try {
    final files = Directory(
      '${(await (temporary ?? getTemporaryDirectory)()).path}/$_cacheKey',
    );
    if (await files.exists()) await files.delete(recursive: true);
    final base = (await (support ?? getApplicationSupportDirectory)()).path;
    for (final suffix in const [
      '.db',
      '.db-journal',
      '.db-wal',
      '.db-shm',
      '.json',
    ]) {
      final index = File('$base/$_cacheKey$suffix');
      if (await index.exists()) await index.delete();
    }
    await preferences.setInt(_marker, legacyMediaCacheCleanupVersion);
    return true;
  } catch (_) {
    return false; // retried on the next start; never blocks the app
  }
}

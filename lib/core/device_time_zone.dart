import 'package:flutter/foundation.dart';
import 'package:flutter_timezone/flutter_timezone.dart';

/// The device's IANA time zone (for example `Asia/Kathmandu`), used only as
/// the starting value for settings that have none saved, never to overwrite
/// one. Dart's `DateTime.timeZoneName` gives an abbreviation ("NPT"), which
/// the server cannot use, so the identifier comes from the platform.
class DeviceTimeZone {
  DeviceTimeZone._();

  /// What is used when the device's zone cannot be read (the WebApp's
  /// fallback too).
  static const fallback = 'UTC';

  /// Reads the platform's identifier. Replaced in tests.
  @visibleForTesting
  static Future<String?> Function() lookup = _platform;

  static Future<String?> _platform() async =>
      (await FlutterTimezone.getLocalTimezone()).identifier;

  /// The device's zone, or null when it is unavailable or not an IANA name
  /// (Android can report custom IDs such as `GMT+05:45`). Until it answers,
  /// callers use [fallback].
  static Future<String?> read() async {
    try {
      final id = (await lookup())?.trim();
      return id != null && isIanaName(id) ? id : null;
    } catch (_) {
      return null;
    }
  }

  static final _iana = RegExp(
    r'^[A-Za-z][A-Za-z0-9_+\-]*(?:/[A-Za-z0-9_+\-]+)*$',
  );

  /// Shape check only (the server validates the zone itself), within the
  /// server's 64-character limit.
  static bool isIanaName(String value) =>
      value.length <= 64 && _iana.hasMatch(value);
}

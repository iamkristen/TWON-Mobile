import 'package:flutter/foundation.dart';

/// POST-4D: native video in posts.
///
/// Limits mirror the server's defaults (`MEDIA_VIDEO_MAX_MB` 50 and
/// `MEDIA_VIDEO_MAX_SECONDS` 180). The server is authoritative and checks again
/// (it decodes the file and refuses anything over its own limits); these checks
/// only spare the member a long upload that would be refused.
const postVideoMaxBytes = 50 * 1024 * 1024;
const postVideoMaxDuration = Duration(seconds: 180);

/// The containers the server accepts for video (direct uploads: `video/mp4`,
/// `video/quicktime`, `video/webm`).
const postVideoExtensions = {'mp4', 'mov', 'webm'};

/// D-P4D-1 (owner decision): post videos are stored privately for every audience,
/// public posts included; a public post's video plays by link (signed-out viewers too).
const postVideoUploadEndpoint = 'media/upload?purpose=post';

/// One video per post; it counts towards the post's five media items.
const postMaxMedia = 5;
const postMaxVideos = 1;

String _extension(String pathOrUrl) {
  final path = Uri.tryParse(pathOrUrl)?.path ?? pathOrUrl;
  final name = path.split('/').last;
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

/// A video file or URL (public `videos/…` keys, private refs and links, and
/// local recordings), by its extension or its stored category.
bool isVideoMedia(String value) {
  if (value.isEmpty) return false;
  if (postVideoExtensions.contains(_extension(value))) return true;
  final path = Uri.tryParse(value)?.path ?? value;
  return path.startsWith('/api/v1/post-media/videos/') ||
      path.startsWith('/api/v1/post-media/v2/videos/');
}

/// Why a chosen video cannot be posted (null: it can). [duration] is null when
/// the device could not read it; the server still checks.
String? postVideoProblem({
  required String path,
  required int bytes,
  Duration? duration,
}) {
  if (!postVideoExtensions.contains(_extension(path))) {
    return 'This video format is not supported. Use MP4, MOV or WebM.';
  }
  if (bytes <= 0) return 'This video could not be read.';
  if (bytes > postVideoMaxBytes) {
    return 'This video is too large. Videos can be up to 50 MB.';
  }
  if (duration != null && duration > postVideoMaxDuration) {
    return 'This video is too long. Videos can be up to 3 minutes.';
  }
  return null;
}

/// Plays one video at a time: starting one pauses the one playing before.
class VideoPlaybackCoordinator {
  VideoPlaybackCoordinator._();
  static final instance = VideoPlaybackCoordinator._();

  Object? _owner;
  VoidCallback? _pause;

  /// [owner] starts playing; whoever played before is paused.
  void claim(Object owner, VoidCallback pause) {
    if (!identical(_owner, owner)) {
      final previous = _pause;
      _owner = owner;
      _pause = pause;
      previous?.call();
    }
  }

  /// [owner] stopped (paused, disposed).
  void release(Object owner) {
    if (identical(_owner, owner)) {
      _owner = null;
      _pause = null;
    }
  }

  @visibleForTesting
  Object? get owner => _owner;
}

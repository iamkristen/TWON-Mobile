import 'env_config.dart';

/// POST-3: media of clan-only and private posts arrive as short-lived links on
/// the API (`/api/v1/post-media/open/…`), minted for this viewer with every
/// response and re-checked by the server each time they are opened. They are
/// relative to the API, so they are made absolute here; anything else is unchanged.
const _open = '/api/v1/post-media/open/';

bool isPrivatePostMediaLink(String url) => url.startsWith(_open);

String postMediaUrl(String url, {String? apiUrl}) => isPrivatePostMediaLink(url)
    ? '${Uri.parse(apiUrl ?? AppConfig.apiUrl).origin}$url'
    : url;

/// How a post's audience is labelled.
String postVisibilityLabel(String? visibility) => switch (visibility) {
  'private' => 'Private',
  'clan' => 'Clan only',
  _ => 'Public',
};

/// POST-3: where a post's (or a comment's) files are uploaded: privately unless the
/// post is known to be public. A private upload is never public; only its uploader can
/// use it, in their own post.
///
/// ANON-MEDIA-1: an anonymous post's files are private too (a public file URL names its uploader).
String postUploadEndpoint(String? visibility, {bool anonymous = false}) =>
    visibility == 'public' && !anonymous ? 'media/upload' : 'media/upload?purpose=post';

/// A private post upload reference (`/api/v1/post-media/…`, not an open link).
bool isPrivatePostUpload(String value) =>
    value.startsWith('/api/v1/post-media/') && !isPrivatePostMediaLink(value);

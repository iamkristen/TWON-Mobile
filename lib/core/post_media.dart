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

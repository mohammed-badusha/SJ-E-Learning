final _videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');

/// The 11-character video id inside a YouTube link, or null when [input] is not
/// a link to a single YouTube video. Accepts watch, youtu.be, Shorts, live and
/// embed links, with or without `https://`.
String? youtubeId(String input) {
  final text = input.trim();
  if (text.isEmpty) return null;
  final uri = Uri.tryParse(text.contains('://') ? text : 'https://$text');
  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
    return null;
  }
  final host = uri.host.toLowerCase().replaceFirst(
    RegExp(r'^(www|m|music)\.'),
    '',
  );
  final parts = uri.pathSegments.where((part) => part.isNotEmpty).toList();
  String? id;
  if (host == 'youtu.be') {
    id = parts.firstOrNull;
  } else if (host == 'youtube.com' || host == 'youtube-nocookie.com') {
    if (parts.firstOrNull == 'watch') {
      id = uri.queryParameters['v'];
    } else if (parts.length > 1 &&
        const ['shorts', 'live', 'embed', 'v'].contains(parts.first)) {
      id = parts[1];
    }
  }
  return id != null && _videoId.hasMatch(id) ? id : null;
}

/// YouTube's 320×180 preview image: small enough for long lists.
String youtubeThumbnail(String id) =>
    'https://i.ytimg.com/vi/$id/mqdefault.jpg';

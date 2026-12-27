import 'feed_item.dart';

final _videoId = RegExp(r'^[A-Za-z0-9_-]{11}$');

/// The id of the one video a pasted YouTube link points at, or null when [text]
/// is anything else — a search, a playlist, a channel, another site.
///
/// **A link and nothing else.** "watch this https://youtu.be/…" is a sentence,
/// and a sentence is a search. Accepted shapes: `watch?v=`, `/shorts/`, `/live/`,
/// `/embed/` and `/v/` on youtube.com and its `www.`, `m.` and `music.`
/// subdomains, and `youtu.be/`; with or without a scheme, and with any trailing
/// `?feature=share`, `&t=` or `&si=` ignored. Anything after the id in the path
/// is too.
///
/// A `watch?v=…&list=…` link is the video; the playlist is not opened.
String? videoIdFromLink(String text) {
  final uri = _webLink(text);
  if (uri == null) return null;

  final host = uri.host.toLowerCase();
  final segments = uri.pathSegments.where((segment) => segment.isNotEmpty).toList();

  final String? candidate;
  if (host == 'youtu.be') {
    candidate = segments.firstOrNull;
  } else if (_isYoutube(host)) {
    candidate = switch (segments) {
      ['watch', ...] => uri.queryParameters['v'],
      ['shorts' || 'live' || 'embed' || 'v', final id, ...] => id,
      _ => null,
    };
  } else {
    candidate = null;
  }

  return candidate != null && _videoId.hasMatch(candidate) ? candidate : null;
}

final _playlistId = RegExp(r'^[A-Za-z0-9_-]{2,}$');

/// The id of the playlist a pasted `youtube.com/playlist?list=…` link points
/// at, or null when [text] is anything else.
///
/// The same "a link and nothing else" rule as [videoIdFromLink], and the same
/// hosts. Only the playlist's own address: a `watch?v=…&list=…` link is the
/// video. A mix (`RD…`) is not a playlist with a page, so its link is not one.
String? playlistIdFromLink(String text) {
  final uri = _webLink(text);
  if (uri == null || !_isYoutube(uri.host.toLowerCase())) return null;

  final segments = uri.pathSegments.where((segment) => segment.isNotEmpty).toList();
  if (segments.length != 1 || segments.single != 'playlist') return null;

  final id = uri.queryParameters['list'];
  if (id == null || !_playlistId.hasMatch(id) || id.startsWith('RD')) return null;
  return id;
}

final _channelId = RegExp(r'^UC[\w-]{22}$');
const _channelPageTabs = {'featured', 'videos', 'streams', 'shorts', 'playlists', 'releases', 'podcasts', 'shows', 'posts', 'community', 'about', 'search', 'store'};
/// Supported non-default channel tabs kept on the link so `channel.get` lands on that tab.
const _honouredChannelTabs = {'videos', 'streams', 'playlists', 'releases', 'podcasts', 'shows', 'posts', 'community'};

/// What `channel.get` should open for a pasted channel link: the `UC…` id of a plain
/// `/channel/UC…` link, or a normalised channel link for `/@handle`, `/c/…`, `/user/…`
/// and any link naming a supported tab (`/@x/videos`, `/channel/UC…/playlists`, which the
/// sidecar resolves with that tab's params, Task 42). Null for anything else.
///
/// The same "a link and nothing else" rule and hosts as [videoIdFromLink]. A bare `/name`
/// is not taken, because `youtube.com/feed` or `/results` look the same.
String? channelTargetFromLink(String text) {
  final uri = _webLink(text);
  if (uri == null || !_isYoutube(uri.host.toLowerCase()) || uri.host.toLowerCase().startsWith('music.')) return null;
  final segments = uri.pathSegments.where((segment) => segment.isNotEmpty).toList();
  if (segments.isEmpty) return null;
  final rest = segments.skip(segments.first.startsWith('@') ? 1 : 2).toList();
  if (rest.length > 1 || (rest.length == 1 && !_channelPageTabs.contains(rest.single))) return null;
  final tab = rest.length == 1 && _honouredChannelTabs.contains(rest.single) ? '/${rest.single}' : '';
  final first = segments.first;
  if (first == 'channel') {
    final id = segments.length >= 2 ? segments[1] : null;
    if (id == null || !_channelId.hasMatch(id)) return null;
    return tab.isEmpty ? id : 'https://www.youtube.com/channel/$id$tab';
  }
  if (first.startsWith('@') && first.length > 1) return 'https://www.youtube.com/$first$tab';
  if ((first == 'c' || first == 'user') && segments.length >= 2) return 'https://www.youtube.com/$first/${segments[1]}$tab';
  return null;
}

final _bareHandle = RegExp(r'^@([^\s/?#&@]+)(?:/([a-z]+))?$');

/// What `channel.get` should open for a bare `@handle` (or `@handle/videos`) typed into the
/// search box, or null for anything else.
String? channelTargetFromHandle(String text) {
  final match = _bareHandle.firstMatch(text.trim());
  if (match == null) return null;
  final handle = Uri.encodeComponent(match.group(1)!);
  final rawTab = match.group(2);
  if (rawTab != null && !_channelPageTabs.contains(rawTab)) return null;
  final tab = rawTab != null && _honouredChannelTabs.contains(rawTab) ? '/$rawTab' : '';
  return 'https://www.youtube.com/@$handle$tab';
}

bool _isYoutube(String host) => host == 'youtube.com' || host.endsWith('.youtube.com');

/// [text] as a web address, when it is one and nothing else.
Uri? _webLink(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return null;

  final uri = Uri.tryParse(trimmed.contains('://') ? trimmed : 'https://$trimmed');
  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) return null;
  return uri;
}

/// What a tile would have supplied. `video.info` replaces every one of these a
/// moment later; this is only what the page shows meanwhile.
VideoItem placeholderVideoItem(String videoId) => VideoItem(
      kind: 'video',
      id: videoId,
      title: videoId,
      channelName: '',
      thumbnailUrl: '',
      isLive: false,
      canWatchLater: false,
      canAddToQueue: false,
    );

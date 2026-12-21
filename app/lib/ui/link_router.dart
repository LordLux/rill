import 'dart:async';

import 'package:url_launcher/url_launcher.dart';

import '../domain/youtube_link.dart';
import 'pages/channel.dart' show openChannelPage;
import 'pages/playlist.dart' show openPlaylistPage;

/// Where a link in text goes (Task 42 §5): a channel link opens the channel page, a
/// playlist link the playlist page, anything else the browser. One router, so every
/// place that shows a link (descriptions, comments, posts, About) agrees.
///
/// A video link still goes to the browser here: playing it needs a `WidgetRef`, and the
/// callers that have one route it themselves.
void openLink(String url) {
  final channel = channelTargetFromLink(url);
  if (channel != null) {
    openChannelPage(channel);
    return;
  }
  final playlist = playlistIdFromLink(url);
  if (playlist != null) {
    openPlaylistPage(playlist);
    return;
  }
  openInBrowser(url);
}

const Set<String> _launchableSchemes = {'http', 'https', 'mailto'};

/// Hands a URL to whatever the OS registered for it; anything that is not http(s) or
/// mailto is refused.
void openInBrowser(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || !_launchableSchemes.contains(uri.scheme)) return;
  unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
}

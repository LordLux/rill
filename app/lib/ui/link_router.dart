import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../domain/youtube_link.dart';
import 'pages/channel.dart' show openChannelPage;
import 'pages/playlist.dart' show openPlaylistPage;
import 'player_shell.dart' show openWatchIn;

/// Test hook so link-router tests can record external-browser opens without launching a
/// browser process.
@visibleForTesting
void Function(String url)? externalBrowserOpenerForTest;

/// Where a link in text goes (Task 42 §5):
/// - a YouTube video link plays in-app when a [container] or a [context] inside a
///   `ProviderScope` is supplied;
/// - a channel link opens the channel page;
/// - a playlist link opens the playlist page;
/// - anything else opens the system browser.
///
/// One router, so every place that shows a link (descriptions, comments, posts, About) agrees.
void openLink(String url, {BuildContext? context, ProviderContainer? container}) {
  final target = _normaliseLink(url);
  final resolvedContainer = container ?? _containerFrom(context);
  final videoId = videoIdFromLink(target);
  if (videoId != null && resolvedContainer != null) {
    openWatchIn(resolvedContainer, placeholderVideoItem(videoId));
    return;
  }
  final channel = channelTargetFromLink(target);
  if (channel != null) {
    openChannelPage(channel, container: resolvedContainer);
    return;
  }
  final playlist = playlistIdFromLink(target);
  if (playlist != null) {
    openPlaylistPage(playlist);
    return;
  }
  openInBrowser(target);
}

/// Whether [openLink] shows [url] inside the app rather than in the browser, for something
/// open over the page (the About dialog) that has to close first.
bool opensInApp(String url) {
  final target = _normaliseLink(url);
  return videoIdFromLink(target) != null || channelTargetFromLink(target) != null || playlistIdFromLink(target) != null;
}

ProviderContainer? _containerFrom(BuildContext? context) {
  if (context == null) return null;
  try {
    return ProviderScope.containerOf(context, listen: false);
  } on StateError {
    return null;
  }
}

final RegExp _scheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:');

/// Resolves a YouTube-relative path (`/channel/…`, `/@x`), gives a bare address
/// (`www.example.test/a`) its scheme, and unwraps YouTube's
/// `/redirect?…&q=<target>` wrapper so comment and post links route the same way as plain URLs.
String _normaliseLink(String url) {
  final trimmed = url.trim();
  final absolute = trimmed.startsWith('/')
      ? 'https://www.youtube.com$trimmed'
      : _scheme.hasMatch(trimmed)
          ? trimmed
          : 'https://$trimmed';
  final uri = Uri.tryParse(absolute);
  if (uri == null) return absolute;
  final host = uri.host.toLowerCase();
  if ((host == 'youtube.com' || host.endsWith('.youtube.com')) && uri.path == '/redirect') {
    final target = uri.queryParameters['q']?.trim();
    if (target != null && target.isNotEmpty) {
      return _scheme.hasMatch(target) ? target : 'https://$target';
    }
  }
  return absolute;
}

const Set<String> _launchableSchemes = {'http', 'https', 'mailto'};

/// Hands a URL to whatever the OS registered for it; anything that is not http(s) or
/// mailto is refused.
void openInBrowser(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || !_launchableSchemes.contains(uri.scheme)) return;
  final hook = externalBrowserOpenerForTest;
  if (hook != null) {
    hook(url);
    return;
  }
  unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
}

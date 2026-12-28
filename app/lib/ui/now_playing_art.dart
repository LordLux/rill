import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/cover_crop.dart';
import '../domain/now_playing_track.dart';
import 'playback_controller.dart';
import 'video_info.dart';

/// Which chapter of [videoId] is playing, rebuilding only when it changes.
///
/// From `positionStream`, never a property read (hard invariant 9), and mapped
/// through `distinct` here rather than in the widgets: the stream ticks several
/// times a second, and a chapter boundary is a few times an hour. Null for a
/// video with fewer than two chapters, which is not a segmentation.
///
/// Seeks need nothing special — the next position event lands in the right
/// chapter, and the index simply jumps.
final _chapterIndexProvider = StreamProvider.autoDispose.family<int?, String>((ref, videoId) async* {
  final chapters = ref.watch(videoInfoProvider(videoId).select((info) => info.value?.chapters));
  if (chapters == null || chapters.length < 2) {
    yield null;
    return;
  }
  final engine = ref.watch(playbackEngineProvider);
  var last = chapterIndexAt(chapters, engine.position);
  yield last;
  await for (final position in engine.positionStream) {
    final index = chapterIndexAt(chapters, position);
    if (index == last) continue;
    last = index;
    yield index;
  }
});

/// What is playing right now — title, artist, album, cover, backdrop.
///
/// **The one resolver every now-playing surface reads**: the audio-only layout,
/// its backdrop and the Windows media flyout. See [resolveNowPlaying] for the
/// rules; this only feeds it.
final nowPlayingTrackProvider = Provider<NowPlayingTrack?>((ref) {
  final item = ref.watch(playbackProvider.select((p) => p.item));
  if (item == null) return null;
  // Loads after the stream does; until then the tile's own title stands in, and
  // this re-resolves when the credits and chapters arrive.
  final detail = ref.watch(videoInfoProvider(item.id)).value;
  // A video that has not started is in none of its chapters: what plays is its trailer.
  final upcoming = ref.watch(playbackProvider.select((p) => p.isUpcoming));
  final chapterIndex = ref.watch(_chapterIndexProvider(item.id)).value;

  final channelName = detail?.channelName ?? item.channelName;
  final isMusicVideo =
      item.isMusic || item.isArtistChannel || (detail?.isArtistChannel ?? false) || isTopicChannel(channelName);

  return resolveNowPlaying(
    videoTitle: detail?.title ?? item.title,
    channelName: channelName,
    isMusicVideo: isMusicVideo,
    music: detail?.music ?? const [],
    chapters: upcoming ? const [] : detail?.chapters ?? const [],
    chapterIndex: chapterIndex,
  );
});

/// The best still there is for what is playing, or null.
///
/// The song's cover when a credit is believed for this moment
/// ([NowPlayingTrack.coverUrl]), else the video's poster
/// (`PlaybackSource.posterUrl`), else the tile's thumbnail — best first. The
/// tile's is last because it is whatever the surface that listed the video
/// happened to ship, which on the watch page's related rail is 480x360, and
/// there is no bigger one to ask for (`architecture.md` F40).
///
/// `isCover` says which kind it found, because they are different shapes: a
/// cover is square, and everything after it is a still from the video, 16:9.
typedef NowPlayingArt = ({String url, bool isCover});

final nowPlayingArtProvider = Provider<NowPlayingArt?>((ref) {
  final item = ref.watch(playbackProvider.select((p) => p.item));
  if (item == null) return null;
  final poster = ref.watch(playbackProvider.select((p) => p.source?.posterUrl));
  final cover = ref.watch(nowPlayingTrackProvider.select((t) => t?.coverUrl));
  if (cover != null && cover.isNotEmpty) return (url: cover, isCover: true);
  for (final url in [poster, item.thumbnailUrl]) {
    if (url != null && url.isNotEmpty) return (url: url, isCover: false);
  }
  return null;
});

/// The image behind the audio-only layout, which is blurred to nothing.
///
/// The current chapter's frame when the chapters are songs — it changes with the
/// song, which is the point, and its 336x188 is invisible under the blur where
/// it would be a smear as a cover. Otherwise the poster, then the tile's
/// thumbnail, as before.
final nowPlayingBackdropProvider = Provider<String?>((ref) {
  final chapterFrame = ref.watch(nowPlayingTrackProvider.select((t) => t?.backdropUrl));
  if (chapterFrame != null && chapterFrame.isNotEmpty) return chapterFrame;
  final poster = ref.watch(playbackProvider.select((p) => p.source?.posterUrl));
  return poster ?? ref.watch(playbackProvider.select((p) => p.item?.thumbnailUrl));
});

/// Inspects a thumbnail URL via Flutter's [ImageCache] (sharing the same
/// [NetworkImage] key that `Image.network` paints, so no duplicate download).
typedef ThumbnailBarAnalyzer = Future<ThumbnailBarAnalysis> Function(
  String url, {
  void Function(void Function())? onCancel,
});

/// Default [ThumbnailBarAnalyzer]: resolves [NetworkImage], reads raw RGBA
/// bytes off the decoded [ui.Image], and runs [analyzeThumbnailBars].
Future<ThumbnailBarAnalysis> analyzeNetworkThumbnailBars(
  String url, {
  void Function(void Function())? onCancel,
}) {
  final completer = Completer<ThumbnailBarAnalysis>();
  final stream = NetworkImage(url).resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  var settled = false;

  void finish(ThumbnailBarAnalysis result) {
    if (settled) return;
    settled = true;
    stream.removeListener(listener);
    completer.complete(result);
  }

  listener = ImageStreamListener(
    (ImageInfo info, bool _) async {
      if (settled) return;
      settled = true;
      // Clone before removing the listener: removing the last listener causes
      // the completer to dispose its own handle synchronously.
      final handle = info.clone();
      stream.removeListener(listener);
      try {
        final image = handle.image;
        final width = image.width;
        final height = image.height;
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (data == null) {
          completer.complete(ThumbnailBarAnalysis.none);
          return;
        }
        completer.complete(
          analyzeThumbnailBars(data.buffer.asUint8List(), width: width, height: height),
        );
      } catch (_) {
        completer.complete(ThumbnailBarAnalysis.none);
      } finally {
        handle.dispose();
      }
    },
    onError: (_, _) => finish(ThumbnailBarAnalysis.none),
  );

  stream.addListener(listener);
  onCancel?.call(() => finish(ThumbnailBarAnalysis.none));
  return completer.future;
}

/// Overridable in tests so widget tests can supply synthetic pixel analyses
/// without hitting the network.
final thumbnailBarAnalyzerProvider = Provider<ThumbnailBarAnalyzer>((ref) => analyzeNetworkThumbnailBars);

const int _kThumbnailBarCacheLimit = 64;

/// Bounded per-container cache of pixel analyses keyed by thumbnail URL.
///
/// Storing the raw [ThumbnailBarAnalysis] rather than the final [CoverCrop]
/// means that when `videoInfoProvider` finishes loading later (bringing an
/// artist badge, song credit, or Art Track description), [nowPlayingCoverCropProvider]
/// re-evaluates synchronously without re-decoding the image.
final _thumbnailBarCacheProvider = Provider<LinkedHashMap<String, ThumbnailBarAnalysis>>(
  (ref) => LinkedHashMap<String, ThumbnailBarAnalysis>(),
);

final _thumbnailBarAnalysisProvider = FutureProvider.autoDispose.family<ThumbnailBarAnalysis, String>((ref, url) async {
  final cache = ref.read(_thumbnailBarCacheProvider);
  final cached = cache[url];
  if (cached != null) return cached;

  final analyzer = ref.read(thumbnailBarAnalyzerProvider);
  final result = await analyzer(url, onCancel: ref.onDispose);
  if (result.width > 0) {
    if (cache.length >= _kThumbnailBarCacheLimit) {
      cache.remove(cache.keys.first);
    }
    cache[url] = result;
  }
  return result;
});

/// Artwork resolved for [AudioModeView], including its final shape and crop.
///
/// `null` while a fallback thumbnail is still being fetched/analysed (or while
/// a candidate pillarboxed thumbnail is waiting for music/Art-Track metadata),
/// so [AudioModeView] never paints an uncropped 16:9 frame before cropping it
/// to 1:1.
typedef ResolvedNowPlayingArt = ({
  String url,
  double aspectRatio,
  double cropScale,
});

/// Final artwork decision for [AudioModeView].
///
/// Watched only by `AudioModeView`, so no thumbnail decoding happens outside
/// audio-only mode.
final nowPlayingResolvedArtProvider = Provider<ResolvedNowPlayingArt?>((ref) {
  final art = ref.watch(nowPlayingArtProvider);
  if (art == null) return null;

  // A real song-credit cover is already a square — ready immediately.
  if (art.isCover) {
    return (url: art.url, aspectRatio: 1.0, cropScale: 1.0);
  }

  final cache = ref.read(_thumbnailBarCacheProvider);
  final analysis = cache[art.url] ?? ref.watch(_thumbnailBarAnalysisProvider(art.url)).value;
  // Hold off until pixel analysis completes so we never flash uncropped 16:9.
  if (analysis == null) return null;

  final item = ref.watch(playbackProvider.select((p) => p.item));
  if (item == null) return null;
  final detailAsync = ref.watch(videoInfoProvider(item.id));
  final detail = detailAsync.value;
  final channelName = detail?.channelName ?? item.channelName;

  final isTopic = isTopicChannel(channelName);
  final isArtTrack = isTopic || looksLikeArtTrackDescription(detail?.description);
  final hasMusicClue = item.isMusic ||
      item.isArtistChannel ||
      (detail?.isArtistChannel ?? false) ||
      isArtTrack ||
      (detail?.music.isNotEmpty ?? false);

  final crop = decideSquareCoverCrop(
    analysis,
    hasMusicClue: hasMusicClue,
    isArtTrack: isArtTrack,
  );
  if (crop != null) {
    return (url: art.url, aspectRatio: crop.aspectRatio, cropScale: crop.displayScale);
  }

  // Candidate pillarboxes that could still crop once video detail delivers
  // music / Art-Track clues: wait for detail instead of flashing 16:9 first.
  if (detailAsync.isLoading && couldCropWithMusicClue(analysis)) {
    return null;
  }

  return (url: art.url, aspectRatio: 16 / 9, cropScale: 1.0);
});

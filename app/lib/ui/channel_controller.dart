/// The channel page's logic — Task 42 §3, `protocol.md` §3.3b. The page's widgets are thin
/// over this, so the page can be restyled without touching what it does.
///
/// ## Public API (what a redesign sits on)
///
/// ```dart
/// final state = ref.watch(channelProvider(target));   // AsyncValue<ChannelViewState>
/// final channel = ref.read(channelProvider(target).notifier);
///
/// state.value?.page           // ChannelPage: header, tabs, searchParams, aboutToken
/// state.value?.tab            // the selected tab (kept while search results are showing)
/// state.value?.content        // ChannelContentState: what is on screen (a tab, or search results)
/// state.value?.about          // AsyncValue<ChannelAbout>? — null until asked for
/// state.value?.error          // the page itself would not load (NOT_FOUND included)
/// state.value?.canRetry       // whether a retry is worth offering for that
///
/// channel.selectTab(kind)     // switch tab; fetched fresh, as on YouTube (no tab cache)
/// channel.selectChip(chip)    // a sort or filter chip on the current tab
/// channel.followLink(link)    // a Home row's "View all": a tab of this channel (a playlist opens its page)
/// channel.loadMore()          // the next page of what is on screen, if there is one
/// channel.retry()             // the page, or the content, whichever failed
/// channel.search(query)       // search inside the channel
/// channel.closeSearch()       // back to the tab that was showing
/// channel.loadAbout()         // fetch the About panel (once; cached for the page)
/// ```
///
/// [target] is a `UC…` channel id or a channel link (`/@handle`, `/c/…`); the sidecar
/// resolves a link. Shorts are left out of every list here (out of scope, always).
///
/// Account-derived state (the subscribe button) is the viewer's: the page is re-read when
/// the viewer changes (`playlistViewerProvider`, CLAUDE.md "Account-derived state").
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:meta/meta.dart';

import '../data/rpc/client.dart';
import '../data/scheduled_starts.dart';
import '../domain/channel.dart';
import '../domain/feed_item.dart';
import '../domain/shelf.dart';
import 'playlist_controller.dart' show playlistViewerProvider;

// ---------------------------------------------------------------------------
// The four calls
// ---------------------------------------------------------------------------

/// The channel RPCs, behind an interface so tests can count and fake them.
abstract class ChannelService {
  Future<ChannelPage> get(String target);
  Future<ChannelTabResult> tab(String channelId, {String? params, String? continuation});
  Future<ChannelAbout> about(String token);
  Future<ChannelSearchResult> search(String channelId, {String? params, String? query, String? continuation});
}

class RpcChannelService implements ChannelService {
  const RpcChannelService();

  @override
  Future<ChannelPage> get(String target) async {
    final isId = RegExp(r'^UC[\w-]{22}$').hasMatch(target);
    final response = await RpcClient.instance.call('channel.get', isId ? {'channelId': target} : {'url': target});
    return ChannelPage.fromJson((response as Map).cast<String, Object?>());
  }

  @override
  Future<ChannelTabResult> tab(String channelId, {String? params, String? continuation}) async {
    final response = await RpcClient.instance.call('channel.tab', {
      'channelId': channelId,
      'params': ?params,
      'continuation': ?continuation,
    });
    return ChannelTabResult.fromJson((response as Map).cast<String, Object?>());
  }

  @override
  Future<ChannelAbout> about(String token) async {
    final response = await RpcClient.instance.call('channel.about', {'token': token});
    return ChannelAbout.fromJson((response as Map).cast<String, Object?>());
  }

  @override
  Future<ChannelSearchResult> search(String channelId, {String? params, String? query, String? continuation}) async {
    final response = await RpcClient.instance.call('channel.search', {
      'channelId': channelId,
      'params': ?params,
      'query': ?query,
      'continuation': ?continuation,
    });
    return ChannelSearchResult.fromJson((response as Map).cast<String, Object?>());
  }
}

final channelServiceProvider = Provider<ChannelService>((ref) => const RpcChannelService());

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

const Object _unchanged = Object();

/// What a failure says, and whether asking again is worth offering (`protocol.md` §4).
(String, RpcRetryMode) _failure(Object error) => switch (error) {
      RpcException(:final message, :final retry) => (message, retry),
      _ => (error.toString(), RpcRetryMode.user),
    };

/// Shorts are out of scope on a channel page, always (Task 42).
bool _shown(ShelfItem item) => switch (item) {
      ShelfTile(:final item) => item is! VideoItem || !item.isShort,
      ShelfPost() => true,
    };

/// What the content area shows: one tab's pages, or the search results.
@immutable
class ChannelContentState {
  const ChannelContentState({
    this.items = const [],
    this.shelves = const [],
    this.chips = const [],
    this.continuation,
    this.loading = false,
    this.error,
    this.errorRetry,
    this.query,
  });

  final List<ShelfItem> items;

  /// Home's rows; empty everywhere else.
  final List<Shelf> shelves;
  final List<ChannelChip> chips;
  final String? continuation;
  final bool loading;
  final String? error;
  final RpcRetryMode? errorRetry;

  /// The search query when this is search results; null for a tab.
  final String? query;

  bool get isSearch => query != null;
  bool get canRetry => error != null && errorRetry != RpcRetryMode.no;
  bool get hasMore => continuation != null;
  bool get isEmpty => items.isEmpty && shelves.isEmpty;

  /// Every video tile of the list, in a row of Home or not.
  List<VideoItem> get videos => [...items.videos, for (final shelf in shelves) ...shelf.items.videos];

  List<ChannelChip> get sorts => [for (final chip in chips) if (!chip.isFilter) chip];
  List<ChannelChip> get filters => [for (final chip in chips) if (chip.isFilter) chip];

  ChannelContentState copyWith({
    List<ShelfItem>? items,
    List<Shelf>? shelves,
    List<ChannelChip>? chips,
    Object? continuation = _unchanged,
    bool? loading,
    Object? error = _unchanged,
    Object? errorRetry = _unchanged,
  }) {
    return ChannelContentState(
      items: items ?? this.items,
      shelves: shelves ?? this.shelves,
      chips: chips ?? this.chips,
      continuation: identical(continuation, _unchanged) ? this.continuation : continuation as String?,
      loading: loading ?? this.loading,
      error: identical(error, _unchanged) ? this.error : error as String?,
      errorRetry: identical(errorRetry, _unchanged) ? this.errorRetry : errorRetry as RpcRetryMode?,
      query: query,
    );
  }

  /// The same list with [next] in the place of that video's tiles.
  ChannelContentState withVideo(VideoItem next) => copyWith(
        items: items.withVideo(next),
        shelves: [for (final shelf in shelves) shelf.withItems(shelf.items.withVideo(next))],
      );

  /// One tab result, Shorts left out.
  static ChannelContentState fromTab(ChannelTabResult result) => ChannelContentState(
        items: [for (final item in result.items) if (_shown(item)) item],
        shelves: [
          for (final shelf in result.shelves)
            if (shelf.category != ShelfCategory.shorts)
              shelf.withItems([for (final item in shelf.items) if (_shown(item)) item]),
        ].where((shelf) => shelf.items.isNotEmpty).toList(),
        chips: result.chips,
        continuation: result.continuation,
      );
}

@immutable
class ChannelViewState {
  const ChannelViewState({
    this.page,
    this.tab,
    this.content = const ChannelContentState(),
    this.about,
    this.error,
    this.errorRetry,
    this.notFound = false,
    this.droppedTabsShown = false,
  });

  /// Null only when the page itself failed ([error]).
  final ChannelPage? page;

  /// The selected tab, kept while search results show so closing the search returns to it.
  final ChannelTabKind? tab;
  final ChannelContentState content;

  /// Null until [ChannelController.loadAbout] is called.
  final AsyncValue<ChannelAbout>? about;

  /// The page would not load at all. `NOT_FOUND` carries YouTube's sentence and no retry.
  final String? error;
  final RpcRetryMode? errorRetry;

  /// The target is not a channel: it does not exist (`NOT_FOUND`), or it is a link to
  /// something else (`BAD_REQUEST`, which `@a` in the search box answers).
  final bool notFound;

  /// Whether the "tabs not shown" snackbar has been shown for this page.
  final bool droppedTabsShown;

  bool get canRetry => error != null && errorRetry != RpcRetryMode.no;
  ChannelHeader? get header => page?.header;

  /// The tabs the page shows: an unknown kind (a newer sidecar's) is left out.
  List<ChannelTab> get tabs => [for (final tab in page?.tabs ?? const <ChannelTab>[]) if (tab.kind != ChannelTabKind.unknown) tab];

  ChannelViewState copyWith({
    Object? tab = _unchanged,
    ChannelContentState? content,
    Object? about = _unchanged,
    bool? droppedTabsShown,
  }) {
    return ChannelViewState(
      page: page,
      tab: identical(tab, _unchanged) ? this.tab : tab as ChannelTabKind?,
      content: content ?? this.content,
      about: identical(about, _unchanged) ? this.about : about as AsyncValue<ChannelAbout>?,
      error: error,
      errorRetry: errorRetry,
      notFound: notFound,
      droppedTabsShown: droppedTabsShown ?? this.droppedTabsShown,
    );
  }
}

// ---------------------------------------------------------------------------
// Controller
// ---------------------------------------------------------------------------

class ChannelController extends AsyncNotifier<ChannelViewState> {
  ChannelController(this.target);

  /// A `UC…` id or a channel link.
  final String target;

  /// Bumped by every request that replaces what is on screen, so a slow answer for a tab
  /// the user has already left cannot land on top of the one they are looking at.
  int _generation = 0;

  /// Turns a scheduled stream's tile live once it has started, as in the feeds
  /// (`architecture.md` §2.7). One per [build], so a page that was left or re-read has none.
  late ScheduledStarts _scheduled;

  ChannelService get _service => ref.read(channelServiceProvider);

  @override
  FutureOr<ChannelViewState> build() async {
    // The subscribe state is the viewer's: re-read under a new one.
    ref.watch(playlistViewerProvider);
    _generation++;
    final scheduled = _scheduled = ScheduledStarts(onChanged: _replaceTile);
    ref.onDispose(scheduled.dispose);
    try {
      final page = await _service.get(target);
      final first = page.firstTab;
      final content = first == null ? const ChannelContentState() : ChannelContentState.fromTab(first);
      scheduled.watch(content.videos, liveTab: first?.kind == ChannelTabKind.live);
      return ChannelViewState(
        page: page,
        tab: first?.kind ?? (page.tabs.isEmpty ? null : page.tabs.first.kind),
        content: content,
      );
    } catch (e) {
      final (message, retry) = _failure(e);
      final code = e is RpcException ? e.code : null;
      return ChannelViewState(
        // The sidecar's `BAD_REQUEST` text is for a log, not for the page.
        error: code == 'BAD_REQUEST' ? 'This link does not lead to a channel.' : message,
        errorRetry: retry,
        notFound: code == 'NOT_FOUND' || code == 'BAD_REQUEST',
      );
    }
  }

  ChannelViewState? get _current => state.value;

  /// A tile of this channel's own that came without its name or avatar: a sort, a next page
  /// or search results carry no header (`protocol.md` §3.3b), so the page's own fills them.
  /// A playlist's name line then holds the type label ("Playlist") instead of nothing.
  List<ShelfItem> _withOwner(List<ShelfItem> items) {
    final header = _current?.header;
    if (header == null) return items;
    return [
      for (final item in items)
        switch (item) {
          ShelfTile(item: final VideoItem video) when video.channelId == header.channelId && video.channelName.isEmpty =>
            ShelfTile(video.copyWith(channelName: header.name, channelAvatarUrl: video.channelAvatarUrl ?? header.avatarUrl)),
          ShelfTile(item: final PlaylistItem playlist)
              when playlist.channelId == header.channelId && !(playlist.channelName?.contains(header.name) ?? false) =>
            ShelfTile(playlist.copyWith(channelName: header.name)),
          _ => item,
        },
    ];
  }
  String? get _channelId => _current?.header?.channelId;

  void _set(ChannelViewState next) {
    if (ref.mounted) state = AsyncData(next);
  }

  /// Show a list that has just come, and follow its scheduled streams. Not part of [_set]: the empty
  /// list shown while a tab loads would forget the starts already looked up, which are often the
  /// next tab's as well.
  void _arrived(ChannelContentState content) {
    final now = _current!.copyWith(content: content);
    _set(now);
    _scheduled.watch(content.videos, liveTab: now.tab == ChannelTabKind.live && !content.isSearch);
  }

  void _replaceTile(VideoItem next) {
    final current = _current;
    if (current != null) _set(current.copyWith(content: current.content.withVideo(next)));
  }

  /// Switch tab. Fetched fresh every time, as YouTube's own page does.
  Future<void> selectTab(ChannelTabKind kind) async {
    final current = _current;
    final channelId = _channelId;
    if (current == null || channelId == null) return;
    final tab = current.tabs.where((t) => t.kind == kind).firstOrNull;
    if (tab == null) return;
    await _replace(current.copyWith(tab: kind, content: const ChannelContentState(loading: true)),
        () => _service.tab(channelId, params: tab.params));
  }

  /// A sort or filter chip on the current tab (its token goes back as a continuation).
  Future<void> selectChip(ChannelChip chip) async {
    final current = _current;
    final channelId = _channelId;
    if (current == null || channelId == null || chip.selected || current.content.isSearch) return;
    await _replace(
      current.copyWith(content: current.content.copyWith(items: const [], shelves: const [], loading: true, error: null, errorRetry: null)),
      () => _service.tab(channelId, continuation: chip.token),
      keepChips: current.content.chips,
    );
  }

  /// A Home row's "View all" when it names another tab of this channel. A playlist link
  /// is the page's to open (it has a page of its own); this ignores it.
  Future<void> followLink(ShelfLink link) async {
    final current = _current;
    final channelId = _channelId;
    final params = link.tabParams;
    if (current == null || channelId == null || params == null) return;
    final kind = current.tabs.where((t) => t.params == params).firstOrNull?.kind;
    await _replace(current.copyWith(tab: kind, content: const ChannelContentState(loading: true)),
        () => _service.tab(channelId, params: params));
  }

  /// Fetch a tab page and put it on screen, unless something newer replaced it meanwhile.
  Future<void> _replace(ChannelViewState loading, Future<ChannelTabResult> Function() fetch, {List<ChannelChip>? keepChips}) async {
    final generation = ++_generation;
    _set(loading);
    final ref = this.ref;
    try {
      final result = await fetch();
      if (!ref.mounted || generation != _generation) return;
      var content = ChannelContentState.fromTab(result);
      content = content.copyWith(items: _withOwner(content.items));
      // A chip's reload normally re-sends the bar; if one did not, the old bar stays.
      if (content.chips.isEmpty && keepChips != null) content = content.copyWith(chips: keepChips);
      _arrived(content);
    } catch (e) {
      if (!ref.mounted || generation != _generation) return;
      final (message, retry) = _failure(e);
      _set(_current!.copyWith(content: loading.content.copyWith(loading: false, error: message, errorRetry: retry)));
    }
  }

  /// The next page of what is on screen. Not after a failure: the page offers a retry.
  Future<void> loadMore() async {
    final current = _current;
    final channelId = _channelId;
    if (current == null || channelId == null) return;
    final content = current.content;
    final token = content.continuation;
    if (token == null || content.loading || content.error != null) return;
    await _append(token);
  }

  Future<void> _append(String token) async {
    final current = _current!;
    final channelId = _channelId!;
    final generation = _generation;
    _set(current.copyWith(content: current.content.copyWith(loading: true, error: null, errorRetry: null)));
    final ref = this.ref;
    try {
      final List<ShelfItem> more;
      final String? next;
      if (current.content.isSearch) {
        final result = await _service.search(channelId, continuation: token);
        more = [for (final item in result.items) ShelfTile(item)];
        next = result.continuation;
      } else {
        final result = await _service.tab(channelId, continuation: token);
        more = result.items;
        next = result.continuation;
      }
      if (!ref.mounted || generation != _generation) return;
      final now = _current!.content;
      _arrived(now.copyWith(
        items: [...now.items, ..._withOwner([for (final item in more) if (_shown(item)) item])],
        continuation: next,
        loading: false,
      ));
    } catch (e) {
      if (!ref.mounted || generation != _generation) return;
      final (message, retry) = _failure(e);
      final now = _current!;
      _set(now.copyWith(content: now.content.copyWith(loading: false, error: message, errorRetry: retry)));
    }
  }

  /// Ask again for whatever failed: the page, the next page, or the tab.
  Future<void> retry() async {
    final current = _current;
    if (current == null) return;
    if (current.page == null) {
      if (current.canRetry) ref.invalidateSelf();
      return;
    }
    final content = current.content;
    if (!content.canRetry) return;
    if (content.isEmpty) {
      final query = content.query;
      if (query != null) {
        await search(query);
      } else if (current.tab != null) {
        await selectTab(current.tab!);
      }
      return;
    }
    final token = content.continuation;
    if (token != null) await _append(token);
  }

  /// Search inside the channel. An empty query does nothing. [returnTo] is the tab closing
  /// the search goes back to, when it is not the one on screen (the session restore).
  Future<void> search(String query, {ChannelTabKind? returnTo}) async {
    final current = _current;
    final channelId = _channelId;
    final params = current?.page?.searchParams;
    final trimmed = query.trim();
    if (current == null || channelId == null || params == null || trimmed.isEmpty) return;
    final generation = ++_generation;
    final loading = ChannelContentState(query: trimmed, loading: true);
    _set(current.copyWith(tab: returnTo ?? current.tab, content: loading));
    final ref = this.ref;
    try {
      final result = await _service.search(channelId, params: params, query: trimmed);
      if (!ref.mounted || generation != _generation) return;
      _arrived(ChannelContentState(
        query: trimmed,
        items: _withOwner([for (final item in result.items) if (_shown(ShelfTile(item))) ShelfTile(item)]),
        continuation: result.continuation,
      ));
    } catch (e) {
      if (!ref.mounted || generation != _generation) return;
      final (message, retry) = _failure(e);
      _set(_current!.copyWith(content: loading.copyWith(loading: false, error: message, errorRetry: retry)));
    }
  }

  /// Leave the search results for the tab that was showing (fetched fresh).
  Future<void> closeSearch() async {
    final current = _current;
    if (current == null || !current.content.isSearch) return;
    final tab = current.tab ?? (current.tabs.isEmpty ? null : current.tabs.first.kind);
    if (tab != null) await selectTab(tab);
  }

  /// Fetch the About panel. Once per page: it is the same answer every time.
  Future<void> loadAbout() async {
    final current = _current;
    final token = current?.page?.aboutToken;
    if (current == null || token == null) return;
    if (current.about is AsyncData || current.about is AsyncLoading) return;
    _set(current.copyWith(about: const AsyncLoading<ChannelAbout>()));
    final ref = this.ref;
    try {
      final about = await _service.about(token);
      if (!ref.mounted) return;
      _set(_current!.copyWith(about: AsyncData(about)));
    } catch (e, stack) {
      if (!ref.mounted) return;
      _set(_current!.copyWith(about: AsyncError<ChannelAbout>(e, stack)));
    }
  }

  /// The page has told the viewer which tabs it left out; it does not say so again.
  void markDroppedTabsShown() {
    final current = _current;
    if (current != null && !current.droppedTabsShown) _set(current.copyWith(droppedTabsShown: true));
  }
}

/// The visible channel page's sub-state (tab, in-channel search query, About modal) for
/// session restore. Kept apart from [channelProvider] so `captureSession` reads it without
/// ever creating or triggering a `channel.get` RPC.
@immutable
class ActiveChannelSession {
  const ActiveChannelSession({
    required this.target,
    this.tab,
    this.query,
    this.aboutOpen = false,
  });

  final String target;
  final String? tab;
  final String? query;
  final bool aboutOpen;

  @override
  bool operator ==(Object other) =>
      other is ActiveChannelSession &&
      other.target == target &&
      other.tab == tab &&
      other.query == query &&
      other.aboutOpen == aboutOpen;

  @override
  int get hashCode => Object.hash(target, tab, query, aboutOpen);
}

class ActiveChannelSessionNotifier extends Notifier<ActiveChannelSession?> {
  @override
  ActiveChannelSession? build() => null;

  void update({required String target, String? tab, String? query}) {
    final about = state?.target == target && (state?.aboutOpen ?? false);
    final next = ActiveChannelSession(target: target, tab: tab, query: query, aboutOpen: about);
    if (state != next) state = next;
  }

  void setAboutOpen(String target, bool open) {
    final current = state;
    final next = current != null && current.target == target
        ? ActiveChannelSession(target: target, tab: current.tab, query: current.query, aboutOpen: open)
        : ActiveChannelSession(target: target, aboutOpen: open);
    if (state != next) state = next;
  }
}

final activeChannelSessionProvider =
    NotifierProvider<ActiveChannelSessionNotifier, ActiveChannelSession?>(ActiveChannelSessionNotifier.new);

final channelProvider =
    AsyncNotifierProvider.autoDispose.family<ChannelController, ChannelViewState, String>(ChannelController.new);

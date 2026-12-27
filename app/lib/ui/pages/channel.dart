import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:silky_scroll/silky_scroll.dart';

import '../../domain/channel.dart';
import '../../domain/feed_item.dart';
import '../../domain/shelf.dart';
import '../../theme/screen_values.dart';
import '../account_actions.dart' show setSubscribedFromButton, subscriptionActionsProvider;
import '../auth_controller.dart';
import '../channel_controller.dart';
import '../focus_surface.dart';
import '../link_router.dart';
import '../open_video.dart';
import '../page_wrapper.dart';
import '../posts_view_preference.dart';
import '../player_shell.dart' show RouteTracker, rootNavigatorKey, routeTrackerProvider, watchRouteName;
import '../widgets/channel_badge.dart';
import '../widgets/feed_grid_metrics.dart';
import '../widgets/feed_view.dart' show ChannelTile;
import '../widgets/media_tile.dart';
import '../widgets/post_card.dart';
import '../widgets/shelf_row.dart';
import '../widgets/shortcut_tooltip.dart';
import '../widgets/subscribe_button.dart';
import 'playlist.dart' show openPlaylistPage;
import 'search_results.dart' show replaceWithSearch;
import 'watch.dart' show LinkifiedText;

/// The channel page — Task 42 §3. **A plain layout over `channel_controller.dart`**, which
/// holds every decision; these widgets only draw what it says and call it back, so the
/// page can be restyled freely. Find things in tests by the keys below, never by position.
///
/// Layout, after YouTube's own: banner; avatar, name and mark, handle and counts, the
/// description's start and the first link (both open About), Subscribe; the tab bar with
/// a search field at its end; the tab's sort and filter chips; the content.
const String channelRouteName = 'channel';

/// Opens a channel's page: [target] is a `UC…` id or a channel link.
///
/// **One page per channel in a row** (Task 42 §3, the watch page's rule from Task 36):
/// opening the channel that is already on top does nothing, and opening the channel
/// whose page is directly under the watch page goes back to it, tab and scroll position
/// kept, instead of stacking a second copy.
void openChannelPage(
  String target, {
  ProviderContainer? container,
  String? fallbackSearchQuery,
  ChannelTabKind? initialTab,
  String? initialSearchQuery,
  bool openAboutOnLoad = false,
}) {
  final navigator = rootNavigatorKey.currentState;
  if (navigator == null) return;
  final tracker = container?.read(routeTrackerProvider) ?? _tracker;
  final pages = tracker?.pages ?? const <Route<dynamic>>[];
  final restoring = initialTab != null || initialSearchQuery != null || openAboutOnLoad;
  if (pages.isNotEmpty && !restoring) {
    final top = pages[pages.length - 1];
    final topIsTarget = top.settings.arguments == target || _resolvedIds[top] == target;
    if (top.navigator == navigator && top.settings.name == channelRouteName && topIsTarget) {
      return;
    }
  }
  if (pages.length >= 2 && !restoring) {
    final top = pages[pages.length - 1];
    final under = pages[pages.length - 2];
    // The same channel whether it was opened by its id or by a link (`/@handle`): the page
    // under knows the id it resolved to.
    final underIsTarget = under.settings.arguments == target || _resolvedIds[under] == target;
    if (top.navigator == navigator && top.settings.name == watchRouteName && under.settings.name == channelRouteName && underIsTarget) {
      navigator.pop();
      return;
    }
  }
  navigator.push(
    MaterialPageRoute<void>(
      settings: RouteSettings(name: channelRouteName, arguments: target),
      builder: (_) => ChannelScreen(
        target: target,
        fallbackSearchQuery: fallbackSearchQuery,
        initialTab: initialTab,
        initialSearchQuery: initialSearchQuery,
        openAboutOnLoad: openAboutOnLoad,
      ),
    ),
  );
}

/// The channel id each open channel page resolved its target to, by route: a page opened
/// from a link knows its `UC…` id only once it has loaded. Weak, so a closed page goes.
final Expando<String> _resolvedIds = Expando<String>('channel id');

/// The route tracker, for callers of [openChannelPage] with no container at hand. Set by
/// [ChannelScreen] as soon as one is built, which is before any second open can happen.
RouteTracker? _tracker;

/// Keys a test or a redesign can find the page's parts by.
abstract final class ChannelKeys {
  static const header = Key('channel-header');
  static const subscribe = Key('channel-subscribe');
  static const more = Key('channel-more');
  static const links = Key('channel-links');
  static const tabs = Key('channel-tabs');
  static const searchField = Key('channel-search-field');
  static const searchButton = Key('channel-search-button');
  static const chips = Key('channel-chips');
  static const content = Key('channel-content');
  static const about = Key('channel-about');
  static const searchStatus = Key('channel-search-status');
  static Key postsView(PostsView view) => Key('channel-posts-${view.name}');
  static Key tab(ChannelTabKind kind) => Key('channel-tab-${kind.name}');
}

class ChannelScreen extends ConsumerStatefulWidget {
  const ChannelScreen({
    super.key,
    required this.target,
    this.fallbackSearchQuery,
    this.initialTab,
    this.initialSearchQuery,
    this.openAboutOnLoad = false,
  });

  /// A `UC…` id or a channel link.
  final String target;

  /// When set (a bare `@handle` typed in the search bar), a target that is not a channel
  /// replaces this page with search results for it instead of an error slate.
  final String? fallbackSearchQuery;

  /// Session-restore targets applied once the channel page finishes its initial load.
  final ChannelTabKind? initialTab;
  final String? initialSearchQuery;
  final bool openAboutOnLoad;

  @override
  ConsumerState<ChannelScreen> createState() => _ChannelScreenState();
}

class _ChannelScreenState extends ConsumerState<ChannelScreen> {
  final _scroll = ScrollController();
  bool _fellBackToSearch = false;
  bool _appliedRestore = false;

  void _syncSessionState(ChannelViewState? state) {
    if (state == null || state.page == null) return;
    final query = state.content.isSearch ? state.content.query : null;
    final tab = state.tab?.name;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route == null || !route.isActive) return;
      ref.read(activeChannelSessionProvider.notifier).update(
            target: widget.target,
            tab: tab,
            query: query != null && query.trim().isNotEmpty ? query : null,
          );
    });
  }

  void _maybeApplyRestore(ChannelViewState? state) {
    if (_appliedRestore || state == null || state.page == null) return;
    final hasTab = widget.initialTab != null && widget.initialTab != state.tab && state.tabs.any((t) => t.kind == widget.initialTab);
    final query = widget.initialSearchQuery?.trim();
    final hasQuery = query != null && query.isNotEmpty && state.page?.searchParams != null;
    final hasAbout = widget.openAboutOnLoad && state.page?.aboutToken != null;
    _appliedRestore = true;
    if (!hasTab && !hasQuery && !hasAbout) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final notifier = ref.read(channelProvider(widget.target).notifier);
      if (hasQuery) {
        unawaited(notifier.search(query, returnTo: hasTab ? widget.initialTab : null));
      } else if (hasTab) {
        unawaited(notifier.selectTab(widget.initialTab!));
      }
      if (hasAbout) {
        unawaited(showChannelAbout(context, widget.target));
      }
    });
  }

  void _maybeFallbackToSearch(ChannelViewState? state) {
    final fallback = widget.fallbackSearchQuery;
    if (_fellBackToSearch || fallback == null || state == null || !state.notFound || state.page != null) return;
    _fellBackToSearch = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Whether or not it is on top: with a menu open over it, a page that only replaced
      // itself when current was left loading for ever.
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) replaceWithSearch(ref, fallback, route);
    });
  }

  @override
  void initState() {
    super.initState();
    _tracker = ref.read(routeTrackerProvider);
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// The next page when the end of what is loaded is near.
  void _onScroll() {
    if (!mounted || !_scroll.hasClients) return;
    final position = _scroll.position;
    if (!position.hasContentDimensions) return;
    if (position.pixels >= position.maxScrollExtent - 600) {
      unawaited(ref.read(channelProvider(widget.target).notifier).loadMore());
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = channelProvider(widget.target);
    final async = ref.watch(provider);
    // A page that landed short of the viewport cannot be scrolled to ask for more.
    ref.listen(provider, (previous, next) {
      final now = next.value;
      _maybeFallbackToSearch(now);
      _maybeApplyRestore(now);
      _syncSessionState(now);
      if (now == null || now.content.loading) return;
      WidgetsBinding.instance.addPostFrameCallback((_) => _onScroll());
      // The tabs this app leaves out, said once per page (Task 42 §2).
      final dropped = now.page?.droppedTabs ?? const <String>[];
      if (dropped.isNotEmpty && !now.droppedTabsShown) {
        ref.read(provider.notifier).markDroppedTabsShown();
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('Not shown in Rill: ${dropped.join(', ')}')),
        );
      }
    });
    _maybeFallbackToSearch(async.value);
    _maybeApplyRestore(async.value);
    _syncSessionState(async.value);
    final signedIn = ref.watch(authIdentityProvider.select((identity) => identity.$1));
    final route = ModalRoute.of(context);
    final resolved = async.value?.header?.channelId;
    if (route != null && resolved != null) _resolvedIds[route] = resolved;

    return PageWrapper(
      title: Text(async.value?.header?.name ?? 'Channel'),
      body: async.when(
        skipLoadingOnReload: signedIn,
        loading: () => const _Loading(),
        error: (error, _) => _Failure(message: '$error', onRetry: null),
        data: (state) {
          if (state.page == null) {
            if (state.notFound && widget.fallbackSearchQuery != null) return const _Loading();
            // NOT_FOUND carries YouTube's own sentence and offers no retry (§4).
            return _Failure(
              message: state.error ?? 'This channel could not be opened.',
              onRetry: state.canRetry ? () => ref.read(provider.notifier).retry() : null,
            );
          }
          return _ChannelBody(target: widget.target, state: state, scroll: _scroll);
        },
      ),
    );
  }
}

class _ChannelBody extends ConsumerWidget {
  const _ChannelBody({required this.target, required this.state, required this.scroll});

  final String target;
  final ChannelViewState state;
  final ScrollController scroll;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final header = state.header!;
    return SilkyCustomScrollView(
      controller: scroll,
      slivers: [
          SliverToBoxAdapter(
            child: _Centered(
              child: FocusSurface(
                child: _Header(target: target, header: header, page: state.page!),
              ),
            ),
          ),
          SliverPersistentHeader(
            pinned: true,
            delegate: _TabBarDelegate(
              child: _Centered(child: FocusSurface(child: _TabBar(target: target, state: state))),
              background: Theme.of(context).scaffoldBackgroundColor,
            ),
          ),
          SliverToBoxAdapter(
            child: _Centered(child: FocusSurface(key: ChannelKeys.content, child: _Content(target: target, state: state))),
          ),
      ],
    );
  }
}

/// Every part of the page sits in the same centred column as the rest of the app.
class _Centered extends StatelessWidget {
  const _Centered({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: ScreenValues.contentMaxWidth),
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: child),
        ),
      );
}

// ---------------------------------------------------------------------------
// Header
// ---------------------------------------------------------------------------

/// `17M` with the app's own unit; the sidecar sends the number YouTube drew an icon beside.
String _counts(ChannelHeader header) => [
      if (header.subscriberCountText != null) '${header.subscriberCountText} subscribers',
      if (header.videoCountText != null) '${header.videoCountText} videos',
    ].join(' • ');

class _Header extends ConsumerWidget {
  const _Header({required this.target, required this.header, required this.page});

  final String target;
  final ChannelHeader header;
  final ChannelPage page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final signedIn = ref.watch(authIdentityProvider.select((identity) => identity.$1));
    final subscribed = signedIn &&
        (ref.watch(subscriptionActionsProvider.select((actions) => actions[header.channelId])) ?? header.isSubscribed);
    final counts = _counts(header);
    final meta = [if (header.handle != null) header.handle!, if (counts.isNotEmpty) counts].join(' • ');
    void openAbout() => unawaited(showChannelAbout(context, target));

    return Column(
      key: ChannelKeys.header,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (header.bannerUrl != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: AspectRatio(
                aspectRatio: 6.2,
                child: Image.network(header.bannerUrl!, fit: BoxFit.cover, excludeFromSemantics: true, errorBuilder: (_, _, _) => const SizedBox.shrink()),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              ExcludeSemantics(
                child: CircleAvatar(
                  radius: 80,
                  backgroundColor: scheme.surfaceContainerHighest,
                  backgroundImage: header.avatarUrl == null ? null : NetworkImage(header.avatarUrl!),
                  onBackgroundImageError: header.avatarUrl == null ? null : (_, _) {},
                ),
              ),
              const SizedBox(width: 24),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    NoTabSelectionArea(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Semantics(
                            header: true,
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    header.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: text.headlineMedium?.copyWith(fontWeight: FontWeight.w700, color: scheme.onSurface),
                                  ),
                                ),
                                ChannelBadge(
                                  channelId: header.channelId,
                                  isArtistChannel: header.isArtistChannel,
                                  isVerified: header.isVerified,
                                  size: 20,
                                  paddingLeft: 6,
                                ),
                              ],
                            ),
                          ),
                          if (meta.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Semantics(
                              // The units, as YouTube says them, for a screen reader (`spoken.dart` reads numbers).
                              label: [if (header.handle != null) header.handle!, if (header.countsLabel != null) header.countsLabel!].join(', '),
                              excludeSemantics: true,
                              child: Text(meta, style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (header.descriptionSnippet != null) ...[
                      const SizedBox(height: 8),
                      KeyboardTap(
                        key: ChannelKeys.more,
                        label: 'About this channel. ${header.descriptionSnippet}',
                        onTap: page.aboutToken == null ? null : openAbout,
                        child: Text.rich(
                          TextSpan(children: [
                            TextSpan(text: header.descriptionSnippet!.replaceAll('\n', ' ')),
                            if (page.aboutToken != null)
                              TextSpan(text: '  ...more', style: TextStyle(fontWeight: FontWeight.w600, color: scheme.onSurface)),
                          ]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                    if (header.firstLinkText != null) ...[
                      const SizedBox(height: 4),
                      KeyboardTap(
                        key: ChannelKeys.links,
                        label: 'Links: ${header.firstLinkText}${header.moreLinksText == null ? '' : ' ${header.moreLinksText}'}',
                        onTap: page.aboutToken == null ? null : openAbout,
                        child: Text.rich(
                          TextSpan(children: [
                            TextSpan(text: header.firstLinkText, style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w600)),
                            if (header.moreLinksText != null) TextSpan(text: ' ${header.moreLinksText}'),
                          ]),
                          style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                    if (header.canSubscribe) ...[
                      const SizedBox(height: 12),
                      SubscribeButton(
                        key: ChannelKeys.subscribe,
                        channelId: header.channelId,
                        initiallySubscribed: subscribed,
                        minHeight: 40,
                        onSubscribe: (id) => setSubscribedFromButton(context, ref, id, subscribe: true),
                        onUnsubscribe: (id) => setSubscribedFromButton(context, ref, id, subscribe: false),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Tabs and search
// ---------------------------------------------------------------------------

class _TabBarDelegate extends SliverPersistentHeaderDelegate {
  _TabBarDelegate({required this.child, required this.background});

  final Widget child;
  final Color background;

  static const double height = 48;

  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) =>
      ColoredBox(color: background, child: SizedBox(height: height, child: child));

  @override
  bool shouldRebuild(_TabBarDelegate oldDelegate) => oldDelegate.child != child || oldDelegate.background != background;
}

class _TabBar extends ConsumerStatefulWidget {
  const _TabBar({required this.target, required this.state});

  final String target;
  final ChannelViewState state;

  @override
  ConsumerState<_TabBar> createState() => _TabBarState();
}

class _TabBarState extends ConsumerState<_TabBar> {
  final _query = TextEditingController();
  final _queryFocus = FocusNode();

  /// Where focus goes when the field closes: the field had it, and with nothing to take it
  /// the next Tab started again from the top of the window.
  final _searchButtonFocus = FocusNode(debugLabel: 'channel search button');
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    final initialQuery = widget.state.content.isSearch ? widget.state.content.query : null;
    if (initialQuery != null && initialQuery.isNotEmpty) {
      _query.text = initialQuery;
    }
  }

  @override
  void didUpdateWidget(covariant _TabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final now = widget.state;
    // A tab chosen over the results leaves the search: its words do not stay over the tab.
    if (!now.content.isSearch && (oldWidget.state.content.isSearch || oldWidget.state.tab != now.tab)) {
      _searching = false;
      _query.clear();
    }
    final query = now.content.isSearch ? now.content.query : null;
    if (query != null && query.isNotEmpty && _query.text.isEmpty && !_queryFocus.hasFocus) {
      _query.text = query;
    }
  }

  @override
  void dispose() {
    _query.dispose();
    _queryFocus.dispose();
    _searchButtonFocus.dispose();
    super.dispose();
  }

  ChannelController get _channel => ref.read(channelProvider(widget.target).notifier);

  void _openSearch() {
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _queryFocus.requestFocus());
  }

  void _closeSearch() {
    setState(() => _searching = false);
    _query.clear();
    if (widget.state.content.isSearch) unawaited(_channel.closeSearch());
    // Taken as soon as the button is back in the tree.
    _searchButtonFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final state = widget.state;
    final searchActive = state.content.isSearch;
    return DecoratedBox(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: scheme.outlineVariant))),
      child: Row(
        key: ChannelKeys.tabs,
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final tab in state.tabs)
                    _TabButton(
                      key: ChannelKeys.tab(tab.kind),
                      label: tab.title,
                      selected: !searchActive && state.tab == tab.kind,
                      onTap: () => unawaited(_channel.selectTab(tab.kind)),
                    ),
                ],
              ),
            ),
          ),
          if (state.page?.searchParams != null)
            _searching || searchActive
                ? SizedBox(
                    width: 240,
                    child: CallbackShortcuts(
                      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _closeSearch},
                      child: TextField(
                        key: ChannelKeys.searchField,
                        controller: _query,
                        focusNode: _queryFocus,
                        textInputAction: TextInputAction.search,
                        // Without this Enter takes focus off the field, and the next Tab starts
                        // from the top of the window instead of going on to the results.
                        onEditingComplete: _query.clearComposing,
                        textAlignVertical: TextAlignVertical.center,
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: 'Search this channel',
                          prefixIcon: const Icon(Icons.search, size: 20),
                          suffixIcon: IconButton(
                            icon: const Icon(Icons.close, size: 18, semanticLabel: 'Close search'),
                            onPressed: _closeSearch,
                          ),
                        ),
                        onSubmitted: (value) => unawaited(_channel.search(value)),
                      ),
                    ),
                  )
                : IconButton(
                    key: ChannelKeys.searchButton,
                    focusNode: _searchButtonFocus,
                    icon: const Icon(Icons.search, semanticLabel: 'Search this channel'),
                    onPressed: _openSearch,
                  ),
        ],
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton({super.key, required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      button: true, // an `InkWell` does not say so (F74)
      selected: selected,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          height: _TabBarDelegate.height,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(width: 2, color: selected ? scheme.onSurface : Colors.transparent)),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Content
// ---------------------------------------------------------------------------

class _Content extends ConsumerWidget {
  const _Content({required this.target, required this.state});

  final String target;
  final ChannelViewState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final content = state.content;
    final channel = ref.read(channelProvider(target).notifier);

    final Widget body;
    if (content.isEmpty && content.loading) {
      body = const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()));
    } else if (content.isEmpty && content.error != null) {
      body = _Failure(message: content.error!, onRetry: content.canRetry ? () => unawaited(channel.retry()) : null);
    } else if (content.isEmpty && content.isSearch) {
      // The line above it has said there are none.
      body = const SizedBox.shrink();
    } else if (content.isEmpty) {
      body = const Padding(padding: EdgeInsets.all(48), child: Center(child: Text('Nothing here yet.')));
    } else if (content.shelves.isNotEmpty) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final shelf in content.shelves) ShelfRow(shelf: shelf, trailing: _viewAll(context, ref, shelf)),
        ],
      );
    } else if (content.items.every((item) => item is ShelfPost)) {
      body = _Posts(
        posts: [for (final item in content.items) (item as ShelfPost).post],
        ownerId: state.header?.channelId,
      );
    } else {
      body = _Grid(items: [for (final item in content.items) if (item is ShelfTile) item.item]);
    }

    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (content.isSearch) _SearchStatus(content: content),
          if (content.chips.isNotEmpty) _Chips(target: target, content: content),
          body,
          if (!content.isEmpty && (content.loading || content.error != null))
            Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: content.loading
                    ? const CircularProgressIndicator()
                    : _Failure(message: content.error!, onRetry: content.canRetry ? () => unawaited(channel.retry()) : null),
              ),
            ),
        ],
      ),
    );
  }

  /// A row's "See all": a playlist opens its page, a tab of this channel switches to it.
  Widget? _viewAll(BuildContext context, WidgetRef ref, Shelf shelf) {
    final link = shelf.link;
    if (link == null) return null;
    final playlistId = link.playlistId;
    final VoidCallback onTap = playlistId != null
        ? () => openPlaylistPage(playlistId)
        : () => unawaited(ref.read(channelProvider(target).notifier).followLink(link));
    final title = shelf.title;
    return TextButton(
      onPressed: onTap,
      child: Text('See all', semanticsLabel: title == null ? null : 'See all of $title'),
    );
  }
}

/// What a search inside the channel is doing, over its results.
///
/// **One live node for the whole search**, its words changing under it: Enter leaves focus in
/// the field, so a screen reader is told of the results only by this. Windows announces a
/// live region when its name changes, not when it appears, which is why it is there from the
/// first moment ("Searching") and a next page leaves it alone.
class _SearchStatus extends StatelessWidget {
  const _SearchStatus({required this.content});

  final ChannelContentState content;

  @override
  Widget build(BuildContext context) {
    final query = content.query;
    final line = !content.isEmpty
        ? 'Results for "$query"'
        : content.loading
            ? 'Searching for "$query"…'
            : content.error != null
                ? 'Could not search for "$query"'
                : 'No results for "$query"';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Semantics(
        key: ChannelKeys.searchStatus,
        container: true,
        liveRegion: true,
        label: line,
        child: ExcludeSemantics(child: Text(line, style: Theme.of(context).textTheme.titleMedium)),
      ),
    );
  }
}

class _Chips extends ConsumerWidget {
  const _Chips({required this.target, required this.content});

  final String target;
  final ChannelContentState content;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final channel = ref.read(channelProvider(target).notifier);
    return Padding(
      key: ChannelKeys.chips,
      padding: const EdgeInsets.only(bottom: 12),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final chip in content.sorts)
            ChoiceChip(label: Text(chip.label), selected: chip.selected, onSelected: (_) => unawaited(channel.selectChip(chip))),
          if (content.filters.isNotEmpty && content.sorts.isNotEmpty) const SizedBox(width: 8),
          for (final chip in content.filters)
            FilterChip(label: Text(chip.label), selected: chip.selected, onSelected: (_) => unawaited(channel.selectChip(chip))),
        ],
      ),
    );
  }
}

/// Videos, Live, playlists and search results: the app's ordinary tiles, which bring their
/// hover previews, menus, Watch Later and queue buttons and members-only pill with them.
class _Grid extends ConsumerWidget {
  const _Grid({required this.items});

  final List<FeedItem> items;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = FeedGridMetrics.columnCount(constraints.maxWidth, false);
        final rows = <Widget>[];
        for (var start = 0; start < items.length; start += columns) {
          final row = items.sublist(start, (start + columns).clamp(0, items.length));
          rows.add(Padding(
            padding: EdgeInsets.only(bottom: FeedGridMetrics.verticalSpacing(false)),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: FeedGridMetrics.horizontalSpacing,
              children: [
                for (var i = 0; i < columns; i++)
                  Expanded(child: i < row.length ? _tile(context, ref, row[i]) : const SizedBox.shrink()),
              ],
            ),
          ));
        }
        return Column(children: rows);
      },
    );
  }

  Widget _tile(BuildContext context, WidgetRef ref, FeedItem item) {
    if (item is ChannelItem) return ChannelTile.small(channel: item);
    final spec = specFor(item);
    if (spec == null) return const SizedBox.shrink();
    return MediaTile(
      spec: spec,
      onTap: tapHandlerFor(context, ref, item),
      onThumbnailTap: thumbnailTapHandlerFor(context, ref, item),
      onAddToQueue: () => queueFromTile(ref, item),
      onWatchLater: () => unawaited(addToWatchLater(context, item)),
      menu: menuForTile(context, ref, item, spec),
    );
  }
}

/// The Posts tab: whole posts one under the other, or cards in columns, as chosen here.
class _Posts extends ConsumerWidget {
  const _Posts({required this.posts, required this.ownerId});

  final List<PostItem> posts;

  /// This page's channel: its own name on a post is not a link to where the viewer already is.
  final String? ownerId;

  static const double _listWidth = 760;
  static const double _gridGap = 16;
  static const double _minCardWidth = 300;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(postsViewProvider);
    final scheme = Theme.of(context).colorScheme;
    bool linked(PostItem post) => post.authorChannelId != ownerId;

    Widget toggle(PostsView value, IconData icon, String label) => ShortcutTooltip(
          label: label,
          silent: true,
          announce: false,
          delay: const Duration(milliseconds: 300),
          child: IconButton(
            key: ChannelKeys.postsView(value),
            icon: Icon(icon, size: 20, semanticLabel: label),
            isSelected: view == value,
            color: scheme.onSurfaceVariant,
            style: IconButton.styleFrom(
              backgroundColor: view == value ? scheme.surfaceContainerHighest : null,
              foregroundColor: view == value ? scheme.onSurface : null,
            ),
            onPressed: () => unawaited(ref.read(postsViewProvider.notifier).set(value)),
          ),
        );

    final Widget body = switch (view) {
      PostsView.list => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _listWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [for (final post in posts) PostListCard(key: ValueKey(post.id), post: post, linkAuthor: linked(post))],
            ),
          ),
        ),
      PostsView.grid => LayoutBuilder(
          builder: (context, constraints) {
            final columns = ((constraints.maxWidth + _gridGap) / (_minCardWidth + _gridGap)).floor().clamp(1, 4);
            return Column(
              spacing: _gridGap,
              children: [
                for (var start = 0; start < posts.length; start += columns)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: _gridGap,
                    children: [
                      for (var i = start; i < start + columns; i++)
                        Expanded(
                          child: i < posts.length
                              ? PostCard(
                                  key: ValueKey(posts[i].id),
                                  post: posts[i],
                                  height: PostCardMetrics.gridHeight,
                                  linkAuthor: linked(posts[i]),
                                )
                              : const SizedBox.shrink(),
                        ),
                    ],
                  ),
              ],
            );
          },
        ),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          spacing: 4,
          children: [
            toggle(PostsView.list, Icons.view_agenda_outlined, 'List view'),
            toggle(PostsView.grid, Icons.grid_view_outlined, 'Grid view'),
          ],
        ),
        const SizedBox(height: 12),
        body,
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// About
// ---------------------------------------------------------------------------

/// The About panel, as a dialog over the page. Fetched on first open (`loadAbout`).
Future<void> showChannelAbout(BuildContext context, String target) {
  final container = ProviderScope.containerOf(context, listen: false);
  unawaited(container.read(channelProvider(target).notifier).loadAbout());
  container.read(activeChannelSessionProvider.notifier).setAboutOpen(target, true);
  return showDialog<void>(
    context: context,
    builder: (context) => _AboutDialog(target: target),
  ).whenComplete(() {
    container.read(activeChannelSessionProvider.notifier).setAboutOpen(target, false);
  });
}

/// `https://www.example.test/` as YouTube shows it: `example.test`.
String _shownAddress(String url) =>
    url.replaceFirst(RegExp(r'^https?://(?:www\.)?'), '').replaceFirst(RegExp(r'/$'), '');

class _AboutDialog extends ConsumerWidget {
  const _AboutDialog({required this.target});

  final String target;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final state = ref.watch(channelProvider(target)).value;
    final about = state?.about;
    final header = state?.header;

    // Anything shown in the app opens under this dialog's route: close it first.
    void open(String url) {
      final container = ProviderScope.containerOf(context, listen: false);
      if (opensInApp(url)) Navigator.of(context).pop();
      openLink(url, container: container);
    }

    final linkStyle = text.bodyMedium!.copyWith(color: scheme.primary);
    Widget info(IconData icon, Widget line) => Row(
          children: [
            ExcludeSemantics(child: Icon(icon, size: 18, color: scheme.onSurfaceVariant)),
            const SizedBox(width: 10),
            Flexible(child: line),
          ],
        );

    Widget section(String title, Widget child) => Padding(
          padding: const EdgeInsets.only(bottom: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(header: true, child: Text(title, style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
              const SizedBox(height: 8),
              child,
            ],
          ),
        );

    final Widget body = switch (about) {
      null || AsyncLoading() => const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
      AsyncError(:final error) => Text('$error'),
      AsyncData(:final value) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (value.description != null)
              section(
                'Description',
                LinkifiedText(
                  text: value.description!,
                  baseStyle: text.bodyMedium!.copyWith(color: scheme.onSurface),
                  linkStyle: linkStyle,
                  selectable: false,
                  onLinkTap: open,
                ),
              ),
            if (value.artistBio != null)
              section(
                'Biography',
                LinkifiedText(
                  text: value.artistBio!,
                  baseStyle: text.bodyMedium!.copyWith(color: scheme.onSurface),
                  linkStyle: linkStyle,
                  selectable: false,
                  onLinkTap: open,
                ),
              ),
            if (value.links.isNotEmpty)
              section(
                'Links',
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 10,
                  children: [
                    for (final link in value.links)
                      info(
                        Icons.link,
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(link.title),
                            KeyboardTap(
                              label: '${link.title}, ${_shownAddress(link.url)}',
                              onTap: () => open(link.url),
                              child: ExcludeSemantics(child: Text(_shownAddress(link.url), style: linkStyle)),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            section(
              'More info',
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  // The browser, never [openLink]: that would open the page already under this.
                  if (value.canonicalUrl case final address?)
                    info(
                      Icons.public,
                      KeyboardTap(
                        label: 'Open $address in the browser',
                        onTap: () => openInBrowser(address.startsWith('http') ? address : 'https://$address'),
                        child: ExcludeSemantics(child: Text(address, style: linkStyle)),
                      ),
                    ),
                  for (final (icon, line) in [
                    (Icons.person_outline, value.subscriberCountText),
                    (Icons.play_circle_outline, value.videoCountText),
                    (Icons.trending_up, value.viewCountText),
                    (Icons.info_outline, value.joinedText),
                    (Icons.language, value.country),
                  ])
                    if (line != null) info(icon, Text(line)),
                ],
              ),
            ),
          ],
        ),
    };

    return Dialog(
      key: ChannelKeys.about,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 640),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 12, 16),
          child: SelectableSurface(child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: Text(header?.name ?? 'About', style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700))),
                  IconButton(
                    icon: const Icon(Icons.close, semanticLabel: 'Close'),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Flexible(child: SingleChildScrollView(padding: const EdgeInsets.only(right: 12), child: body)),
            ],
          )),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// States
// ---------------------------------------------------------------------------

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => const Center(child: CircularProgressIndicator());
}

class _Failure extends StatelessWidget {
  const _Failure({required this.message, required this.onRetry});

  final String message;

  /// Null when asking again would get the same answer (`NOT_FOUND`).
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(message, textAlign: TextAlign.center),
              if (onRetry != null) ...[
                const SizedBox(height: 12),
                FilledButton.tonal(onPressed: onRetry, child: const Text('Try again')),
              ],
            ],
          ),
        ),
      );
}

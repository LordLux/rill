/// The player's keyboard shortcuts, and the guard that keeps them out of text.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart' show MenuItemButton, Slider;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/zoom/zoom_geometry.dart';
import '../captions_controller.dart';
import '../queue_controller.dart';
import 'action_feedback.dart';
import 'controls.dart' show formatClock;
import '../playback_controller.dart';
import '../sleep_timer.dart' show sleepEndProvider;
import '../focus_surface.dart';
import '../player_shell.dart';
import 'settings_menu.dart';
import 'view_mode.dart';
import '../settings/settings_page.dart' show settingsDialogOpen;
import '../zoom/zoom_controller.dart';
import '../zoom/zoom_settings.dart';

enum PlayerAction {
  playPause,
  seekBackward,
  seekForward,
  volumeUp,
  volumeDown,
  mute,
  fullscreen,
  theatre,
  escape,
  seekToDecile,
  frameBackward,
  frameForward,
  previous,
  next,
  miniPlayer,
  captions,
}

/// The visible label for an action's current keybinding — a tooltip's own
/// "M" badge reads straight from here rather than carrying its own copy of
/// the letter.
///
/// **This is the one thing a future rebind feature should have to change.**
/// Hand-kept in sync with [resolvePlayerShortcut] rather than derived from
/// it — that function is an if-chain matching on modifier combinations
/// (`Shift+P`) that `LogicalKeyboardKey` has no single-glyph label for, and a
/// derivation clever enough to produce these strings automatically would be
/// more code, and less legible, than the dozen entries below. When shortcuts
/// become user-configurable, this becomes a lookup into whatever holds the
/// user's bindings instead of a `const` — every tooltip that reads it today
/// needs no change at all.
///
/// Omitted rather than guessed for anything with no single clean label: the
/// two-speed seeks (arrows vs. `,`/`.`, plain vs. Shift), volume up/down (no
/// discrete button shows them today), and `escape`/`seekToDecile` (neither is
/// a button).
const Map<PlayerAction, String> playerActionKeyLabel = {
  PlayerAction.playPause: 'Space',
  PlayerAction.mute: 'M',
  PlayerAction.fullscreen: 'F',
  PlayerAction.theatre: 'T',
  PlayerAction.miniPlayer: 'I',
  PlayerAction.captions: 'C',
  PlayerAction.previous: 'Shift+P',
  PlayerAction.next: 'Shift+N',
};

/// One resolved key press. [seconds] carries ∓5 or ∓10; [decile] carries 0–9.
@immutable
class PlayerShortcut {
  const PlayerShortcut(this.action, {this.seconds = 0, this.decile});

  final PlayerAction action;
  final int seconds;
  final int? decile;

  @override
  bool operator ==(Object other) =>
    other is PlayerShortcut &&
    other.action == action &&
    other.seconds == seconds &&
    other.decile == decile;

  @override
  int get hashCode => Object.hash(action, seconds, decile);

  @override
  String toString() => 'PlayerShortcut($action, ${seconds}s, decile=$decile)';
}

/// Whether a text field owns the keyboard right now.
///
/// **The whole of "typing `f` in the search box must not go fullscreen"**, and
/// it has to be explicit: character input reaches a `TextField` over the
/// text-input channel, so `EditableText` leaves a plain `f` unhandled and it
/// propagates to every ancestor handler.
///
/// The focused node is the one inside `EditableText`, so the field is found by
/// walking up from it rather than by inspecting the node.
bool textEntryHasFocus() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  return context.findAncestorWidgetOfExactType<EditableText>() != null;
}

/// Whether a focused control has an enabled `Activate` action: the thing Space presses.
bool _focusedControlActivates() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  final action = Actions.maybeFind<ActivateIntent>(context);
  return action != null && action.isEnabled(const ActivateIntent());
}

/// Whether the keyboard user has Tabbed onto a control that handles Space.
///
/// The player's handler is global and runs before the focus tree, so without
/// this a focused button never sees Space — it would pause the video instead,
/// and a control reached by Tab could not be pressed with the key that presses
/// it. **Only for focus the ring shows** (`highlightMode` is `traditional`, which
/// is what the keyboard sets and any pointer press ends): Space presses the
/// control, and pauses nothing. After a click there is no ring, and Space is the
/// pause key (below). `k` pauses either way, and no other key is touched.
bool keyboardFocusHandlesActivate() {
  if (FocusManager.instance.highlightMode != FocusHighlightMode.traditional) return false;
  return _focusedControlActivates();
}

/// A click focuses the control under it (`FocusRing`) and shows no ring, so Space after one is
/// the pause key. **Exactly one of the two acts on a press:** a key the player handles still
/// reaches the focus tree, so the clicked control would be pressed as well, and clicking Like
/// and pressing Space paused the video *and* took the like off. Focus is taken off the control
/// and the change applied now, before the tree sees this key, rather than in the microtask
/// Flutter defers it to.
void _releaseClickFocusForSpace() {
  if (!_focusedControlActivates()) return;
  FocusManager.instance.primaryFocus?.unfocus();
  FocusManager.instance.applyFocusChangesIfNeeded();
}

bool _isArrow(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.arrowLeft ||
    key == LogicalKeyboardKey.arrowRight ||
    key == LogicalKeyboardKey.arrowUp ||
    key == LogicalKeyboardKey.arrowDown;

/// Whether the focused widget uses the arrow keys itself: a `Slider`, or anything
/// under an [ArrowKeyClaim]. However it got focus, as above: a slider that was clicked
/// moved *and* the video seeked.
bool focusClaimsArrows() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  return context.findAncestorWidgetOfExactType<Slider>() != null ||
      context.findAncestorWidgetOfExactType<ArrowKeyClaim>() != null;
}

/// A key press, as a player action — or null for everything else.
///
/// Down events only. Repeats are dropped deliberately: a held arrow key would
/// queue one seek per repeat, and F15 measured a 1.2–1.3 s stall per seek.
PlayerShortcut? resolvePlayerShortcut(KeyEvent event) {
  if (event is! KeyDownEvent) return null;

  final keyboard = HardwareKeyboard.instance;
  // `Ctrl+F` is find, `Alt+F` is a menu, `Win+…` belongs to the shell. Shift is
  // not excluded — it changes nothing about these keys and excluding it would
  // make caps-lock a silent off switch.
  if (keyboard.isControlPressed || keyboard.isAltPressed || keyboard.isMetaPressed) {
    return null;
  }

  return playerShortcutFor(event.logicalKey, shift: keyboard.isShiftPressed);
}

/// The player's key table: what [key] does, with or without Shift. The zoom's key bindings are
/// checked against this too, so none can take a key the player uses.
PlayerShortcut? playerShortcutFor(LogicalKeyboardKey key, {required bool shift}) {
  // `Shift + P` / `Shift + N` — the queue, from the keyboard.
  //
  // They exist because the buttons do not always: previous and next are drawn
  // only when the queue has somewhere to go, so on an ordinary video there is
  // nothing on the bar to press. Shifted rather than bare, because `n` and `p`
  // are the sort of letters a later feature wants, and because these move to a
  // *different video* — the one action here that cannot be undone by pressing
  // the same key again.
  if (key == LogicalKeyboardKey.keyP && shift) return const PlayerShortcut(PlayerAction.previous);
  if (key == LogicalKeyboardKey.keyN && shift) return const PlayerShortcut(PlayerAction.next);
  if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.keyK) return const PlayerShortcut(PlayerAction.playPause);
  if (key == LogicalKeyboardKey.arrowLeft) return const PlayerShortcut(PlayerAction.seekBackward, seconds: 5);
  if (key == LogicalKeyboardKey.arrowRight) return const PlayerShortcut(PlayerAction.seekForward, seconds: 5);
  if (key == LogicalKeyboardKey.keyJ) return const PlayerShortcut(PlayerAction.seekBackward, seconds: 10);
  if (key == LogicalKeyboardKey.keyL) return const PlayerShortcut(PlayerAction.seekForward, seconds: 10);
  if (key == LogicalKeyboardKey.arrowUp) return const PlayerShortcut(PlayerAction.volumeUp);
  if (key == LogicalKeyboardKey.arrowDown) return const PlayerShortcut(PlayerAction.volumeDown);
  if (key == LogicalKeyboardKey.keyM) return const PlayerShortcut(PlayerAction.mute);
  if (key == LogicalKeyboardKey.keyF) return const PlayerShortcut(PlayerAction.fullscreen);
  if (key == LogicalKeyboardKey.keyT) return const PlayerShortcut(PlayerAction.theatre);
  if (key == LogicalKeyboardKey.keyI) return const PlayerShortcut(PlayerAction.miniPlayer);
  // `C`, the same key youtube.com uses. Subject to [textEntryHasFocus] like
  // every other letter here — typing "c" in the search box must not turn on
  // subtitles behind it.
  if (key == LogicalKeyboardKey.keyC) return const PlayerShortcut(PlayerAction.captions);
  if (key == LogicalKeyboardKey.escape) return const PlayerShortcut(PlayerAction.escape);

  // TODO add end and home for seeking to the start and end of the video
  // TODO add `Shift + ,` and `Shift + .` for .25x speed increase/decrease
  // TODO add `q` to toggle the queue, `Shift + q` to clear it, and `Shift + m` to toggle the menu

  // `,` and `.` step one frame; with Shift they step one second.
  //
  // **Both spellings of each key, and that is not belt-and-braces.** Flutter
  // derives the logical key from the character the layout produces, so
  // Shift + `,` arrives as `LogicalKeyboardKey.less` on a US layout and as
  // `comma` with the shift flag set on others. Matching only one spelling makes
  // the Shift row of the table work on some keyboards and silently not on
  // others — and `<` cannot be typed without Shift, so the two branches below
  // cannot disagree about which one a press meant.
  if (key == LogicalKeyboardKey.comma || key == LogicalKeyboardKey.less) //
    return shift ? const PlayerShortcut(PlayerAction.seekBackward, seconds: 1) : const PlayerShortcut(PlayerAction.frameBackward);

  if (key == LogicalKeyboardKey.period || key == LogicalKeyboardKey.greater) //
    return shift ? const PlayerShortcut(PlayerAction.seekForward, seconds: 1) : const PlayerShortcut(PlayerAction.frameForward);

  final decile = _decileOf(key);
  if (decile != null) return PlayerShortcut(PlayerAction.seekToDecile, decile: decile);

  return null;
}

int? _decileOf(LogicalKeyboardKey key) {
  const digits = <LogicalKeyboardKey>[
    LogicalKeyboardKey.digit0,
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];
  const numpad = <LogicalKeyboardKey>[
    LogicalKeyboardKey.numpad0,
    LogicalKeyboardKey.numpad1,
    LogicalKeyboardKey.numpad2,
    LogicalKeyboardKey.numpad3,
    LogicalKeyboardKey.numpad4,
    LogicalKeyboardKey.numpad5,
    LogicalKeyboardKey.numpad6,
    LogicalKeyboardKey.numpad7,
    LogicalKeyboardKey.numpad8,
    LogicalKeyboardKey.numpad9,
  ];
  final digit = digits.indexOf(key);
  if (digit >= 0) return digit;
  final pad = numpad.indexOf(key);
  return pad >= 0 ? pad : null;
}

/// Installs the shortcuts for as long as its subtree is mounted.
///
/// A global [HardwareKeyboard] handler rather than a `Shortcuts` widget, because
/// the focus chain is not a reliable delivery route here: with nothing focused,
/// the primary focus is the root scope and a `Focus` widget partway down the
/// tree is simply not on the path. The player is above the `Navigator` and has
/// to answer keys whether or not anything in the page has taken focus — so the
/// handler is global and the *scoping* is done by [textEntryHasFocus] instead.
class PlayerShortcuts extends ConsumerStatefulWidget {
  const PlayerShortcuts({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<PlayerShortcuts> createState() => _PlayerShortcutsState();
}

class _PlayerShortcutsState extends ConsumerState<PlayerShortcuts> {
  /// What had focus when F6 moved it into the miniplayer, for F6 to give back.
  FocusNode? _beforeMiniPlayer;

  /// F6, Windows' "next pane": into the miniplayer, and out again. Nothing to do
  /// when the miniplayer is not on screen.
  bool _toggleMiniPlayerFocus() {
    final shown = ref.read(playbackProvider).item != null &&
        _inMiniPlayer();
    if (!shown) return false;

    final scope = ref.read(miniPlayerScopeProvider);
    if (scope.hasFocus) {
      final before = _beforeMiniPlayer;
      _beforeMiniPlayer = null;
      if (before != null && before.context != null && before.canRequestFocus) {
        before.requestFocus();
      } else {
        scope.unfocus();
      }
    } else {
      _beforeMiniPlayer = FocusManager.instance.primaryFocus;
      scope.requestFocus();
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    FocusManager.instance.addEarlyKeyEventHandler(_claimArrows);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    FocusManager.instance.removeEarlyKeyEventHandler(_claimArrows);
    super.dispose();
  }

  /// Ends an arrow's trip when it is the player's. **[_onKey] returning true does not do that:**
  /// the focus tree gets every key a [HardwareKeyboard] handler saw, and its default for an arrow
  /// is to move focus in that direction and scroll the page to it. So a few presses of Down changed
  /// the volume and then walked the page away, until focus landed on something that wanted the
  /// arrows itself. Repeats too: a held arrow is not a player action, and must not scroll either.
  KeyEventResult _claimArrows(KeyEvent event) {
    if (event is KeyUpEvent || !_isArrow(event.logicalKey)) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed || keyboard.isAltPressed || keyboard.isMetaPressed) return KeyEventResult.ignored;
    // The same gates as [_onKey]: whoever it stands aside for keeps the key.
    if (textEntryHasFocus() || settingsDialogOpen || focusClaimsArrows()) return KeyEventResult.ignored;
    if (ref.read(playbackProvider).item == null) return KeyEventResult.ignored;
    if (_isVertical(event.logicalKey) && _inMiniPlayer()) return KeyEventResult.ignored;
    // And a menu or a dialog moves between its own entries with them.
    if (ref.read(playerMenuProvider).open || _focusInMenu()) return KeyEventResult.ignored;
    return KeyEventResult.handled;
  }

  /// The player is the miniplayer: playing, but the watch page is not the page and it is not
  /// fullscreen. Up and Down there are the page's, to move around it, and change no volume.
  bool _inMiniPlayer() => ref.read(currentRouteProvider) != watchRouteName && !ref.read(playerViewProvider).fullscreen;

  bool _isVertical(LogicalKeyboardKey key) => key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown;

  bool _focusInMenu() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    return context.findAncestorWidgetOfExactType<ArrowNavigation>() != null ||
        context.findAncestorWidgetOfExactType<MenuItemButton>() != null ||
        ModalRoute.of(context) is PopupRoute;
  }

  bool _onKey(KeyEvent event) {
    // Before the text-field gate: F6 is not a character, and leaving the search
    // box for the miniplayer is exactly when it is wanted.
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.f6) return _toggleMiniPlayerFocus();

    if (textEntryHasFocus()) return false;

    // The settings dialog sits over the page, the watch page included: its keys are its own
    // (Escape closes it, arrows and Space work its controls), never the video's under it.
    if (settingsDialogOpen) return false;

    // While the sleep timer's countdown is up, Escape is its Cancel (`SleepCountdownBanner`) and
    // nothing else: not a fullscreen exit or a menu close as well.
    if (event.logicalKey == LogicalKeyboardKey.escape && ref.read(sleepEndProvider) != null) return false;

    final shortcut = resolvePlayerShortcut(event);
    if (shortcut == null) return _zoomKey(event);
    // Space is the one key a focused control also wants (see above).
    if (event.logicalKey == LogicalKeyboardKey.space && keyboardFocusHandlesActivate()) return false;
    // So are the arrows, for a focused slider or reorder handle.
    if (_isArrow(event.logicalKey) && focusClaimsArrows()) return false;

    // Nothing to control. Returning false leaves the key to the rest of the app
    // rather than swallowing every space bar on a page with no video on it.
    if (ref.read(playbackProvider).item == null) return false;

    // The miniplayer's Up and Down are the page's, not the volume's.
    if (_isVertical(event.logicalKey) && _inMiniPlayer()) return false;

    // Space is about to pause, and no control the keyboard walked onto has it: see above.
    if (event.logicalKey == LogicalKeyboardKey.space) _releaseClickFocusForSpace();

    return _dispatch(shortcut);
  }

  /// A zoom key (Task 41), under the player's own rules: down only, no Ctrl, Alt or Win, nothing
  /// while typing (checked above), and nothing with no video. A crop key where no crop is drawn is
  /// not taken.
  bool _zoomKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed || keyboard.isAltPressed || keyboard.isMetaPressed) return false;
    final settings = ref.read(zoomSettingsProvider);
    if (!settings.enabled || !settings.keysEnabled || ref.read(playbackProvider).item == null) return false;

    final pressed = ZoomKey.of(event.logicalKey, shift: keyboard.isShiftPressed);
    final zoom = ref.read(zoomProvider.notifier);
    final feedback = ref.read(actionFeedbackProvider.notifier);
    for (final action in ZoomAction.values) {
      if (settings.keys[action] != pressed) continue;
      switch (action) {
        case ZoomAction.original:
          zoom.setMode(ZoomMode.original);
          feedback.zoomMode(ZoomMode.original);
        case ZoomAction.auto:
          return _pickCrop(zoom, ZoomMode.auto);
        case ZoomAction.cover:
          return _pickCrop(zoom, ZoomMode.cover);
        case ZoomAction.wide32:
          return _pickCrop(zoom, ZoomMode.wide32);
        case ZoomAction.wide21:
          return _pickCrop(zoom, ZoomMode.wide21);
        case ZoomAction.zoomIn:
          // Nothing to confirm at the end of the range, where the press changes nothing.
          final before = ref.read(zoomProvider).steps;
          zoom.zoomBy(1);
          if (ref.read(zoomProvider).steps != before) feedback.zoomStep(zoomIn: true, percent: ref.read(zoomProvider).percent);
        case ZoomAction.zoomOut:
          final before = ref.read(zoomProvider).steps;
          zoom.zoomBy(-1);
          if (ref.read(zoomProvider).steps != before) feedback.zoomStep(zoomIn: false, percent: ref.read(zoomProvider).percent);
      }
      return true;
    }
    for (final ratio in settings.ratios) {
      if (ratio.key != pressed) continue;
      return _pickCrop(zoom, ratio.mode, ratioText: ratio.ratioText);
    }
    return false;
  }

  bool _pickCrop(ZoomController zoom, ZoomMode mode, {String? ratioText}) {
    if (!zoom.canPick(mode)) return false;
    zoom.setMode(mode);
    ref.read(actionFeedbackProvider.notifier).zoomMode(mode, ratioText: ratioText);
    return true;
  }

  bool _dispatch(PlayerShortcut shortcut) {
    final playback = ref.read(playbackProvider.notifier);
    final view = ref.read(playerViewProvider.notifier);
    final engine = ref.read(playbackEngineProvider);
    final feedback = ref.read(actionFeedbackProvider.notifier);
    // Nothing to confirm while nothing plays: the transport methods do nothing then.
    final playable = !ref.read(playbackProvider).isUnplayable;

    switch (shortcut.action) {
      case PlayerAction.playPause:
        if (playable) feedback.playPause(playing: playingAfterToggle(ref.read(playbackProvider), engine));
        playback.togglePlayPause();
      case PlayerAction.seekBackward:
        if (playable) feedback.seekBy(-shortcut.seconds);
        playback.seekBy(Duration(seconds: -shortcut.seconds));
      case PlayerAction.seekForward:
        if (playable) feedback.seekBy(shortcut.seconds);
        playback.seekBy(Duration(seconds: shortcut.seconds));
      case PlayerAction.volumeUp:
        playback.nudgeVolume(volumeStep);
        feedback.volume(playback.shownVolume);
      case PlayerAction.volumeDown:
        playback.nudgeVolume(-volumeStep);
        feedback.volume(playback.shownVolume);
      case PlayerAction.mute:
        playback.toggleMute();
        feedback.muted(playback.shownVolume);
      case PlayerAction.fullscreen:
        view.toggleFullscreen();
      case PlayerAction.theatre:
        // The watch page's layout, which outlives leaving the page (`view_mode.dart`):
        // `T` from the feed would flip it where nobody can see it.
        if (ref.read(currentRouteProvider) != watchRouteName) return false;
        view.toggleTheatre();
      case PlayerAction.escape:
        // Nothing here is open off the watch page, and a theatre that persists must not
        // be dropped by an Esc that was closing a tile menu or a dialog on the feed. The
        // exception is fullscreen entered from the miniplayer, which Esc has to leave.
        if (ref.read(currentRouteProvider) != watchRouteName && !ref.read(playerViewProvider).fullscreen) return false;
        // **The menu first, and all of it at once.** `Esc` on an open subpage
        // closes the whole thing rather than stepping back a page — the back
        // arrow is what walks the stack, and a key that took two presses to
        // dismiss one panel would be a key doing the arrow's job badly.
        // `close()` resets the page too, so the next open starts at the root.
        if (ref.read(playerMenuProvider).open) {
          // The one exception: the sleep timer's *Custom…* page, a small form, where Escape goes
          // back a page (Task 38) — from a field (its own handler, since this one stands aside for
          // text entry) or from a button (here).
          if (ref.read(playerMenuProvider).page == SettingsPage.sleepTimerCustom) {
            ref.read(playerMenuProvider.notifier).back();
            return true;
          }
          ref.read(playerMenuProvider.notifier).close();
          return true;
        }
        // The one shortcut that can decline. With neither mode on, `Esc` is
        // somebody else's key.
        return view.escape();
      case PlayerAction.seekToDecile:
        final duration = ref.read(playbackProvider).hold?.duration ?? engine.duration;
        if (playable && duration > Duration.zero) {
          final fraction = (shortcut.decile ?? 0) / 10;
          feedback.seekTo(formatClock(Duration(milliseconds: (duration.inMilliseconds * fraction).round())), fraction: fraction);
        }
        playback.seekToFraction((shortcut.decile ?? 0) / 10);
      case PlayerAction.frameBackward:
        if (playable && !ref.read(playbackProvider).isLoading) feedback.frameStep(forward: false);
        playback.stepFrame(-1);
      case PlayerAction.frameForward:
        if (playable && !ref.read(playbackProvider).isLoading) feedback.frameStep(forward: true);
        playback.stepFrame(1);
      case PlayerAction.previous:
        if (ref.read(queueProvider).hasPrevious) feedback.queueMove(next: false);
        playback.previous();
      case PlayerAction.next:
        if (ref.read(queueProvider).hasNext) feedback.queueMove(next: true);
        playback.next();
      case PlayerAction.miniPlayer:
        toMiniPlayerIn(ProviderScope.containerOf(context, listen: false));
      case PlayerAction.captions:
        // Declines when the video has no tracks, rather than swallowing the key
        // — the same shape as `escape`. `toggle()` is already a no-op on an
        // empty list; returning false here also leaves `c` to the rest of the
        // app on a video that cannot have captions.
        if (!ref.read(captionsProvider).hasTracks) return false;
        feedback.captions(on: !ref.read(captionsProvider).isOn);
        unawaited(ref.read(captionsProvider.notifier).toggle());
    }
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// One press of ↑ or ↓, on mpv's 0–100 scale.
const double volumeStep = 5;

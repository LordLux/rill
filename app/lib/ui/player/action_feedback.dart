/// The centre icon and top strip that confirm a player action (`architecture.md` §2.8,
/// "Action feedback"). State here, painting in [ActionFeedbackOverlay].
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/playback/engine.dart';
import '../../data/zoom/zoom_geometry.dart';
import '../playback_controller.dart';
import '../../theme/tokens.dart';

/// One thing to show. [id] is what tells a repeat of the same action from no action.
@immutable
class ActionFeedback {
  const ActionFeedback({required this.id, required this.icon, this.detail});

  final int id;
  final IconData icon;
  final String? detail;
}

class ActionFeedbackController extends Notifier<ActionFeedback?> {
  int _next = 0;

  @override
  ActionFeedback? build() => null;

  void show(IconData icon, [String? detail]) => state = ActionFeedback(id: ++_next, icon: icon, detail: detail);

  /// The icon is the state the press leads to, the way YouTube draws it.
  void playPause({required bool playing}) => show(playing ? Icons.play_arrow_rounded : Icons.pause_rounded);

  void volume(double setting) {
    final percent = setting.round();
    show(
      percent <= 0
          ? Icons.volume_off_rounded
          : percent < 50
              ? Icons.volume_down_rounded
              : Icons.volume_up_rounded,
      '$percent%',
    );
  }

  void muted(double settingAfter) => settingAfter <= 0 ? show(Icons.volume_off_rounded, 'Muted') : volume(settingAfter);

  void captions({required bool on}) =>
      show(on ? Icons.closed_caption_rounded : Icons.closed_caption_disabled_rounded, on ? 'Captions on' : 'Captions off');

  void seekBy(int seconds) => show(
        seconds < 0 ? Icons.fast_rewind_rounded : Icons.fast_forward_rounded,
        '${seconds < 0 ? '−' : '+'}${seconds.abs()}s',
      );

  void frameStep({required bool forward}) => show(
        forward ? Icons.navigate_next_rounded : Icons.navigate_before_rounded,
        forward ? '+1 frame' : '−1 frame',
      );

  void seekTo(String clock) => show(Icons.update_rounded, 'Seeked to $clock');

  /// A picture mode picked with its key. [ratioText] names a custom ratio ("16:10").
  void zoomMode(ZoomMode mode, {String? ratioText}) {
    if (mode == ZoomMode.original) return show(Icons.crop_free_rounded, 'Original');
    if (mode == ZoomMode.auto) return show(Icons.auto_fix_high_rounded, 'Auto crop');
    if (mode == ZoomMode.cover) return show(Icons.aspect_ratio_rounded, 'Fill');
    show(Icons.aspect_ratio_rounded, ratioText ?? '${(mode.ratio! * 9).round()}:9');
  }

  /// A zoom step, with the zoom it ended on. Shown at either end of the range too: it is how the
  /// viewer learns there is no more.
  void zoomStep({required bool zoomIn, required int percent}) =>
      show(zoomIn ? Icons.zoom_in_rounded : Icons.zoom_out_rounded, '$percent%');

  void queueMove({required bool next}) =>
      show(next ? Icons.skip_next_rounded : Icons.skip_previous_rounded, next ? 'Next video' : 'Previous video');
}

final actionFeedbackProvider = NotifierProvider<ActionFeedbackController, ActionFeedback?>(ActionFeedbackController.new);

/// Whether a play/pause press now leads to playing, read *before* the press is applied.
bool playingAfterToggle(PlaybackState state, PlaybackEngine engine) =>
    state.isLoading ? !state.wantPlaying : !engine.playing;

const _fadeIn = Duration(milliseconds: 100);
const _hold = Duration(milliseconds: 500);
const _fadeOut = Duration(milliseconds: 300);

/// Painted over the video by `PlayerControls`, so the main player and fullscreen have it and
/// the miniplayer and hover previews, which mount no controls, do not.
///
/// Pointer-transparent and out of semantics: Narrator already hears the control's own state change.
/// Nothing in it hosts an overlay (no tooltip, no slider), which is what makes `ExcludeSemantics`
/// safe here (CLAUDE.md, Accessibility). An action made while one is showing replaces it and
/// restarts the cycle.
class ActionFeedbackOverlay extends ConsumerStatefulWidget {
  const ActionFeedbackOverlay({super.key});

  @override
  ConsumerState<ActionFeedbackOverlay> createState() => _ActionFeedbackOverlayState();
}

class _ActionFeedbackOverlayState extends ConsumerState<ActionFeedbackOverlay> with SingleTickerProviderStateMixin {
  static final _total = _fadeIn + _hold + _fadeOut;

  late final AnimationController _controller = AnimationController(vsync: this, duration: _total);
  ActionFeedback? _shown;

  /// 0 → 1 over the fade-in, 1 while held, 1 → 0 over the fade-out.
  late final Animation<double> _amount = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 0.0, end: 1.0).chain(CurveTween(curve: Curves.easeOut)), weight: _fadeIn.inMilliseconds.toDouble()),
    TweenSequenceItem(tween: ConstantTween(1.0), weight: _hold.inMilliseconds.toDouble()),
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.0).chain(CurveTween(curve: Curves.easeIn)), weight: _fadeOut.inMilliseconds.toDouble()),
  ]).animate(_controller);

  @override
  void initState() {
    super.initState();
    // `listenManual` fires on change only: what was showing before this mounted is not shown again.
    ref.listenManual<ActionFeedback?>(actionFeedbackProvider, (_, next) {
      if (next == null) return;
      setState(() => _shown = next);
      _controller.forward(from: 0);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    return IgnorePointer(
      child: ExcludeSemantics(
        child: AnimatedBuilder(
          animation: _amount,
          builder: (context, _) {
            final value = _amount.value;
            if (shown == null || value <= 0) return const SizedBox.shrink();
            return Stack(
              fit: StackFit.expand,
              children: [
                Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 48),
                    child: shown.detail == null ? null : _scaled(value, _Strip(text: shown.detail!)),
                  ),
                ),
                Center(child: _scaled(value, _Disc(icon: shown.icon))),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _scaled(double value, Widget child) => Opacity(opacity: value, child: Transform.scale(scale: value, child: child));
}

class _Disc extends StatelessWidget {
  const _Disc({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).tokens;
    return Container(
      width: 72,
      height: 72,
      decoration: BoxDecoration(color: tokens.scrim.withValues(alpha: 0.6), shape: BoxShape.circle),
      child: Icon(icon, color: tokens.onScrim, size: 40),
    );
  }
}

class _Strip extends StatelessWidget {
  const _Strip({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).tokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(color: tokens.scrim.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(4)),
      child: Text(
        text,
        style: TextStyle(color: tokens.onScrim, fontSize: 15, fontWeight: FontWeight.w500, decoration: TextDecoration.none),
      ),
    );
  }
}

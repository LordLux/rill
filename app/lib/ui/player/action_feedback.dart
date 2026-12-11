/// The centre icon and top strip that confirm a player action (`architecture.md` §2.8,
/// "Action feedback"). State here, painting in [ActionFeedbackOverlay].
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/widget_previews.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/playback/engine.dart';
import '../../data/zoom/zoom_geometry.dart';
import '../playback_controller.dart';
import '../../theme/accent.dart';
import '../../theme/app_theme.dart';
import '../../theme/tokens.dart';

/// A centre mark the icon font has no shape for, drawn by hand.
@immutable
sealed class ActionGlyph {
  const ActionGlyph();
}

/// A short seek bar with the dot where the seek landed.
class SeekBarGlyph extends ActionGlyph {
  const SeekBarGlyph(this.fraction);

  /// 0 at the start of the video, 1 at its end.
  final double fraction;
}

/// Two overlapping frames, the one stepped to drawn solid.
class FramesGlyph extends ActionGlyph {
  const FramesGlyph({required this.forward});

  final bool forward;
}

/// One thing to show, an [icon] or a [glyph]. [id] is what tells a repeat of the same action from
/// no action.
@immutable
class ActionFeedback {
  const ActionFeedback({required this.id, this.icon, this.glyph, this.detail, this.group}) : assert((icon == null) != (glyph == null));

  final int id;
  final IconData? icon;
  final ActionGlyph? glyph;
  final String? detail;

  /// Actions that are steps of one thing (volume, seeking by seconds) share a group: while one is
  /// on screen the next only changes what it says, with no second entrance.
  final String? group;
}

class ActionFeedbackController extends Notifier<ActionFeedback?> {
  int _next = 0;

  @override
  ActionFeedback? build() => null;

  void show(IconData icon, [String? detail, String? group]) => state = ActionFeedback(id: ++_next, icon: icon, detail: detail, group: group);

  void showGlyph(ActionGlyph glyph, [String? detail]) => state = ActionFeedback(id: ++_next, glyph: glyph, detail: detail);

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
      'volume',
    );
  }

  void muted(double settingAfter) => settingAfter <= 0 ? show(Icons.volume_off_rounded, 'Muted', 'volume') : volume(settingAfter);

  void captions({required bool on}) =>
      show(on ? Icons.closed_caption_rounded : Icons.closed_caption_disabled_rounded, on ? 'Captions on' : 'Captions off');

  void seekBy(int seconds) => show(
        seconds < 0 ? Icons.fast_rewind_rounded : Icons.fast_forward_rounded,
        '${seconds < 0 ? '−' : '+'}${seconds.abs()}s',
        'seek',
      );

  void frameStep({required bool forward}) => showGlyph(FramesGlyph(forward: forward), forward ? '+1 frame' : '−1 frame');

  /// A jump to a time. [fraction] is where in the video that is; null while the duration is unknown.
  void seekTo(String clock, {required double? fraction}) {
    final detail = 'Seeked to $clock';
    if (fraction == null) return show(Icons.update_rounded, detail);
    showGlyph(SeekBarGlyph(fraction.clamp(0.0, 1.0)), detail);
  }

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
      // The next step of what is still on screen: swap the content and restart the hold, with no
      // second entrance. An entrance still under way carries on.
      final again = next.group != null && next.group == _shown?.group && _amount.value > 0;
      setState(() => _shown = next);
      final entered = _fadeIn.inMicroseconds / _total.inMicroseconds;
      _controller.forward(from: !again ? 0 : math.min(_controller.value, entered));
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
                Center(child: _scaled(value, _Disc(icon: shown.icon, glyph: shown.glyph))),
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
  const _Disc({this.icon, this.glyph});

  final IconData? icon;
  final ActionGlyph? glyph;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).tokens;
    return Container(
      width: 72,
      height: 72,
      decoration: BoxDecoration(color: tokens.scrim.withValues(alpha: 0.6), shape: BoxShape.circle),
      child: switch (glyph) {
        final glyph? => CustomPaint(painter: ActionGlyphPainter(glyph, tokens.onScrim)),
        null => Icon(icon, color: tokens.onScrim, size: 40),
      },
    );
  }
}

/// Paints an [ActionGlyph] inside the 72 px disc.
@visibleForTesting
class ActionGlyphPainter extends CustomPainter {
  const ActionGlyphPainter(this.glyph, this.color);

  final ActionGlyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final middle = size.center(Offset.zero);
    Paint line(double width, [double alpha = 1]) => Paint()
      ..color = color.withValues(alpha: alpha)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = width;

    switch (glyph) {
      case SeekBarGlyph(:final fraction):
        final start = middle.translate(-22, 0);
        final dot = start.translate(44 * fraction, 0);
        canvas.drawLine(start, middle.translate(22, 0), line(4, 0.35));
        canvas.drawLine(start, dot, line(4));
        canvas.drawCircle(dot, 7, Paint()..color = color);
      case FramesGlyph(:final forward):
        void frame(double dx, double alpha, double width) => canvas.drawRRect(
              RRect.fromRectAndRadius(Rect.fromCenter(center: middle.translate(dx, 0), width: 24, height: 20), const Radius.circular(3)),
              line(width, alpha),
            );
        // The faded one first, so the solid one lies over it.
        frame(forward ? -8 : 8, 0.4, 3);
        frame(forward ? 8 : -8, 1, 3.5);
    }
  }

  @override
  bool shouldRepaint(ActionGlyphPainter old) => old.glyph != glyph || old.color != color;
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

/// The two hand-drawn marks, each in both states that differ.
@Preview(name: 'Action feedback marks')
Widget actionGlyphPreview() => MaterialApp(
      theme: buildRillTheme(kDefaultAccent),
      home: const Scaffold(
        body: Center(
          child: Wrap(
            spacing: 24,
            children: [
              _Disc(glyph: SeekBarGlyph(0.7)),
              _Disc(glyph: FramesGlyph(forward: true)),
              _Disc(glyph: FramesGlyph(forward: false)),
            ],
          ),
        ),
      ),
    );

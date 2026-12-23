import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/widget_previews.dart';

import '../../theme/accent.dart';
import '../../theme/app_theme.dart';
import '../../theme/tokens.dart';
import '../focus_surface.dart';
import '../widgets/shortcut_tooltip.dart';
import 'controls.dart' show formatClock;

/// What the control bar shows for a live stream instead of `1:23 / 4:56` (issue #58).
///
/// Live: how long the stream has been on, and a red dot. Behind: how far, and a grey one. A 24/7
/// station has no beginning worth counting from, so it shows no clock while it is live; nor does a
/// stream on for more than [longestUptime], which is what YouTube calls most stations.
class LiveClock extends StatefulWidget {
  const LiveClock({
    super.key,
    required this.lag,
    required this.isBehind,
    required this.onGoLive,
    this.startedAt,
    this.isStation = false,
    this.lagOverride,
  });

  /// Read once a second, not passed as a value: a paused stream reports nothing, and that is
  /// exactly when this has to keep counting.
  final Duration Function() lag;
  final bool Function() isBehind;
  final VoidCallback onGoLive;

  static const Duration longestUptime = Duration(days: 1);

  /// When the broadcast began; null when YouTube did not say.
  final DateTime? startedAt;
  final bool isStation;

  /// Where a held scrubber thumb is, as time behind live.
  final Duration? lagOverride;

  @override
  State<LiveClock> createState() => _LiveClockState();
}

class _LiveClockState extends State<LiveClock> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final behind = widget.lagOverride != null || widget.isBehind();
    final started = widget.startedAt;
    final uptime = started == null ? null : DateTime.now().difference(started);
    final clock = behind
        ? '-${formatClock(widget.lagOverride ?? widget.lag())}'
        : widget.isStation || uptime == null || uptime.isNegative || uptime > LiveClock.longestUptime
            ? null
            : formatClock(uptime);
    final tokens = Theme.of(context).tokens;
    final word = widget.isStation ? 'STATION' : 'LIVE';
    final spoken = widget.isStation ? 'Station' : 'Live';

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (clock != null)
          Flexible(
            // Not read out: it changes every second, and the button says which of the two it is.
            child: ExcludeSemantics(
              child: Text(
                clock,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.clip,
                style: const TextStyle(fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]),
              ),
            ),
          ),
        if (clock != null) const SizedBox(width: 2),
        // Always a button, so the keyboard does not lose it at the moment it is pressed.
        ShortcutTooltip(
          label: behind ? 'Go to live' : 'Watching live',
          silent: true,
          announce: false,
          child: KeyboardTap(
            key: liveButtonKey,
            label: behind ? '$spoken, behind. Go to live' : '$spoken, watching live',
            onTap: widget.onGoLive,
            child: ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.circle,
                      key: liveDotKey,
                      size: 6,
                      color: behind ? tokens.onScrim.withValues(alpha: 0.55) : tokens.liveBadge,
                    ),
                    const SizedBox(width: 4),
                    Text(word, maxLines: 1, softWrap: false, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

const Key liveButtonKey = ValueKey('player-live-button');
const Key liveDotKey = ValueKey('player-live-dot');

@Preview(name: 'Live clock')
Widget liveClockPreview() {
  Widget clock({required bool station, required int lag, bool known = true, int days = 0}) => Padding(
        padding: const EdgeInsets.all(4),
        child: LiveClock(
          lag: () => Duration(seconds: lag),
          isBehind: () => lag > 0,
          onGoLive: () {},
          isStation: station,
          startedAt: known ? DateTime.now().subtract(Duration(days: days, hours: 1, minutes: 24, seconds: 7)) : null,
        ),
      );
  return MaterialApp(
    theme: buildRillTheme(kDefaultAccent),
    home: Scaffold(
      backgroundColor: buildRillTheme(kDefaultAccent).tokens.scrim,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          clock(station: false, lag: 0),
          clock(station: false, lag: 13),
          clock(station: false, lag: 0, known: false),
          clock(station: false, lag: 0, days: 190),
          clock(station: true, lag: 0),
          clock(station: true, lag: 13),
        ],
      ),
    ),
  );
}

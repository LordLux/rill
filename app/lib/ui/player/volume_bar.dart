import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../widgets/bar_slider.dart';

/// The volume control: a 0–100 [BarSlider], not a Material `Slider`.
///
/// **Not a `Slider`, on purpose.** Every `Slider` hosts a value indicator in an
/// `OverlayPortal`, and the one in the player's control bar double-parents its
/// own semantics node when it is mounted (`architecture.md` F51), which the
/// Windows accessibility bridge answers by rejecting that update and every one
/// after it. [BarSlider] has no overlay, so there is nothing to double-parent. The
/// progress bar followed for the same reason (`ScrubberBar`).
///
/// Keyboard: arrows (5 at a time) and Home/End, and the arrows are claimed
/// (`ArrowKeyClaim`) so the player's own seek shortcut does not also fire.
class VolumeBar extends StatelessWidget {
  const VolumeBar({super.key, required this.value, required this.onChanged});

  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => BarSlider(
        value: value,
        onChanged: onChanged,
        label: 'Volume',
        valueText: (v) => '${v.round()}%',
        inactiveColor: Theme.of(context).tokens.onScrim.withValues(alpha: 0.25),
      );
}

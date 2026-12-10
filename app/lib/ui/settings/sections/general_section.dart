import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../theme/accent.dart';
import '../../scroll_step.dart';
import '../../session_restore.dart';
import '../settings_section.dart';
import '../settings_widgets.dart';

/// The switch for reopening where the viewer left off; tests find it by this key.
const ValueKey<String> restoreSessionSwitchKey = ValueKey('restore-session-switch');

/// The mouse-wheel step's slider and text box; tests find them by these keys.
const ValueKey<String> scrollStepSliderKey = ValueKey('scroll-step-slider');
const ValueKey<String> scrollStepFieldKey = ValueKey('scroll-step-field');

final SettingsSection generalSection = SettingsSection(
  id: 'general',
  title: 'General',
  icon: Icons.tune,
  order: 10,
  builder: (_) => const _GeneralSection(),
);

class _GeneralSection extends ConsumerWidget {
  const _GeneralSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accent = ref.watch(accentProvider);
    final step = ref.watch(scrollStepProvider);
    void setStep(int px) => unawaited(ref.read(scrollStepProvider.notifier).set(px));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsCard(
          title: 'Starting Rill',
          children: [
            // After an update the last video is always reopened; this is for a close the
            // viewer chose (`architecture.md` §2.17).
            SettingsSwitchRow(
              switchKey: restoreSessionSwitchKey,
              label: 'Reopen where I left off',
              detail: 'Open the last video, its queue and the page you were on, paused.',
              value: ref.watch(restoreSessionProvider),
              onChanged: (value) => unawaited(ref.read(restoreSessionProvider.notifier).setEnabled(value)),
            ),
          ],
        ),
        SettingsCard(
          title: 'Scrolling',
          detail: 'How far one notch of the mouse wheel scrolls a page or a row. '
              'A touchpad or touch screen follows your finger and is not affected.',
          children: [
            SettingsLabelledRow(
              label: 'Wheel step',
              child: SettingsSliderField(
                label: 'Wheel step',
                value: step,
                min: kScrollStepMinPx,
                max: kScrollStepMaxPx,
                step: kScrollStepIncrementPx,
                snap: kScrollStepSnapPx,
                unit: 'px',
                sliderKey: scrollStepSliderKey,
                fieldKey: scrollStepFieldKey,
                onChanged: setStep,
              ),
            ),
          ],
        ),
        SettingsCard(
          title: 'Appearance',
          detail: 'The colour of buttons, switches and highlights across Rill.',
          children: [
            SettingsLabelledRow(
              label: 'Accent colour',
              child: SettingsSwatches<Color>(
                label: 'Accent colour',
                size: 28,
                options: [for (final preset in kAccentPresets) (name: preset.name, color: preset.seed, value: preset.seed)],
                isSelected: (seed) => seed == accent,
                onPicked: (seed) => unawaited(ref.read(accentProvider.notifier).set(seed)),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

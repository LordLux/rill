import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widget_previews.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../theme/app_theme.dart';
import '../../../theme/accent.dart';
import '../../zoom/zoom_settings.dart';
import '../settings_section.dart';
import '../settings_widgets.dart';

/// The switches; tests find them by these keys.
const ValueKey<String> zoomEnabledSwitchKey = ValueKey('zoom-enabled-switch');
const ValueKey<String> zoomAutoSwitchKey = ValueKey('zoom-auto-switch');
const ValueKey<String> zoomKeysSwitchKey = ValueKey('zoom-keys-switch');
const ValueKey<String> zoomKeyMessageKey = ValueKey('zoom-key-message');
const ValueKey<String> zoomRatioNameKey = ValueKey('zoom-ratio-name');
const ValueKey<String> zoomRatioValueKey = ValueKey('zoom-ratio-value');
const ValueKey<String> zoomRatioAddKey = ValueKey('zoom-ratio-add');

ValueKey<String> zoomKeyButtonKey(String id) => ValueKey('zoom-key-$id');

final SettingsSection zoomSection = SettingsSection(
  id: 'zoom',
  title: 'Zoom',
  icon: Icons.aspect_ratio,
  order: 40,
  builder: (_) => const _ZoomSection(),
);

/// The section's content, for a test that mounts it alone.
@visibleForTesting
Widget zoomSectionBody() => const SingleChildScrollView(child: _ZoomSection());

/// "2.39:1", "2.39/1" or "2.39" as width and height, or null.
({double width, double height})? parseRatio(String text) {
  final parts = text.trim().replaceAll(',', '.').split(RegExp(r'[:/x]'));
  if (parts.isEmpty || parts.length > 2) return null;
  final width = double.tryParse(parts.first.trim());
  final height = parts.length == 2 ? double.tryParse(parts.last.trim()) : 1.0;
  if (width == null || height == null || width <= 0 || height <= 0) return null;
  final ratio = width / height;
  return ratio < 0.2 || ratio > 10 ? null : (width: width, height: height);
}

/// Everything the zoom is set up with (Task 41). No `Slider`s: this page scrolls (see
/// `settings_widgets.dart`).
class _ZoomSection extends ConsumerStatefulWidget {
  const _ZoomSection();

  @override
  ConsumerState<_ZoomSection> createState() => _ZoomSectionState();
}

class _ZoomSectionState extends ConsumerState<_ZoomSection> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _value = TextEditingController();

  /// Why the last key or ratio was refused.
  String? _message;

  @override
  void dispose() {
    _name.dispose();
    _value.dispose();
    super.dispose();
  }

  void _save(ZoomSettings next) => unawaited(ref.read(zoomSettingsProvider.notifier).set(next));

  /// Gives [key] to an action or a ratio, or says why not. A null key takes the binding away.
  void _bind(ZoomKey? key, {ZoomAction? action, String? ratioId}) {
    final settings = ref.read(zoomSettingsProvider);
    final refusal = key == null ? null : zoomKeyRefusal(settings, key, action: action, ratioId: ratioId);
    setState(() => _message = refusal);
    if (refusal != null) return;
    if (action != null) {
      _save(settings.copyWith(keys: {...settings.keys, action: key}));
    } else {
      _save(settings.copyWith(ratios: [for (final r in settings.ratios) r.id == ratioId ? r.withKey(key) : r]));
    }
  }

  void _add() {
    final settings = ref.read(zoomSettingsProvider);
    final parsed = parseRatio(_value.text);
    if (parsed == null) {
      setState(() => _message = 'Type a ratio such as 2.39:1.');
      return;
    }
    final name = _name.text.trim().isEmpty ? _value.text.trim() : _name.text.trim();
    var number = 1;
    while (settings.ratios.any((r) => r.id == 'custom$number')) {
      number++;
    }
    _name.clear();
    _value.clear();
    setState(() => _message = null);
    _save(settings.copyWith(
      ratios: [...settings.ratios, CustomRatio(id: 'custom$number', name: name, width: parsed.width, height: parsed.height)],
    ));
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(zoomSettingsProvider);
    final scheme = Theme.of(context).colorScheme;
    final on = settings.enabled;
    final interval = kScanIntervals.contains(settings.scanSeconds) ? settings.scanSeconds : null;

    String seconds(double s) => '${s == s.roundToDouble() ? s.round() : s} s';

    Widget message() => _message == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            child: Semantics(
              liveRegion: true,
              child: Text(_message!, key: zoomKeyMessageKey, style: TextStyle(fontSize: 13, color: scheme.error)),
            ),
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsCard(
          children: [
            SettingsSwitchRow(
              switchKey: zoomEnabledSwitchKey,
              label: 'Zoom',
              detail: 'Zoom in the player\'s Crop and Zoom menu; crop modes and black-bar removal in fullscreen and theatre.',
              value: on,
              onChanged: (value) => _save(settings.copyWith(enabled: value)),
            ),
          ],
        ),
        SettingsCard(
          title: 'Black bars',
          children: [
            SettingsSwitchRow(
              switchKey: zoomAutoSwitchKey,
              label: 'Remove black bars on new videos',
              detail: 'Each video starts in Auto. Off: each video starts in Original, and Auto is still there to pick.',
              value: settings.autoDetect,
              onChanged: on ? (value) => _save(settings.copyWith(autoDetect: value)) : null,
            ),
            SettingsLabelledRow(
              label: 'Check every',
              child: SettingsChoiceChips<double?>(
                label: 'Check every',
                value: interval,
                options: [for (final s in kScanIntervals) (label: seconds(s), value: s)],
                onPicked: on ? (value) => _save(settings.copyWith(scanSeconds: value)) : null,
              ),
            ),
          ],
        ),
        SettingsCard(
          title: 'Keys',
          detail: 'Press a key button, then the new key. Backspace removes it, Escape keeps it.',
          children: [
            SettingsSwitchRow(
              switchKey: zoomKeysSwitchKey,
              label: 'Zoom keys',
              value: settings.keysEnabled,
              onChanged: on ? (value) => _save(settings.copyWith(keysEnabled: value)) : null,
            ),
            for (final action in ZoomAction.values)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(child: ExcludeSemantics(child: Text(zoomActionLabel[action]!, style: const TextStyle(fontSize: 13)))),
                    _KeyButton(
                      key: zoomKeyButtonKey(action.name),
                      name: zoomActionLabel[action]!,
                      current: settings.keys[action],
                      onKey: on ? (key) => _bind(key, action: action) : null,
                    ),
                  ],
                ),
              ),
          ],
        ),
        message(),
        SettingsCard(
          title: 'Custom ratios',
          detail: 'Crop the picture to a ratio of your own.',
          children: [
            for (final ratio in settings.ratios)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(child: Text('${ratio.name} (${ratio.ratioText})', style: const TextStyle(fontSize: 13))),
                    _KeyButton(
                      key: zoomKeyButtonKey(ratio.id),
                      name: ratio.name,
                      current: ratio.key,
                      onKey: on ? (key) => _bind(key, ratioId: ratio.id) : null,
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.delete_outline, size: 18, semanticLabel: 'Remove ${ratio.name}'),
                      onPressed: on
                          ? () => _save(settings.copyWith(ratios: [for (final r in settings.ratios) if (r.id != ratio.id) r]))
                          : null,
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: zoomRatioNameKey,
                      controller: _name,
                      enabled: on,
                      decoration: const InputDecoration(labelText: 'Name', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 120,
                    child: TextField(
                      key: zoomRatioValueKey,
                      controller: _value,
                      enabled: on,
                      decoration: const InputDecoration(labelText: 'Ratio', hintText: '2.39:1', isDense: true),
                      onSubmitted: (_) => _add(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(key: zoomRatioAddKey, onPressed: on ? _add : null, child: const Text('Add')),
                ],
              ),
            ),
          ],
        ),
        SettingsCard(
          title: 'Advanced',
          detail: 'How bright a pixel in a bar may be, from 0 (black) to 255. Raise it if bars with noise stay.',
          children: [
            SettingsLabelledRow(
              label: 'Black threshold',
              child: Align(
                alignment: Alignment.centerLeft,
                child: SettingsStepper(
                  label: 'black threshold',
                  valueText: '${settings.blackThreshold}',
                  atMin: settings.blackThreshold <= kMinBlackThreshold,
                  atMax: settings.blackThreshold >= kMaxBlackThreshold,
                  onDecrease: on ? () => _save(settings.copyWith(blackThreshold: _threshold(settings, -4))) : null,
                  onIncrease: on ? () => _save(settings.copyWith(blackThreshold: _threshold(settings, 4))) : null,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  static int _threshold(ZoomSettings settings, int by) =>
      (settings.blackThreshold + by).clamp(kMinBlackThreshold, kMaxBlackThreshold);
}

/// A binding: shows the key, and once pressed takes the next one.
class _KeyButton extends StatefulWidget {
  const _KeyButton({super.key, required this.name, required this.current, required this.onKey});

  /// What the key is for, said with it.
  final String name;
  final ZoomKey? current;

  /// Null greys the button out. A null key removes the binding.
  final ValueChanged<ZoomKey?>? onKey;

  @override
  State<_KeyButton> createState() => _KeyButtonState();
}

class _KeyButtonState extends State<_KeyButton> {
  late final FocusNode _focus = FocusNode(onKeyEvent: _onKey, debugLabel: 'zoom key ${widget.name}');
  bool _listening = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _listening) setState(() => _listening = false);
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_listening || event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    // Tab still moves on, and a modifier on its own is the start of a combination.
    if (key == LogicalKeyboardKey.tab) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (LogicalKeyboardKey.collapseSynonyms({key}).any(const [
          LogicalKeyboardKey.shift,
          LogicalKeyboardKey.control,
          LogicalKeyboardKey.alt,
          LogicalKeyboardKey.meta,
        ].contains) ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.handled;
    }
    setState(() => _listening = false);
    if (key == LogicalKeyboardKey.escape) return KeyEventResult.handled;
    final removes = key == LogicalKeyboardKey.backspace || key == LogicalKeyboardKey.delete;
    widget.onKey?.call(removes ? null : ZoomKey.of(key, shift: keyboard.isShiftPressed));
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = _listening ? 'Press a key' : widget.current?.label ?? 'None';
    final enabled = widget.onKey != null;
    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      liveRegion: _listening,
      label: _listening ? 'Press a key for ${widget.name}, Escape to cancel' : '${widget.name} key: $text',
      child: Material(
        color: _listening ? scheme.primaryContainer : scheme.surfaceContainerHighest,
        borderRadius: const BorderRadius.all(Radius.circular(8)),
        child: InkWell(
          focusNode: _focus,
          borderRadius: const BorderRadius.all(Radius.circular(8)),
          onTap: enabled
              ? () {
                  _focus.requestFocus();
                  setState(() => _listening = true);
                }
              : null,
          child: ExcludeSemantics(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 96),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: enabled ? scheme.onSurface : scheme.onSurface.withValues(alpha: 0.5))),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

@Preview(name: 'Zoom settings')
Widget zoomSectionPreview() => ProviderScope(
      child: MaterialApp(
        theme: buildRillTheme(kDefaultAccent),
        home: const Scaffold(body: SingleChildScrollView(padding: EdgeInsets.all(24), child: _ZoomSection())),
      ),
    );

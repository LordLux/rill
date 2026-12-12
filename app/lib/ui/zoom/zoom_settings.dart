/// The *Zoom* settings — Task 41: what the settings page's section writes and the controller,
/// the player's menu and the shortcuts read.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/zoom/bar_detect.dart';
import '../../data/zoom/zoom_geometry.dart';
import '../player/shortcuts.dart';

const String zoomSettingsKey = 'zoom_settings';

/// The things a zoom key can do, besides picking a custom ratio.
enum ZoomAction { original, auto, cover, wide32, wide21, zoomIn, zoomOut }

const Map<ZoomAction, String> zoomActionLabel = {
  ZoomAction.original: 'Original',
  ZoomAction.auto: 'Auto',
  ZoomAction.cover: 'Cover',
  ZoomAction.wide32: '32:9',
  ZoomAction.wide21: '21:9',
  ZoomAction.zoomIn: 'Zoom in',
  ZoomAction.zoomOut: 'Zoom out',
};

/// A key, with or without Shift. Ctrl, Alt and Win are never part of one.
@immutable
class ZoomKey {
  const ZoomKey(this.keyId, {this.shift = false});

  ZoomKey.of(LogicalKeyboardKey key, {bool shift = false}) : this(key.keyId, shift: shift);

  final int keyId;
  final bool shift;

  LogicalKeyboardKey get key => LogicalKeyboardKey.findKeyByKeyId(keyId) ?? LogicalKeyboardKey(keyId);

  String get label {
    final name = key.keyLabel.isEmpty ? (key.debugName ?? 'Key') : key.keyLabel;
    return shift ? 'Shift+$name' : name;
  }

  Map<String, Object> toJson() => {'key': keyId, 'shift': shift};

  static ZoomKey? fromJson(Object? json) =>
      json is Map && json['key'] is int ? ZoomKey(json['key'] as int, shift: json['shift'] == true) : null;

  @override
  bool operator ==(Object other) => other is ZoomKey && other.keyId == keyId && other.shift == shift;

  @override
  int get hashCode => Object.hash(keyId, shift);

  @override
  String toString() => label;
}

final Map<ZoomAction, ZoomKey> defaultZoomKeys = {
  ZoomAction.original: ZoomKey.of(LogicalKeyboardKey.keyR),
  ZoomAction.auto: ZoomKey.of(LogicalKeyboardKey.keyA),
  ZoomAction.cover: ZoomKey.of(LogicalKeyboardKey.keyX),
  ZoomAction.wide32: ZoomKey.of(LogicalKeyboardKey.keyS),
  ZoomAction.wide21: ZoomKey.of(LogicalKeyboardKey.keyW),
  ZoomAction.zoomIn: ZoomKey.of(LogicalKeyboardKey.keyZ),
  ZoomAction.zoomOut: ZoomKey.of(LogicalKeyboardKey.keyZ, shift: true),
};

/// A ratio the user added: [width] by [height], with a key if they gave it one.
@immutable
class CustomRatio {
  const CustomRatio({required this.id, required this.name, required this.width, required this.height, this.key});

  final String id;
  final String name;
  final double width;
  final double height;
  final ZoomKey? key;

  ZoomMode get mode => ZoomMode.ratioOf(width / height);

  /// "2.39:1".
  String get ratioText => '${_number(width)}:${_number(height)}';

  static String _number(double v) => v == v.roundToDouble() ? '${v.round()}' : '$v';

  CustomRatio withKey(ZoomKey? key) => CustomRatio(id: id, name: name, width: width, height: height, key: key);

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'width': width, 'height': height, 'key': key?.toJson()};

  static CustomRatio? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], name = json['name'], width = json['width'], height = json['height'];
    if (id is! String || name is! String || width is! num || height is! num || width <= 0 || height <= 0) return null;
    return CustomRatio(id: id, name: name, width: width.toDouble(), height: height.toDouble(), key: ZoomKey.fromJson(json['key']));
  }
}

/// The scan frequencies offered, in seconds.
const List<double> kScanIntervals = [0.5, 1, 2, 3, 5, 10, 15, 30, 60];

const int kMinBlackThreshold = 4;
const int kMaxBlackThreshold = 64;

@immutable
class ZoomSettings {
  ZoomSettings({
    this.enabled = true,
    this.autoDetect = false,
    this.scanSeconds = 1,
    this.blackThreshold = kDefaultBlackThreshold,
    this.keysEnabled = true,
    Map<ZoomAction, ZoomKey?>? keys,
    this.ratios = const [],
  }) : keys = Map.unmodifiable(keys ?? defaultZoomKeys);

  /// The master switch.
  final bool enabled;

  /// Whether a new video starts in *Auto*.
  final bool autoDetect;
  final double scanSeconds;
  final int blackThreshold;
  final bool keysEnabled;

  /// The key of each action; null or absent for one with none.
  final Map<ZoomAction, ZoomKey?> keys;
  final List<CustomRatio> ratios;

  Duration get scanInterval => Duration(milliseconds: (scanSeconds * 1000).round());

  /// What a new video starts in.
  ZoomMode get defaultMode => enabled && autoDetect ? ZoomMode.auto : ZoomMode.original;

  ZoomSettings copyWith({
    bool? enabled,
    bool? autoDetect,
    double? scanSeconds,
    int? blackThreshold,
    bool? keysEnabled,
    Map<ZoomAction, ZoomKey?>? keys,
    List<CustomRatio>? ratios,
  }) => ZoomSettings(
        enabled: enabled ?? this.enabled,
        autoDetect: autoDetect ?? this.autoDetect,
        scanSeconds: scanSeconds ?? this.scanSeconds,
        blackThreshold: blackThreshold ?? this.blackThreshold,
        keysEnabled: keysEnabled ?? this.keysEnabled,
        keys: keys ?? this.keys,
        ratios: ratios ?? this.ratios,
      );

  String encode() => jsonEncode({
        'enabled': enabled,
        'autoDetect': autoDetect,
        'scanSeconds': scanSeconds,
        'blackThreshold': blackThreshold,
        'keysEnabled': keysEnabled,
        'keys': {for (final action in ZoomAction.values) action.name: keys[action]?.toJson()},
        'ratios': [for (final ratio in ratios) ratio.toJson()],
      });

  /// Anything unreadable is the default for that field.
  static ZoomSettings decode(String? text) {
    final defaults = ZoomSettings();
    if (text == null) return defaults;
    try {
      final json = jsonDecode(text) as Map<String, dynamic>;
      final keys = json['keys'];
      final ratios = json['ratios'];
      return ZoomSettings(
        enabled: json['enabled'] as bool? ?? defaults.enabled,
        autoDetect: json['autoDetect'] as bool? ?? defaults.autoDetect,
        scanSeconds: ((json['scanSeconds'] as num?)?.toDouble() ?? defaults.scanSeconds).clamp(0.5, 60).toDouble(),
        blackThreshold: ((json['blackThreshold'] as num?)?.toInt() ?? defaults.blackThreshold)
            .clamp(kMinBlackThreshold, kMaxBlackThreshold),
        keysEnabled: json['keysEnabled'] as bool? ?? defaults.keysEnabled,
        keys: {
          for (final action in ZoomAction.values)
            action: keys is Map && keys.containsKey(action.name) ? ZoomKey.fromJson(keys[action.name]) : defaultZoomKeys[action],
        },
        ratios: [if (ratios is List) for (final entry in ratios) ?CustomRatio.fromJson(entry)],
      );
    } catch (_) {
      return defaults;
    }
  }
}

/// What the player already does with [key], or null when it is free. Read from the player's own
/// table, so a key it gains later is refused without being listed here.
String? playerKeyUse(ZoomKey key) {
  final logical = key.key;
  if (logical == LogicalKeyboardKey.tab || logical == LogicalKeyboardKey.enter || logical == LogicalKeyboardKey.numpadEnter) {
    return 'keyboard navigation';
  }
  if (logical == LogicalKeyboardKey.f6) return 'moving to the miniplayer';
  final shortcut = playerShortcutFor(logical, shift: key.shift);
  if (shortcut == null) return null;
  return switch (shortcut.action) {
    PlayerAction.playPause => 'play and pause',
    PlayerAction.seekBackward => 'seeking back',
    PlayerAction.seekForward => 'seeking forward',
    PlayerAction.volumeUp => 'volume up',
    PlayerAction.volumeDown => 'volume down',
    PlayerAction.mute => 'mute',
    PlayerAction.fullscreen => 'fullscreen',
    PlayerAction.theatre => 'theatre mode',
    PlayerAction.escape => 'closing and leaving',
    PlayerAction.seekToDecile => 'jumping through the video',
    PlayerAction.frameBackward => 'stepping a frame back',
    PlayerAction.frameForward => 'stepping a frame forward',
    PlayerAction.previous => 'the previous video',
    PlayerAction.next => 'the next video',
    PlayerAction.miniPlayer => 'the miniplayer',
    PlayerAction.captions => 'captions',
  };
}

/// Why [key] cannot be given to [action] or to the custom ratio [ratioId], as a sentence, or null
/// when it can.
String? zoomKeyRefusal(ZoomSettings settings, ZoomKey key, {ZoomAction? action, String? ratioId}) {
  final player = playerKeyUse(key);
  if (player != null) return '${key.label} is already used by $player.';
  for (final other in ZoomAction.values) {
    if (other != action && settings.keys[other] == key) {
      return '${key.label} is already used by the zoom mode ${zoomActionLabel[other]}.';
    }
  }
  for (final ratio in settings.ratios) {
    if (ratio.id != ratioId && ratio.key == key) return '${key.label} is already used by the ratio ${ratio.name}.';
  }
  return null;
}

class ZoomSettingsController extends Notifier<ZoomSettings> {
  ZoomSettingsController({ZoomSettings? initial}) : initial = initial ?? ZoomSettings();

  final ZoomSettings initial;

  @override
  ZoomSettings build() => initial;

  Future<void> set(ZoomSettings next) async {
    state = next;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(zoomSettingsKey, next.encode());
    } catch (_) {
      // A preference that did not stick still applied for this run.
    }
  }
}

final zoomSettingsProvider = NotifierProvider<ZoomSettingsController, ZoomSettings>(ZoomSettingsController.new);

/// The stored value, for seeding [zoomSettingsProvider] before `runApp`.
Future<ZoomSettings> readZoomSettings() async {
  final prefs = await SharedPreferences.getInstance();
  return ZoomSettings.decode(prefs.getString(zoomSettingsKey));
}

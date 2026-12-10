/// How far one mouse-wheel notch scrolls, app-wide (Settings › General › Scrolling).
///
/// Every smooth scrollable is a `silky_scroll` one, which multiplies a wheel tick's delta
/// by its own `scrollSpeed` (1 everywhere in Rill) and by
/// `SilkyScrollGlobalManager.wheelStepScale`, which this sets. A trackpad or touch moves
/// with the finger and is not affected. `architecture.md` §2.8.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silky_scroll/silky_scroll.dart' show SilkyScrollGlobalManager;

/// What one notch delivers on Windows before any scaling — measured 2026-12-10, a wheel
/// tick arrives as a `PointerScrollEvent` of exactly 100 logical px.
const int kWheelNotchPx = 100;

const int kScrollStepMinPx = 50;
const int kScrollStepMaxPx = 300;
const int kScrollStepDefaultPx = 150;
/// What an arrow key moves the slider by.
const int kScrollStepIncrementPx = 25;

/// Where a click or drag on the slider lands; the text box takes any whole number.
const int kScrollStepSnapPx = 5;

const String _prefsKey = 'scroll_step_px';

int _clamped(int px) => px.clamp(kScrollStepMinPx, kScrollStepMaxPx);

void _apply(int px) => SilkyScrollGlobalManager.instance.wheelStepScale = px / kWheelNotchPx;

/// The stored step, applied to the scrollables before the first frame. Read in `main`, like
/// the other settings, so the first scroll of a run already uses it.
Future<int> readScrollStep() async {
  final prefs = await SharedPreferences.getInstance();
  final px = _clamped(prefs.getInt(_prefsKey) ?? kScrollStepDefaultPx);
  _apply(px);
  return px;
}

class ScrollStepController extends Notifier<int> {
  ScrollStepController({this.initial = kScrollStepDefaultPx});

  final int initial;

  @override
  int build() {
    _apply(initial);
    return initial;
  }

  Future<void> set(int px) async {
    final value = _clamped(px);
    if (value == state) return;
    state = value;
    _apply(value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_prefsKey, value);
  }
}

final scrollStepProvider = NotifierProvider<ScrollStepController, int>(ScrollStepController.new);

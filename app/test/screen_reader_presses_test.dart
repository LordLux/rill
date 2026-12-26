/// What a screen reader reads can be pressed with it, also where the mouse has nothing to press (`architecture.md` F74).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/theme/app_theme.dart';
import 'package:rill/ui/audio_mode_controller.dart';
import 'package:rill/ui/focus_surface.dart';
import 'package:rill/ui/pages/watch.dart' show LinkifiedText;
import 'package:rill/ui/playback_controller.dart';
import 'package:rill/ui/player/controls.dart';
import 'package:rill/ui/player/settings_menu.dart';
import 'package:rill/ui/widgets/media_tile.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_engine.dart';
import 'windows_reader.dart';

void main() {
  group('the control bar while it is hidden', () {
    late FakeEngine engine;
    late ProviderContainer container;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      engine = FakeEngine();
      container = ProviderContainer(overrides: [playbackEngineProvider.overrideWithValue(engine)]);
      container.read(playbackProvider);
    });
    tearDown(() => container.dispose());

    double opacity(WidgetTester tester) => tester.widget<AnimatedOpacity>(find.byKey(playerControlsBarKey)).opacity;

    Future<void> playUntilHidden(WidgetTester tester) async {
      engine.setPlaying(true);
      await tester.pump();
      await tester.pump(autoHideDelay);
      await tester.pumpAndSettle();
      expect(opacity(tester), 0, reason: 'hidden');
    }

    for (final (layout, size, aspect, audio) in [
      ('normal', const Size(1000, 560), null, false),
      ('audio only', const Size(1000, 560), null, true),
      ('portrait', const Size(400, 700), 0.5625, false),
    ]) {
      testWidgets('$layout: a screen reader can press what is in it, and that shows it', (tester) async {
        final semantics = tester.ensureSemantics();
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        container.read(audioModeProvider.notifier).setMode(audio);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildRillTheme(const Color(0xFF7C4DFF)),
              home: Scaffold(body: SizedBox.expand(child: PlayerControls(engine: engine, actualAspectRatio: aspect))),
            ),
          ),
        );
        await playUntilHidden(tester);
        await expectLater(tester, meetsGuideline(foundOnWindowsGuideline));

        // Not the mouse, for which the bar is not there: this lands on the picture, and pauses.
        final speaker = tester.getCenter(find.byKey(playerMuteKey));
        await tester.tapAt(speaker);
        await tester.pump(doubleClickWindow);
        expect((engine.volume, engine.playing), (100, false));

        await playUntilHidden(tester);
        pressOnWindows(tester, 'Mute');
        await tester.pump();
        expect((engine.volume, engine.playing), (0, true));
        expect(opacity(tester), 1, reason: 'and the bar is back');

        await playUntilHidden(tester);
        pressOnWindows(tester, 'Pause');
        await tester.pump();
        expect(engine.playing, isFalse);
        expect(opacity(tester), 1);

        await playUntilHidden(tester);
        pressOnWindows(tester, 'Settings');
        await tester.pumpAndSettle();
        expect(container.read(playerMenuProvider).open, isTrue);
        expect(opacity(tester), 1);
        semantics.dispose();
      });
    }
  });

  testWidgets('a link inside a text opens from its Tab stop too', (tester) async {
    final semantics = tester.ensureSemantics();
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LinkifiedText(
            text: 'See https://example.test/page or ask me@example.test',
            baseStyle: const TextStyle(fontSize: 13),
            linkStyle: const TextStyle(fontSize: 13),
            onLinkTap: opened.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle(); // the stops are laid over the links once these have a place
    await expectLater(tester, meetsGuideline(foundOnWindowsGuideline));
    pressOnWindows(tester, 'Email me@example.test');
    expect(opened, ['mailto:me@example.test']);
    semantics.dispose();
  });

  testWidgets('what opens nothing is no button', (tester) async {
    final semantics = tester.ensureSemantics();
    Widget both(VoidCallback? onTap) => ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              KeyboardTap(label: 'Post by Ada, Hello', onTap: onTap, child: const SizedBox(width: 100, height: 40)),
              SizedBox(
                width: 340,
                child: MediaTile(
                  spec: const TileSpec(
                    title: 'A video',
                    thumbnailUrl: '',
                    isStackedCards: false,
                    durationTone: DurationBadgeTone.normal,
                    badges: [],
                    canWatchLater: false,
                    canAddToQueue: false,
                    primaryLine: 'Channel',
                  ),
                  onTap: onTap,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpWidget(both(() {}));
    expect(controlsOnWindows(tester), ['Post by Ada, Hello (button)', 'Video, A video, Channel (button)', 'More actions, unavailable (button)']);
    await tester.pumpWidget(both(null));
    await tester.pump();
    expect(controlsOnWindows(tester), ['More actions, unavailable (button)']);
    expect(foundOnWindows(tester).map(nameOnWindows), containsAll(['Post by Ada, Hello', 'Video, A video, Channel']), reason: 'they are still read');
    semantics.dispose();
  });
}

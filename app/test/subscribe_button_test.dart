/// `SubscribeButton` (Task 22) — the shared pill every subscribe affordance
/// in the app now uses. Everything here exercises pure UI state (the
/// unsubscribed/subscribed pill swap, the notification-level dropdown, the
/// unsubscribe action); none of it depends on a real RPC existing yet, which
/// is the point — these keep passing unchanged once `onSubscribe` (and,
/// eventually, real unsubscribe/notification endpoints) stop being stubs.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:rill/ui/auth_controller.dart';

import 'package:rill/theme/accent.dart';
import 'package:rill/theme/app_theme.dart';
import 'package:rill/ui/widgets/subscribe_button.dart';

import 'windows_reader.dart';

/// An [AuthController] parked in one state. The button gates itself on auth
/// now — subscribing needs an account — so a harness has to say who is watching
/// or every pill here would render disabled.
class _FixedAuth extends AuthController {
  _FixedAuth(this.initial);

  final AuthState initial;

  @override
  AuthState build() => initial;
}

Widget _harness(Widget child, {AuthStatus auth = AuthStatus.authenticated}) => ProviderScope(
  overrides: [authProvider.overrideWith(() => _FixedAuth(AuthState(status: auth)))],
  child: MaterialApp(
    theme: buildRillTheme(kDefaultAccent),
    home: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  testWidgets('unsubscribed renders a "Subscribe" pill with no dropdown affordance', (tester) async {
    await tester.pumpWidget(_harness(const SubscribeButton(channelId: 'chan_1')));
    await tester.pump();

    expect(find.text('Subscribe'), findsOneWidget);
    expect(find.text('Subscribed'), findsNothing);
    expect(find.byIcon(Icons.keyboard_arrow_down), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping Subscribe with no onSubscribe hook still flips to the subscribed pill', (tester) async {
    await tester.pumpWidget(_harness(const SubscribeButton(channelId: 'chan_2')));
    await tester.pump();

    await tester.tap(find.text('Subscribe'));
    await tester.pump();

    expect(find.text('Subscribe'), findsNothing);
    expect(find.text('Subscribed'), findsOneWidget);
    expect(find.byIcon(Icons.keyboard_arrow_down), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a channelId of null renders a disabled Subscribe pill', (tester) async {
    await tester.pumpWidget(_harness(const SubscribeButton(channelId: null)));
    await tester.pump();

    final button = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(button.onPressed, isNull);
  });

  testWidgets('onSubscribe returning false leaves the button unsubscribed', (tester) async {
    await tester.pumpWidget(
      _harness(
        SubscribeButton(
          channelId: 'chan_3',
          onSubscribe: (_) async => false,
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Subscribe'));
    await tester.pump();

    expect(find.text('Subscribe'), findsOneWidget);
    expect(find.text('Subscribed'), findsNothing);
  });

  testWidgets('onSubscribe returning true commits the subscribe and is called with the channel id', (tester) async {
    String? seenChannelId;
    await tester.pumpWidget(
      _harness(
        SubscribeButton(
          channelId: 'chan_4',
          onSubscribe: (id) async {
            seenChannelId = id;
            return true;
          },
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Subscribe'));
    await tester.pump();

    expect(seenChannelId, 'chan_4');
    expect(find.text('Subscribed'), findsOneWidget);
  });

  testWidgets('the subscribed pill opens a dropdown with all three notification levels and Unsubscribe', (tester) async {
    await tester.pumpWidget(_harness(const SubscribeButton(channelId: 'chan_5', initiallySubscribed: true)));
    await tester.pump();

    await tester.tap(find.text('Subscribed'));
    await tester.pumpAndSettle();

    expect(find.text('All'), findsOneWidget);
    expect(find.text('Personalized'), findsOneWidget);
    expect(find.text('None'), findsOneWidget);
    expect(find.text('Unsubscribe'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a screen reader on Windows gets its entries as buttons, and which level is set', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_harness(const SubscribeButton(channelId: 'chan_reader', initiallySubscribed: true)));
    await tester.pump();
    await tester.tap(find.text('Subscribed'));
    await tester.pumpAndSettle();
    expect(controlsOnWindows(tester), ['All (button)', 'Personalized (button, selected)', 'None (button)', 'Unsubscribe (button)', 'Subscribed (button)']);
    semantics.dispose();
  });

  testWidgets('it has a name while it is working too', (tester) async {
    final semantics = tester.ensureSemantics();
    final answer = Completer<bool>();
    await tester.pumpWidget(_harness(SubscribeButton(channelId: 'chan_busy', onSubscribe: (_) => answer.future)));
    await tester.pump();
    await tester.tap(find.text('Subscribe'));
    await tester.pump();
    expect(controlsOnWindows(tester), ['Subscribing, unavailable (button)']);
    answer.complete(true);
    await tester.pumpAndSettle();
    expect(controlsOnWindows(tester), ['Subscribed (button)']);
    semantics.dispose();
  });

  testWidgets('picking a notification level updates the pill icon and calls the hook', (tester) async {
    String? seenChannelId;
    SubscriptionNotificationLevel? seenLevel;
    await tester.pumpWidget(
      _harness(
        SubscribeButton(
          channelId: 'chan_6',
          initiallySubscribed: true,
          onNotificationLevelChanged: (id, level) {
            seenChannelId = id;
            seenLevel = level;
          },
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Subscribed'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('None'));
    await tester.pumpAndSettle();

    expect(seenChannelId, 'chan_6');
    expect(seenLevel, SubscriptionNotificationLevel.none);
    expect(find.byIcon(SubscriptionNotificationLevel.none.icon), findsOneWidget);
  });

  testWidgets('Unsubscribe from the dropdown reverts to the Subscribe pill and calls the hook', (tester) async {
    String? seenChannelId;
    await tester.pumpWidget(
      _harness(
        SubscribeButton(
          channelId: 'chan_7',
          initiallySubscribed: true,
          onUnsubscribe: (id) async {
            seenChannelId = id;
            return true;
          },
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Subscribed'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unsubscribe'));
    await tester.pumpAndSettle();

    expect(seenChannelId, 'chan_7');
    expect(find.text('Subscribe'), findsOneWidget);
    expect(find.text('Subscribed'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('onUnsubscribe returning false reverts to the Subscribed pill', (tester) async {
    // Mutation guard: a widget that always shows "Subscribe" after the click
    // would also pass the test above — this is the case that only fails if
    // the revert is missing.
    await tester.pumpWidget(
      _harness(
        SubscribeButton(
          channelId: 'chan_8',
          initiallySubscribed: true,
          onUnsubscribe: (_) async => false,
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Subscribed'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unsubscribe'));
    await tester.pumpAndSettle();

    expect(find.text('Subscribed'), findsOneWidget);
    expect(find.text('Subscribe'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('with no onUnsubscribe hook, unsubscribing still flips the pill', (tester) async {
    await tester.pumpWidget(_harness(const SubscribeButton(channelId: 'chan_9', initiallySubscribed: true)));
    await tester.pump();

    await tester.tap(find.text('Subscribed'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unsubscribe'));
    await tester.pumpAndSettle();

    expect(find.text('Subscribe'), findsOneWidget);
    expect(find.text('Subscribed'), findsNothing);
  });

  group('an account is required, and the pill says which kind of "no"', () {
    // It used to be pressable signed out: the call came back AUTH_REQUIRED and
    // the pill reverted under a toast. The two blocked states need different
    // actions from the viewer, so they are not folded into one sentence —
    // a degraded session looks signed in everywhere else (hard invariant 5).
    testWidgets('signed out, the pill is disabled and says to sign in', (tester) async {
      await tester.pumpWidget(
        _harness(const SubscribeButton(channelId: 'chan_1'), auth: AuthStatus.anonymous),
      );

      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
      final tips = tester.widgetList<Tooltip>(find.byType(Tooltip)).map((t) => t.message);
      expect(tips, contains('Sign in to subscribe'));
    });

    testWidgets('degraded, it says the session expired instead', (tester) async {
      await tester.pumpWidget(
        _harness(const SubscribeButton(channelId: 'chan_1'), auth: AuthStatus.degraded),
      );

      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
      final tips = tester.widgetList<Tooltip>(find.byType(Tooltip)).map((t) => t.message);
      expect(tips, contains('Your session expired. Sign in again to subscribe'));
    });

    testWidgets('degraded and subscribed: the menu cannot be opened (Task 31 §2)', (tester) async {
      // Mutation: drop the `blocked` check from the subscribed branch and the
      // pill opens the all / personalised / none / unsubscribe menu on a session
      // YouTube no longer honours.
      await tester.pumpWidget(
        _harness(
          const SubscribeButton(channelId: 'chan_1', initiallySubscribed: true),
          auth: AuthStatus.degraded,
        ),
      );

      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
      await tester.tap(find.text('Subscribed'), warnIfMissed: false);
      await tester.pumpAndSettle();

      expect(find.text('Unsubscribe'), findsNothing);
      expect(find.text('Personalized'), findsNothing);
      final tips = tester.widgetList<Tooltip>(find.byType(Tooltip)).map((t) => t.message);
      expect(tips, contains('Your session expired. Sign in again to subscribe'));
    });

    testWidgets('signed out and subscribed is greyed, like the Subscribe pill', (tester) async {
      await tester.pumpWidget(
        _harness(
          const SubscribeButton(channelId: 'chan_1', initiallySubscribed: true),
          auth: AuthStatus.anonymous,
        ),
      );

      final button = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(button.style!.backgroundColor!.resolve({WidgetState.disabled})!.a, closeTo(0.38, 0.01));
      expect(button.style!.foregroundColor!.resolve({WidgetState.disabled})!.a, closeTo(0.38, 0.01));
    });

    testWidgets('a menu already open when the session goes away is closed', (tester) async {
      final container = ProviderContainer(
        overrides: [authProvider.overrideWith(() => _FixedAuth(const AuthState(status: AuthStatus.authenticated)))],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildRillTheme(kDefaultAccent),
            home: const Scaffold(
              body: Center(child: SubscribeButton(channelId: 'chan_1', initiallySubscribed: true)),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Subscribed'));
      await tester.pumpAndSettle();
      expect(find.text('Unsubscribe'), findsOneWidget);

      container.read(authProvider.notifier).adoptVerifiedState('degraded');
      await tester.pumpAndSettle();

      expect(find.text('Unsubscribe'), findsNothing);
    });

    testWidgets('authenticated, it is live and carries no blocker tooltip', (tester) async {
      await tester.pumpWidget(_harness(const SubscribeButton(channelId: 'chan_1')));

      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);
      final tips = tester.widgetList<Tooltip>(find.byType(Tooltip)).map((t) => t.message).toList();
      expect(tips.where((t) => t?.contains('Sign in') ?? false), isEmpty);
    });
  });

}

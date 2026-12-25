/// The title bar's buttons as a screen reader on Windows gets them (`windows_reader.dart`, F73).
///
/// They had a tooltip and no name, and Windows left them out: Tab onto the menu, back or account button said nothing,
/// and nobody could find them otherwise. Flutter's own check of labels had passed all along.
library;

import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/theme/accent.dart';
import 'package:rill/theme/app_theme.dart';
import 'package:rill/ui/auth_controller.dart';
import 'package:rill/ui/page_wrapper.dart';
import 'package:rill/ui/player_shell.dart' show currentRouteProvider;
import 'package:rill/ui/widgets/titlebar_button.dart';

import 'windows_reader.dart';

const _notifications = 'Notifications — not available yet';

/// An [AuthController] parked in one state.
class _FixedAuth extends AuthController {
  _FixedAuth(this.initial);

  final AuthState initial;

  @override
  AuthState build() => initial;
}

/// A page with its title bar: Home, or another one, which has a back arrow.
Future<void> pumpPage(WidgetTester tester, {bool home = false, AuthState auth = const AuthState(status: AuthStatus.anonymous)}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [authProvider.overrideWith(() => _FixedAuth(auth))],
      child: MaterialApp(
        theme: buildRillTheme(kDefaultAccent),
        home: const PageWrapper(title: Text('Rill'), body: SizedBox.shrink()),
      ),
    ),
  );
  if (!home) ProviderScope.containerOf(tester.element(find.byType(PageWrapper))).read(currentRouteProvider.notifier).set('/another');
  // Not `pumpAndSettle`: a spinner never settles. The arrow comes in over 220 ms.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// The buttons that can be found, by name, in reading order. Nothing else on this page is marked as one.
Map<String, SemanticsFlags> buttons(WidgetTester tester) => {
  for (final node in foundOnWindows(tester))
    if (node.getSemanticsData().flagsCollection.isButton) nameOnWindows(node): node.getSemanticsData().flagsCollection,
};

void main() {
  testWidgets('each is there, and says its name once', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpPage(tester);
    expect(buttons(tester).keys, ['Toggle menu', 'Back', _notifications, 'Log in']);
    await expectLater(tester, meetsGuideline(foundOnWindowsGuideline));
    semantics.dispose();
  });

  testWidgets('on Home the back arrow is not there to be found', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpPage(tester, home: true);
    expect(buttons(tester).keys, ['Toggle menu', _notifications, 'Log in']);
    semantics.dispose();
  });

  testWidgets('Tab puts the focus on the one that has the name', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpPage(tester);
    List<String> focused() => [
      for (final node in foundOnWindows(tester))
        if (node.getSemanticsData().flagsCollection.isFocused == Tristate.isTrue) nameOnWindows(node),
    ];
    for (final name in ['Toggle menu', 'Back']) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(focused(), [name]);
    }
    semantics.dispose();
  });

  testWidgets('only Notifications is disabled', (tester) async {
    // Flutter does not pass this on to Windows (F73). There the words "not available yet" say it.
    final semantics = tester.ensureSemantics();
    await pumpPage(tester);
    expect(buttons(tester).map((name, flags) => MapEntry(name, flags.isEnabled)), {
      'Toggle menu': Tristate.isTrue,
      'Back': Tristate.isTrue,
      _notifications: Tristate.isFalse,
      'Log in': Tristate.isTrue,
    });
    semantics.dispose();
  });

  testWidgets('what stands beside a button does not get into its name', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildRillTheme(kDefaultAccent),
          // One item for a screen reader, as a row in a list is.
          home: Semantics(
            container: true,
            child: Row(
              children: [
                TitleBarIconButton(icon: Icons.arrow_back, tooltip: 'Back', onTap: () {}, scheme: const ColorScheme.dark()),
                const Text('Rill'),
              ],
            ),
          ),
        ),
      ),
    );
    expect(buttons(tester).keys, ['Back']);
    semantics.dispose();
  });

  testWidgets('the account button says who is signed in', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpPage(tester, auth: const AuthState(status: AuthStatus.authenticated, accountName: 'Ada Lovelace', accountHandle: '@ada'));
    expect(buttons(tester).keys.last, 'Ada Lovelace');
    semantics.dispose();
  });

  testWidgets('and stays there, disabled, while a sign-in is under way', (tester) async {
    // A spinner stands in for the picture then, and there is no tooltip.
    final semantics = tester.ensureSemantics();
    await pumpPage(tester, auth: const AuthState(status: AuthStatus.anonymous, isBusy: true));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(buttons(tester).entries.last.key, 'Log in');
    expect(buttons(tester).entries.last.value.isEnabled, Tristate.isFalse);
    semantics.dispose();
  });
}

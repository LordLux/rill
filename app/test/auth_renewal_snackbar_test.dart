import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/main.dart' show handleAuthRenewalSnackBar;
import 'package:rill/ui/auth_controller.dart';

void main() {
  testWidgets('shows refreshing, refreshed, and expired snackbars on renewal transitions', (tester) async {
    final messengerKey = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: messengerKey,
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );

    const signedIn = AuthState(status: AuthStatus.authenticated);
    const renewing = AuthState(status: AuthStatus.authenticated, isRenewing: true);
    const degraded = AuthState(status: AuthStatus.degraded);
    const signedOut = AuthState(status: AuthStatus.anonymous);

    // Entering reactive renewal shows the waiting snackbar.
    handleAuthRenewalSnackBar(messengerKey.currentState, signedIn, renewing);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Refreshing your YouTube session — give it a few seconds...'), findsOneWidget);

    // Completing renewal while authenticated replaces it with confirmation.
    handleAuthRenewalSnackBar(messengerKey.currentState, renewing, signedIn);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('YouTube session refreshed'), findsOneWidget);

    // Failed renewal shows the expired-session prompt.
    handleAuthRenewalSnackBar(messengerKey.currentState, signedIn, renewing);
    await tester.pump(const Duration(milliseconds: 300));
    handleAuthRenewalSnackBar(messengerKey.currentState, renewing, degraded);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Your YouTube session expired — sign in again'), findsOneWidget);

    // Signing out mid-renewal dismisses the waiting snackbar without another toast.
    handleAuthRenewalSnackBar(messengerKey.currentState, signedIn, renewing);
    await tester.pump(const Duration(milliseconds: 300));
    handleAuthRenewalSnackBar(messengerKey.currentState, renewing, signedOut);
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });
}

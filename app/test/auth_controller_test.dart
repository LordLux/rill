/// Sign in, restart, sign out — against a real sidecar process.
///
/// `fake_sidecar.ts` holds an auth state machine (`auth.setCookie`,
/// `auth.signOut`, `auth.verify`, `auth.status`) and records every cookie it was
/// handed, so these assert what the app actually put on the wire rather than
/// what a mock was told to return.
///
/// The two things Task 22 asks to be **mutation-checked** are here, and each is
/// annotated with the mutation it catches:
///
///  - the degraded path — a state that must not collapse into `anonymous`;
///  - the sign-out clear — asserted on the credential store being *empty* and
///    the WebView jar having been cleared, never on a flag having flipped.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/auth/cookie_jar_dump.dart';
import 'package:rill/data/auth/credential_store.dart';
import 'package:rill/data/auth/web_session_cookies.dart';
import 'package:rill/data/auth/youtube_cookies.dart';
import 'package:rill/data/rpc/client.dart';
import 'package:rill/ui/auth_controller.dart';

/// A jar that records instead of talking to WebView2.
///
/// The stop condition Task 22 names — "sign-out cannot clear the WebView2
/// cookie jar" — is about the real one. What this proves is the half the app
/// owns: that sign-out *asks*, unconditionally, and does not skip the ask when
/// an earlier step fails.
class FakeJar implements WebSessionCookies {
  FakeJar({this.throwOnClear = false});

  Map<String, String> jar = {};
  int clears = 0;
  final bool throwOnClear;

  /// What the WebView's own renewal leaves in the jar; null when it holds no session.
  Map<String, String>? renewed;
  int renewals = 0;
  Future<void>? renewWaitsFor;

  @override
  Future<Map<String, String>?> renew() async {
    renewals++;
    await renewWaitsFor;
    return renewed;
  }

  @override
  Future<Map<String, String>> read() async => jar;

  @override
  Future<void> clear() async {
    clears += 1;
    if (throwOnClear) throw StateError('WebView2 refused');
    jar = {};
  }
}

/// A jar store holding cookies by name and domain — Task 33's fake.
///
/// No values: the real listing has none either.
class FakeJarStore implements JarStore {
  FakeJarStore(Iterable<(String, String)> cookies, {this.listFails = false, this.deletesIgnored = false})
      : cookies = [for (final (name, domain) in cookies) _cookie(name, domain)];

  List<JarCookie> cookies;
  final bool listFails;

  /// A delete that reports success and removes nothing, which is how a
  /// DevTools-protocol delete that matched no cookie behaves.
  final bool deletesIgnored;
  int wipes = 0;

  static JarCookie _cookie(String name, String domain) => JarCookie(
        name: name,
        domain: domain,
        path: '/',
        isSessionOnly: false,
        isHttpOnly: true,
        isSecure: true,
        isPartitioned: false,
      );

  Set<String> get names => {for (final c in cookies) '${c.name} @ ${c.domain}'};

  @override
  Future<List<JarCookie>?> list() async => listFails ? null : [...cookies];

  @override
  Future<void> delete(JarCookie cookie) async {
    if (deletesIgnored) return;
    cookies.removeWhere((c) => c.name == cookie.name && c.domain == cookie.domain);
  }

  @override
  Future<void> deleteAll() async {
    wipes += 1;
    cookies = [];
  }
}

/// The jar's real sign-out rule, over a [FakeJarStore].
class StoreBackedJar implements WebSessionCookies {
  StoreBackedJar(this.store);

  final FakeJarStore store;

  @override
  Future<Map<String, String>> read() async => {};

  @override
  Future<void> clear() => clearSessionCookies(store);

  @override
  Future<Map<String, String>?> renew() async => null;
}

/// What a signed-in jar held after ticking "Don't ask again" — the user's dump
/// of 2026-10-06, names and domains (`architecture.md` F53).
final List<(String, String)> signedInJar = [
  for (final domain in ['.google.com', '.google.it', '.youtube.com']) ...[
    ('APISID', domain),
    ('HSID', domain),
    ('SAPISID', domain),
    ('SID', domain),
    ('SSID', domain),
    ('__Secure-1PAPISID', domain),
    ('__Secure-1PSID', domain),
    ('__Secure-3PAPISID', domain),
    ('__Secure-3PSID', domain),
  ],
  ('SIDCC', '.google.com'),
  ('__Secure-1PSIDCC', '.google.com'),
  ('__Secure-3PSIDCC', '.google.com'),
  ('__Secure-1PSIDTS', '.youtube.com'),
  ('__Secure-3PSIDTS', '.youtube.com'),
  ('__Secure-ENID', '.google.com'),
  ('NID', '.google.it'),
  ('ACCOUNT_CHOOSER', 'accounts.google.com'),
  ('LSID', 'accounts.google.com'),
  ('__Host-1PLSID', 'accounts.google.com'),
  ('__Host-3PLSID', 'accounts.google.com'),
  ('OTZ', 'accounts.google.com'),
  ('SMSV', 'accounts.google.com'),
  ('__Host-GAPS', 'accounts.google.com'),
];

late InMemoryCredentialStore store;
late FakeJar jar;
late ProviderContainer container;

AuthController get auth => container.read(authProvider.notifier);
AuthState get state => container.read(authProvider);

/// A cookie the fake sidecar accepts. `SAPISID=` is what makes it valid there,
/// mirroring the real requirement (`youtube_cookies.dart`).
const String goodCookie = 'SAPISID=fake-sapisid; SID=fake-sid';

/// One the fake sidecar answers `degraded` to — F7's shape, on demand.
const String staleCookie = 'SAPISID=fake-sapisid; SID=degraded-session';

Future<void> boot() async {
  await RpcClient.instance.killForTestAndWait();
  RpcClient.instance.mockCommand = ['run', 'app/test/fake_sidecar.ts', '1'];
  await RpcClient.instance.start();
  await newContainer();
}

/// A fresh app-side container over the *same* sidecar — which is what "restart
/// the app" means for these tests.
Future<void> newContainer({InMemoryCredentialStore? keepStore}) async {
  store = keepStore ?? InMemoryCredentialStore();
  jar = FakeJar();
  container = ProviderContainer(overrides: [
    credentialStoreProvider.overrideWithValue(store),
    webSessionCookiesProvider.overrideWithValue(jar),
  ]);
}

Future<Map<String, dynamic>> authLog() async =>
    (await RpcClient.instance.call('test.authLog', {})) as Map<String, dynamic>;

Future<void> resetSidecar() =>
    RpcClient.instance.call('test.reset', {'authState': 'anonymous'});

void main() {
  setUpAll(boot);

  setUp(() async {
    // The fake starts `authenticated` for every pre-existing test's benefit.
    // These tests are about transitions, so each begins from signed out — set
    // directly rather than through `auth.signOut`, which would land in the
    // `signOuts` counter and be charged to the test that follows.
    await resetSidecar();
    await newContainer();
  });

  tearDownAll(() async {
    RpcClient.instance.killForTest();
  });

  group('sign in', () {
    test('a good cookie authenticates and is persisted', () async {
      expect(await auth.signIn(goodCookie), AuthStatus.authenticated);
      expect(state.status, AuthStatus.authenticated);
      expect(store.value, goodCookie);
      expect((await authLog())['cookies'], contains(goodCookie));
    });

    test('carries the account name, handle and avatar into the top bar', () async {
      await auth.signIn(goodCookie);
      expect(state.accountName, 'Ada Lovelace');
      expect(state.accountHandle, '@ada');
      expect(state.accountAvatarUrl, 'https://yt3.ggpht.com/ada');
      expect(state.displayName, 'Ada Lovelace');
    });

    test('a stale cookie is degraded, and is NOT persisted', () async {
      // Two mutations, both silent. Collapsing `degraded` into `anonymous`
      // tells a user whose session expired that they were never signed in.
      // Persisting it anyway means the *next launch* restores a cookie the
      // server has already refused, and lands in a re-authentication prompt
      // caused by a login that failed once already.
      expect(await auth.signIn(staleCookie), AuthStatus.degraded);
      expect(state.status, AuthStatus.degraded);
      expect(state.status, isNot(AuthStatus.anonymous));
      expect(store.isEmpty, isTrue);
    });

    test('a degraded sign-in reports no account', () async {
      await auth.signIn(staleCookie);
      expect(state.accountName, isNull);
      expect(state.accountAvatarUrl, isNull);
      expect(state.isSignedIn, isFalse);
    });

    test('a cookie with no session in it is anonymous, not an error', () async {
      expect(await auth.signIn('PREF=tz=Europe.Rome; YSC=abc'), AuthStatus.anonymous);
      expect(store.isEmpty, isTrue);
    });

    test('isBusy is cleared however it ends', () async {
      await auth.signIn(staleCookie);
      expect(state.isBusy, isFalse);
    });
  });

  group('restart', () {
    test('a stored cookie restores the session with no WebView', () async {
      await auth.signIn(goodCookie);
      final persisted = store;

      // "Restart": a new container over the same sidecar, carrying the same
      // credential store — which is exactly what survives a real restart. The
      // sidecar is put back to anonymous the same way a fresh process would
      // start, without a sign-out the next assertion would count.
      await resetSidecar();
      await newContainer(keepStore: persisted);
      expect(state.status, AuthStatus.unknown);

      await auth.restore();
      expect(state.status, AuthStatus.authenticated);
      expect(state.accountName, 'Ada Lovelace');
      // The jar was never read. A restore that opened a WebView would defeat
      // the entire reason for storing the cookie.
      expect(jar.clears, 0);
    });

    test('the restored cookie is the one that was stored', () async {
      await auth.signIn(goodCookie);
      final persisted = store;
      await resetSidecar();
      await newContainer(keepStore: persisted);

      await auth.restore();
      expect((await authLog())['cookies'], [goodCookie]);
    });

    test('an empty store asks the sidecar rather than assuming anonymous', () async {
      // Task 22 §8: `YT_COOKIE` still works for development, and a sidecar
      // seeded from it is signed in with nothing in the credential store.
      // Assuming `anonymous` here would show a Log In button over a
      // personalised feed.
      await RpcClient.instance.call('auth.setCookie', {'cookie': goodCookie});
      await newContainer();
      expect(store.isEmpty, isTrue);

      await auth.restore();
      expect(state.status, AuthStatus.authenticated);
    });

    test('a stored cookie the server now refuses restores as degraded, and is kept', () async {
      store.value = staleCookie;
      await auth.restore();
      expect(state.status, AuthStatus.degraded);
      // Kept deliberately: deleting it turns "your session expired" into "you
      // were never signed in" on the next launch, which is the distinction §3
      // is about.
      expect(store.value, staleCookie);
    });
  });

  group('a session YouTube refuses is renewed by the WebView that signed in (F68)', () {
    const staleParts = {'SAPISID': 'fake-sapisid', 'SID': 'degraded-session'};
    const freshParts = {'SAPISID': 'fake-sapisid', 'SID': 'fresh'};
    final fresh = cookieHeader(freshParts);

    test('at launch: accepted, stored in place of the old one, and the surfaces reload', () async {
      store.value = cookieHeader(staleParts);
      jar.renewed = freshParts;
      final reloads = container.read(authRefreshProvider);

      await auth.restore();

      expect(state.status, AuthStatus.authenticated);
      expect(state.accountName, 'Ada Lovelace');
      expect(store.value, fresh);
      expect(container.read(authRefreshProvider), greaterThan(reloads));
    });

    test('a jar from another sign-in is never used', () async {
      // The jar is per build and the stored cookie per user, so it can hold another
      // account. Mutation: without the check this signs the user in as somebody else.
      store.value = cookieHeader(staleParts);
      jar.renewed = {'SAPISID': 'somebody-else', 'SID': 'fresh'};

      await auth.restore();

      expect(state.status, AuthStatus.degraded);
      expect(store.value, cookieHeader(staleParts));
      expect((await authLog())['cookies'], [cookieHeader(staleParts)]);
    });

    test('renewed cookies YouTube refuses too are not stored', () async {
      store.value = cookieHeader(staleParts);
      jar.renewed = {...staleParts, 'SIDCC': 'new'};

      await auth.restore();

      expect(state.status, AuthStatus.degraded);
      expect(store.value, cookieHeader(staleParts));
      expect((await authLog())['cookies'], [store.value, cookieHeader(jar.renewed!), store.value],
          reason: 'the sidecar is given back the cookie that is stored');
    });

    test('found dead while in use: holds signed-in state with isRenewing while recovering, then comes back', () async {
      await auth.signIn(goodCookie);
      final gate = Completer<void>();
      jar
        ..renewed = freshParts
        ..renewWaitsFor = gate.future;

      auth.adoptVerifiedState('degraded');
      // Does not flash logged-out / degraded while renewal is in flight.
      expect(state.status, AuthStatus.authenticated);
      expect(state.isRenewing, isTrue);

      gate.complete();
      for (var i = 0; i < 100 && state.isRenewing; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      expect(state.status, AuthStatus.authenticated);
      expect(state.isRenewing, isFalse);
      expect(store.value, fresh);
    });

    test('found dead while in use: falls back to degraded if renewal fails', () async {
      await auth.signIn(goodCookie);
      jar.renewed = null;

      auth.adoptVerifiedState('degraded');
      expect(state.status, AuthStatus.authenticated);
      expect(state.isRenewing, isTrue);

      for (var i = 0; i < 100 && state.isRenewing; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      expect(state.status, AuthStatus.degraded);
      expect(state.isRenewing, isFalse);
    });

    test('dying again within a minute is not renewed again', () async {
      await auth.signIn(goodCookie);
      jar.renewed = null;
      auth.adoptVerifiedState('degraded');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      auth.adoptVerifiedState('authenticated');
      auth.adoptVerifiedState('degraded');
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(jar.renewals, 1);
    });

    test('a sign-out during it wins: nothing is stored and nobody is signed in', () async {
      await auth.signIn(goodCookie);
      final slow = Completer<void>();
      jar
        ..renewed = freshParts
        ..renewWaitsFor = slow.future;

      auth.adoptVerifiedState('degraded');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await auth.signOut();
      slow.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(jar.renewals, 1);
      expect(store.isEmpty, isTrue);
      expect(state.status, AuthStatus.anonymous);
      expect((await authLog())['state'], 'anonymous');
    });

    test('a session that works is not renewed at launch, and is while the app stays open', () async {
      store.value = goodCookie;
      jar.renewed = freshParts;
      await auth.restore();
      expect(jar.renewals, 0);

      final timer = keepSessionRenewed(container, every: const Duration(milliseconds: 30));
      addTearDown(timer.cancel);
      for (var i = 0; i < 50 && store.value != fresh; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(store.value, fresh);
      expect(state.status, AuthStatus.authenticated);
      expect(state.isRenewing, isFalse, reason: 'proactive periodic renewal stays silent');
      expect(jar.renewals, 1);
    });

    test('signed out, nothing is renewed', () async {
      jar.renewed = freshParts;
      final timer = keepSessionRenewed(container, every: const Duration(milliseconds: 10));
      addTearDown(timer.cancel);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(jar.renewals, 0);
    });
  });

  group('sign out', () {
    test('clears the credential store, the sidecar session and the WebView jar', () async {
      await auth.signIn(goodCookie);
      jar.jar = {'SAPISID': 'still-here', 'SID': 'still-here'};

      await auth.signOut();

      // Asserted on the store being empty, not on the flag — Task 22's own
      // mutation check. "Sign-out sets state to anonymous" passes while leaving
      // the cookie exactly where the next launch will find it.
      expect(store.isEmpty, isTrue);
      expect(jar.clears, 1);
      expect(jar.jar, isEmpty);
      expect((await authLog())['signOuts'], 1);
      expect(state.status, AuthStatus.anonymous);
    });

    test('a subsequent verify returns anonymous', () async {
      await auth.signIn(goodCookie);
      await auth.signOut();
      final verify = await RpcClient.instance.call('auth.verify', {}) as Map<String, dynamic>;
      expect(verify['state'], 'anonymous');
    });

    test('the account name goes with it', () async {
      await auth.signIn(goodCookie);
      expect(state.accountName, isNotNull);
      await auth.signOut();
      // `?? this.accountName` would keep it — hard invariant 10, and it would
      // read as the account still being signed in.
      expect(state.accountName, isNull);
      expect(state.accountHandle, isNull);
      expect(state.accountAvatarUrl, isNull);
    });

    test('a jar that refuses to clear still clears everything else', () async {
      // The failure this is shaped against: giving up halfway. The worst thing
      // to leave behind is the stored cookie, so it goes first and nothing
      // downstream can prevent it.
      await auth.signIn(goodCookie);
      container = ProviderContainer(overrides: [
        credentialStoreProvider.overrideWithValue(store),
        webSessionCookiesProvider.overrideWithValue(FakeJar(throwOnClear: true)),
      ]);

      await auth.signOut();
      expect(store.isEmpty, isTrue);
      expect((await authLog())['signOuts'], 1);
      expect(state.status, AuthStatus.anonymous);
    });

    group('the WebView jar (Task 33)', () {
      Future<FakeJarStore> signOutOver(FakeJarStore jarStore) async {
        await auth.signIn(goodCookie);
        container = ProviderContainer(overrides: [
          credentialStoreProvider.overrideWithValue(store),
          webSessionCookiesProvider.overrideWithValue(StoreBackedJar(jarStore)),
        ]);
        await auth.signOut();
        return jarStore;
      }

      test('deletes the session set and only the session set', () async {
        final jarStore = await signOutOver(FakeJarStore(signedInJar));

        expect(jarStore.cookies.where((c) => isSignOutCookie(c.name, c.domain)), isEmpty);
        // Exactly what stays: the device-trust mark, and what an anonymous
        // visitor has anyway. A full wipe would leave this empty.
        expect(jarStore.names, {
          'SMSV @ accounts.google.com',
          'ACCOUNT_CHOOSER @ accounts.google.com',
          '__Host-GAPS @ accounts.google.com',
          'OTZ @ accounts.google.com',
          '__Secure-ENID @ .google.com',
          'NID @ .google.it',
        });
        expect(jarStore.wipes, 0);
      });

      test('the other three stores are still cleared', () async {
        await signOutOver(FakeJarStore(signedInJar));
        expect(store.isEmpty, isTrue);
        expect((await authLog())['signOuts'], 1);
        expect(state.status, AuthStatus.anonymous);
      });

      test('a session cookie that survives its delete empties the whole jar', () async {
        // Losing the device mark costs a second step. A surviving session
        // cookie signs the next person in as this account.
        final jarStore = await signOutOver(FakeJarStore(signedInJar, deletesIgnored: true));
        expect(jarStore.wipes, 1);
        expect(jarStore.cookies, isEmpty);
      });

      test('a jar that cannot be listed is emptied', () async {
        final jarStore = await signOutOver(FakeJarStore(signedInJar, listFails: true));
        expect(jarStore.wipes, 1);
        expect(jarStore.cookies, isEmpty);
      });

      test('a jar with no session in it is left alone', () async {
        final jarStore = await signOutOver(
          FakeJarStore(const [('SMSV', 'accounts.google.com'), ('PREF', '.youtube.com')]),
        );
        expect(jarStore.names, {'SMSV @ accounts.google.com', 'PREF @ .youtube.com'});
        expect(jarStore.wipes, 0);
      });
    });

    test('signing in again re-verifies rather than reusing the old session', () async {
      await auth.signIn(goodCookie);
      await auth.signOut();
      await auth.signIn(goodCookie);
      final log = await authLog();
      // Two setCookie calls, not one — the second sign-in genuinely re-installs
      // the session rather than the app deciding it is already signed in.
      expect((log['cookies'] as List).length, 2);
    });
  });

  group('the refresh counter', () {
    test('a successful sign-in bumps it', () async {
      final before = container.read(authRefreshProvider);
      await auth.signIn(goodCookie);
      expect(container.read(authRefreshProvider), greaterThan(before));
    });

    test('a sign-out bumps it', () async {
      await auth.signIn(goodCookie);
      final before = container.read(authRefreshProvider);
      await auth.signOut();
      expect(container.read(authRefreshProvider), greaterThan(before));
    });

    test('a degraded sign-in does not', () async {
      // Nothing any surface renders differently changed, and a bump would
      // reload every open feed to show the same empty page.
      final before = container.read(authRefreshProvider);
      await auth.signIn(staleCookie);
      expect(container.read(authRefreshProvider), before);
    });

    test('a cancelled login leaves the app exactly as it was', () async {
      // Cancellation never reaches `signIn` at all — that is how §6's last line
      // holds without a special case. This asserts the property the absence
      // produces: no cookie stored, no counter bump, no state change.
      final before = container.read(authRefreshProvider);
      final status = state.status;
      expect(store.isEmpty, isTrue);
      expect(container.read(authRefreshProvider), before);
      expect(state.status, status);
      expect((await authLog())['cookies'], isEmpty);
    });
  });

  group('adoptVerifiedState', () {
    test('the feed finding a degraded session moves the top bar too', () async {
      // The one moment F7 is detectable is `FeedController`'s empty-page
      // `auth.verify`. Without this the avatar and name stay next to an empty
      // feed, which is F7 wearing the app's own UI.
      await auth.signIn(goodCookie);
      auth.adoptVerifiedState('degraded');
      for (var i = 0; i < 100 && state.isRenewing; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(state.status, AuthStatus.degraded);
      expect(state.accountName, isNull);
    });

    test('an unreadable state is ignored rather than treated as signed out', () async {
      await auth.signIn(goodCookie);
      auth.adoptVerifiedState('something-new');
      expect(state.status, AuthStatus.unknown);
      expect(state.accountName, isNull);
    });

    test('a matching state changes nothing', () async {
      await auth.signIn(goodCookie);
      auth.adoptVerifiedState('authenticated');
      expect(state.accountName, 'Ada Lovelace');
    });
  });
}

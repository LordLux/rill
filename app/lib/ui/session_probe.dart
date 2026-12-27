import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/auth/credential_store.dart';
import '../data/auth/web_session_cookies.dart';
import '../data/auth/youtube_cookies.dart';
import '../data/hard_exit.dart';
import '../data/log_capture.dart';
import '../data/rpc/client.dart';
import 'auth_controller.dart';

/// `RILL_SESSION_PROBE=<minutes,…>` — does the WebView's own browser renew the session in its
/// jar, and does YouTube honour the renewed cookies from the sidecar? Then how long a header that
/// is *not* renewed goes on working, asked at each of the given minutes.
///
/// Names, expiries and verdicts only, never a value; nothing is stored. The profile is whichever
/// `WEBVIEW2_USER_DATA_FOLDER` names, so it can be run on a jar somebody signed into earlier.
void runSessionProbe(String plan) {
  if (plan == 'renew' || plan == 'restore') {
    runApp(const SizedBox.shrink());
    unawaited(plan == 'renew' ? _probeRenew() : _probeRestore());
    return;
  }
  final minutes = [for (final part in plan.split(',')) ?double.tryParse(part.trim())];
  runApp(_SessionProbeApp(minutes));
}

/// `RILL_SESSION_PROBE=renew` — the app's own renewal ([WebSessionCookies.renew]), timed, and
/// whether YouTube accepts what it leaves in the jar.
Future<void> _probeRenew() async {
  void say(String line) => stderr.writeln('session-probe: $line');
  try {
    const source = WebView2SessionCookies();
    final before = await source.read();
    final watch = Stopwatch()..start();
    final jar = await source.renew().timeout(const Duration(seconds: 40));
    say('renew() returned after ${watch.elapsedMilliseconds} ms: ${jar == null ? 'no session' : '${jar.length} cookies'}');
    if (jar == null) hardExit(2);
    say('changed: ${[for (final n in jar.keys) if (before[n] != jar[n]) n]..sort()}');
    final header = cookieHeader(jar);
    registerLogSecret(header);
    final answer = await RpcClient.instance.call('auth.setCookie', {'cookie': header});
    say('renewed -> ${(answer as Map)['state']}');
  } on Object catch (error) {
    say('THREW $error');
    hardExit(1);
  }
  hardExit(0);
}

/// `RILL_SESSION_PROBE=restore` — the app's launch, sign-in part only: the stored cookie, its
/// renewal if YouTube refuses it, and the sidecar restarted just as the renewed cookies are
/// sent (what a video that will not open does). **Stores the renewed cookie**, as a launch does.
Future<void> _probeRestore() async {
  void say(String line) => stderr.writeln('session-probe: $line');
  final container = ProviderContainer(
    overrides: [webSessionCookiesProvider.overrideWithValue(_RestartingCookies())],
  );
  restoreAuthWhenSidecarRestarts(container);
  final before = await SecureCredentialStore().read();
  final watch = Stopwatch()..start();
  unawaited(container.read(authProvider.notifier).restore());
  while (!container.read(authProvider).isSignedIn && watch.elapsed < const Duration(seconds: 50)) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  await Future<void>.delayed(const Duration(seconds: 2));
  final after = await SecureCredentialStore().read();
  say('${container.read(authProvider).status.name} after ${watch.elapsedMilliseconds - 2000} ms; '
      'stored cookie ${before == after ? 'unchanged' : 'replaced'}');
  hardExit(0);
}

class _RestartingCookies extends WebView2SessionCookies {
  bool _restarted = false;

  @override
  Future<Map<String, String>?> renew() async {
    final jar = await super.renew();
    if (!_restarted) {
      _restarted = true;
      Timer(const Duration(milliseconds: 20), () => unawaited(RpcClient.instance.restart()));
    }
    return jar;
  }
}

class _SessionProbeApp extends StatefulWidget {
  const _SessionProbeApp(this.minutes);

  final List<double> minutes;

  @override
  State<_SessionProbeApp> createState() => _SessionProbeAppState();
}

class _SessionProbeAppState extends State<_SessionProbeApp> {
  static const _source = WebView2SessionCookies();
  static final _youtube = WebUri('https://www.youtube.com/robots.txt');

  InAppWebViewController? _controller;
  bool _ran = false;

  void _say(String line) => stderr.writeln('session-probe: $line');

  Future<String> _verdict(String header) async {
    registerLogSecret(header);
    final answer = await RpcClient.instance.call('auth.setCookie', {'cookie': header});
    return '${(answer as Map)['state']}';
  }

  /// [header] without the cookies whose name matches [name].
  static String _without(String header, Pattern name) => header
      .split('; ')
      .where((pair) => !pair.split('=').first.contains(name))
      .join('; ');

  /// The header Rill itself stored at the last sign-in, whole and in parts.
  Future<void> _stored(String when) async {
    final stored = await SecureCredentialStore().read();
    if (stored == null) return _say('$when: nothing stored');
    final names = [for (final pair in stored.split('; ')) pair.split('=').first];
    _say('$when: stored header has ${names.where((n) => n.contains('SIDRTS') || n.contains('SIDTS')).toList()}');
    final jar = await _source.read();
    final kept = {for (final pair in stored.split('; ')) pair.split('=').first: pair.substring(pair.indexOf('=') + 1)};
    final all = {...jar.keys, ...kept.keys}.toList()..sort();
    _say('$when: same in both: ${[for (final n in all) if (jar[n] == kept[n]) n]}');
    _say('$when: different value: ${[for (final n in all) if (jar[n] != null && kept[n] != null && jar[n] != kept[n]) n]}');
    _say('$when: only in the jar: ${[for (final n in all) if (kept[n] == null) n]}; only stored: ${[for (final n in all) if (jar[n] == null) n]}');
    Future<void> tryWith(String what, List<String> names) async {
      final mixed = {...kept, for (final n in names) if (jar[n] != null) n: jar[n]!};
      _say('$when: stored, with the jar\'s $what -> ${await _verdict(cookieHeader(mixed))}');
    }
    _say('$when: the jar -> ${await _verdict(cookieHeader(jar))}');
    _say('$when: stored, as it is -> ${await _verdict(stored)}');
    await tryWith('SID, 1PSID and 3PSID', ['SID', '__Secure-1PSID', '__Secure-3PSID']);
    await tryWith('*PSIDTS', ['__Secure-1PSIDTS', '__Secure-3PSIDTS']);
    await tryWith('*SIDCC', ['SIDCC', '__Secure-1PSIDCC', '__Secure-3PSIDCC']);
    _say('$when: the jar without *PSIDRTS -> ${await _verdict(_without(cookieHeader(jar), 'PSIDRTS'))}');
    _say('$when: the jar without *PSIDRTS and *PSIDTS -> ${await _verdict(_without(cookieHeader(jar), RegExp('PSIDR?TS')))}');
  }

  /// The binding's own cookies: which are there, and for how long.
  Future<void> _describeBound(String when) async {
    final cookies = await CookieManager.instance().getCookies(url: _youtube);
    final now = DateTime.now().millisecondsSinceEpoch;
    final bound = [
      for (final c in cookies)
        if (c.name.contains('PSIDTS') || c.name.contains('PSIDRTS'))
          '${c.name} expires=${c.expiresDate == null ? '?' : '${((c.expiresDate! * 1000 - now) / 60000).toStringAsFixed(1)}min'}',
    ];
    _say('$when: ${cookies.length} cookies; $bound');
  }

  Future<void> _probe() async {
    if (_ran) return;
    _ran = true;
    try {
      final before = await _source.read();
      await _describeBound('jar before any request');
      if (!hasSessionCookies(before.keys)) {
        _say('no session in this profile — nothing to measure');
        hardExit(2);
      }
      _say('as stored -> ${await _verdict(cookieHeader(before))}');

      await _stored('before the renewal');

      if (widget.minutes.isEmpty) hardExit(0);
      final watch = Stopwatch()..start();
      await _controller?.loadUrl(urlRequest: URLRequest(url: _youtube));
      Map<String, String> after = before;
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        after = await _source.read();
        if (after.keys.any((n) => n.contains('PSIDRTS'))) break;
      }
      _say('one request to robots.txt, ${watch.elapsedMilliseconds} ms');
      await _describeBound('jar after it');
      _say('changed: ${[for (final n in after.keys) if (before[n] != after[n]) n]..sort()}');
      final header = cookieHeader(after);
      _say('renewed -> ${await _verdict(header)}');

      watch.reset();
      for (final minute in widget.minutes) {
        final wait = Duration(milliseconds: (minute * 60000).round()) - watch.elapsed;
        if (!wait.isNegative) await Future<void>.delayed(wait);
        _say('+$minute min, same header, not renewed -> ${await _verdict(header)}');
        _say('+$minute min, the same without *PSIDRTS -> ${await _verdict(_without(header, 'PSIDRTS'))}');
      }
    } on Object catch (error, stack) {
      _say('THREW $error\n$stack');
      hardExit(1);
    }
    hardExit(0);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: InAppWebView(
            initialUrlRequest: URLRequest(url: WebUri('about:blank')),
            onWebViewCreated: (controller) => _controller = controller,
            onLoadStop: (_, _) => unawaited(_probe()),
            onPermissionRequest: (_, request) async => PermissionResponse(
              resources: request.resources,
              action: PermissionResponseAction.DENY,
            ),
          ),
        ),
      );
}

/// The subscriptions surface — the cheapest possible second surface (Task 20
/// §1). No chips, and the point of it: an anonymous session must read as
/// "browsing anonymously", not as an error or a silent empty grid.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rill/data/rpc/client.dart';
import 'package:rill/domain/feed_item.dart';
import 'package:rill/ui/feed_controller.dart';

Future<void> _settle(ProviderContainer container, {Duration timeout = const Duration(seconds: 5)}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
    if (!container.read(subscriptionsProvider).isLoading) return;
  }
  fail('subscriptions never settled');
}

Future<ProviderContainer> _boot(String mode) async {
  await RpcClient.instance.killForTestAndWait();
  RpcClient.instance.mockCommand = ['run', 'app/test/fake_sidecar.ts', '1', mode];
  await RpcClient.instance.start();
  return ProviderContainer();
}

void main() {
  late ProviderContainer container;

  tearDown(() {
    container.dispose();
    RpcClient.instance.killForTest();
  });

  test('loads on build, like home — no chips in the response', () async {
    container = await _boot('');
    await _settle(container);

    final state = container.read(subscriptionsProvider);
    expect(state.items.length, 3);
    expect(state.chips, isEmpty);
  });

  test('a scheduled tile whose time has come turns into the live stream it is', () async {
    container = await _boot('scheduled');
    await _settle(container);
    VideoItem tile() => container.read(subscriptionsProvider).items.whereType<VideoItem>().singleWhere((v) => v.id == 'started1');
    // MUTATION: drop `_followScheduled` and the tile says "Scheduled for…" until the next reload.
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!tile().isLive && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(tile().isLive, isTrue);
    expect(tile().premiereAtMs, isNull);
    expect(container.read(subscriptionsProvider).items, hasLength(4));
  });

  test('an empty page with no auth reads as anonymous, not an error', () async {
    container = await _boot('empty-home');
    await _settle(container);
    // auth.verify is in flight (the 'empty-home' mode delays it 400ms).
    await Future<void>.delayed(const Duration(milliseconds: 600));

    final state = container.read(subscriptionsProvider);
    expect(state.isAnonymous, isTrue);
    expect(state.error, isNull);
    expect(state.items, isEmpty);
  });
}

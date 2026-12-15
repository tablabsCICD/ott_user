// Orientation policy (iOS): iPhone regular screens are portrait-only; only
// media player pages rotate (full-screen players and the trailer open in
// landscape, the Mini Series player opens in portrait and may rotate);
// closing the last player restores portrait. iPad keeps free rotation.
// Android keeps its own policy.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/utils/app_orientation.dart';

const _portrait = ['DeviceOrientation.portraitUp'];
const _landscape = [
  'DeviceOrientation.landscapeLeft',
  'DeviceOrientation.landscapeRight',
];
const _rotatable = [
  'DeviceOrientation.portraitUp',
  'DeviceOrientation.landscapeLeft',
  'DeviceOrientation.landscapeRight',
];
const _unlocked = <String>[];
const _androidChannel = MethodChannel('com.filmytell.ott/orientation');

void main() {
  late List<List<String>> calls;

  setUp(() {
    calls = [];
    AppOrientation.debugReset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        calls.add(List<String>.from(call.arguments as List));
      }
      return null;
    });
    // Android's native orientation channel (MainActivity); never used on
    // iOS.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_androidChannel, (call) async => null);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      ..setMockMethodCallHandler(SystemChannels.platform, null)
      ..setMockMethodCallHandler(_androidChannel, null);
  });

  void setView(WidgetTester tester, Size logical, {double dpr = 3}) {
    tester.view.devicePixelRatio = dpr;
    tester.view.physicalSize = logical * dpr;
    addTearDown(tester.view.reset);
  }

  testWidgets('iPhone launch: portrait-only, never unlocked', (tester) async {
    setView(tester, const Size(402, 874));

    await AppOrientation.applyLaunchDefault();
    await tester.pump(const Duration(seconds: 3));
    expect(calls, [_portrait]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iPhone launched sideways (stale lock): portrait, no unlock',
      (tester) async {
    setView(tester, const Size(874, 402));

    await AppOrientation.applyLaunchDefault();
    setView(tester, const Size(402, 874));
    await tester.pump(const Duration(seconds: 3));
    expect(calls, [_portrait]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iPhone full-screen player: landscape, then portrait on exit',
      (tester) async {
    setView(tester, const Size(402, 874));
    final player = Object();

    await AppOrientation.enterPlayer(player, landscapeFirst: true);
    expect(calls.last, _landscape);

    await AppOrientation.exitPlayer(player);
    await tester.pump(const Duration(seconds: 3));
    expect(calls, [_landscape, _portrait], reason: 'no unlock afterwards');
    expect(AppOrientation.activePlayers, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iPhone Mini Series player: portrait first, may rotate',
      (tester) async {
    setView(tester, const Size(402, 874));
    final player = Object();

    await AppOrientation.enterPlayer(player, landscapeFirst: false);
    expect(calls.last, _rotatable);

    await AppOrientation.exitPlayer(player);
    expect(calls.last, _portrait);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('a closing player never overrides the player that replaced it',
      (tester) async {
    setView(tester, const Size(402, 874));
    final first = Object();
    final second = Object();

    await AppOrientation.enterPlayer(first, landscapeFirst: true);
    await AppOrientation.enterPlayer(second, landscapeFirst: false);
    await AppOrientation.exitPlayer(first); // old page disposed late
    expect(calls.last, _rotatable, reason: 'second player still open');

    await AppOrientation.exitPlayer(second);
    expect(calls.last, _portrait);
    await AppOrientation.exitPlayer(second); // safe to call twice
    expect(calls.last, _portrait, reason: 'still portrait-only');
    expect(AppOrientation.activePlayers, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iPad launch keeps free rotation (no portrait lock)',
      (tester) async {
    setView(tester, const Size(1366, 1024), dpr: 2);

    await AppOrientation.applyLaunchDefault();
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, [_unlocked]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iPad player exit: portrait, then unlocks once upright',
      (tester) async {
    setView(tester, const Size(1366, 1024), dpr: 2);
    final player = Object();

    await AppOrientation.enterPlayer(player, landscapeFirst: true);
    expect(calls.last, _landscape);
    await AppOrientation.exitPlayer(player);
    expect(calls.last, _portrait);
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, [_landscape, _portrait], reason: 'still sideways: wait');

    setView(tester, const Size(1024, 1366), dpr: 2); // rotated to portrait
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, [_landscape, _portrait, _unlocked]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iPad: re-entering a player cancels a pending unlock',
      (tester) async {
    setView(tester, const Size(1366, 1024), dpr: 2);
    final first = Object();
    final second = Object();

    await AppOrientation.enterPlayer(first, landscapeFirst: true);
    await AppOrientation.exitPlayer(first); // pending unlock (sideways)
    await AppOrientation.enterPlayer(second, landscapeFirst: true);
    setView(tester, const Size(1024, 1366), dpr: 2);
    await tester.pump(const Duration(seconds: 3));

    expect(calls, [_landscape, _portrait, _landscape],
        reason: 'stale unlock must not override the landscape lock');
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Android: no startup change; player exit locks portrait',
      (tester) async {
    setView(tester, const Size(874, 402));

    await AppOrientation.applyLaunchDefault();
    expect(calls, isEmpty, reason: 'portrait is applied natively');

    await AppOrientation.restoreDefault();
    setView(tester, const Size(402, 874));
    await tester.pump(const Duration(seconds: 3));
    expect(calls, [_portrait]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

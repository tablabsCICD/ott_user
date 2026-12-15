import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/utils/app_orientation.dart';

/// Records what is requested from the platform: Flutter's preferred
/// orientations and the native MainActivity orientation calls.
class _Recorder {
  final List<Object> calls = [];

  void install(WidgetTester t) {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        calls.add((call.arguments as List)
            .map((e) => e.toString().replaceFirst('DeviceOrientation.', ''))
            .join('+'));
      }
      return null;
    });
    messenger.setMockMethodCallHandler(
        const MethodChannel('com.filmytell.ott/orientation'), (call) async {
      calls.add('native:${call.method}');
      return null;
    });
  }

  /// The orientations last requested from Flutter.
  String get current => calls.whereType<String>().lastWhere(
      (c) => !c.startsWith('native:'),
      orElse: () => '');
}

void main() {
  setUp(AppOrientation.debugReset);
  tearDown(AppOrientation.debugReset);

  /// Android phone policy (the branch's platform).
  void androidTest(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, body,
          variant: TargetPlatformVariant.only(TargetPlatform.android));

  void phone(WidgetTester t) {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
  }

  androidTest('launch: portrait is native (MainActivity), no release call',
      (t) async {
    phone(t);
    final r = _Recorder()..install(t);
    await AppOrientation.applyLaunchDefault();
    expect(r.calls, isEmpty);
  });

  androidTest('movie / trailer player: opens landscape, then may follow the '
      'device; exit restores portrait-only', (t) async {
    phone(t);
    final r = _Recorder()..install(t);
    final player = Object();
    await AppOrientation.enterPlayer(player, landscapeFirst: true);
    expect(r.calls, [
      'landscapeLeft+landscapeRight',
      'native:allowPlayerRotationWhenSideways',
    ]);
    await AppOrientation.exitPlayer(player);
    expect(r.current, 'portraitUp');
    expect(r.calls.last, 'native:releasePortraitWhenUpright',
        reason: 'native keeps phones portrait (cancels the player release)');
    expect(AppOrientation.activePlayers, 0);
  });

  androidTest('Mini Series player: portrait first, landscape allowed',
      (t) async {
    phone(t);
    final r = _Recorder()..install(t);
    final shorts = Object();
    await AppOrientation.enterPlayer(shorts, landscapeFirst: false);
    expect(r.current, 'portraitUp+landscapeLeft+landscapeRight');
    await AppOrientation.exitPlayer(shorts);
    expect(r.current, 'portraitUp');
  });

  androidTest('player replaced by another player: the old one closing never '
      'overrides the new one', (t) async {
    phone(t);
    final r = _Recorder()..install(t);
    final first = Object();
    final second = Object();
    await AppOrientation.enterPlayer(first, landscapeFirst: true);
    await AppOrientation.enterPlayer(second, landscapeFirst: false);
    final before = r.calls.length;
    await AppOrientation.exitPlayer(first); // old page disposed late
    expect(r.calls.length, before, reason: 'no orientation change');
    expect(r.current, 'portraitUp+landscapeLeft+landscapeRight');
    await AppOrientation.exitPlayer(second);
    expect(r.current, 'portraitUp');
  });

  androidTest('exit is idempotent (back button + dispose)', (t) async {
    phone(t);
    final r = _Recorder()..install(t);
    final player = Object();
    await AppOrientation.enterPlayer(player, landscapeFirst: true);
    await AppOrientation.exitPlayer(player);
    await AppOrientation.exitPlayer(player);
    expect(r.current, 'portraitUp');
    expect(AppOrientation.activePlayers, 0);
  });

  androidTest('tablet / TV (not a phone): unchanged system orientation',
      (t) async {
    t.view.physicalSize = const Size(2560, 1600);
    t.view.devicePixelRatio = 2; // 1280x800 dp: not a phone
    addTearDown(t.view.reset);
    final r = _Recorder()..install(t);
    await AppOrientation.applyLaunchDefault();
    expect(r.calls, isEmpty);
    final shorts = Object();
    await AppOrientation.enterPlayer(shorts, landscapeFirst: false);
    await AppOrientation.exitPlayer(shorts);
    expect(r.calls, isEmpty, reason: 'Mini Series had no orientation code');
  });
}

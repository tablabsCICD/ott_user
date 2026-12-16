import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/utils/app_orientation.dart';
import 'package:ott/app/flavor/app_flavor.dart';

// Android TV: players never request portrait, and closing a player (or any
// orientation restore) re-applies landscape. The movie, trailer and
// Mini-Series players all go through AppOrientation.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FlavorConfig previous;
  final requests = <List<String>>[];

  setUp(() {
    previous = FlavorConfig.current;
    FlavorConfig.current = const FlavorConfig.forFlavor(FilmytellFlavor.tv);
    AppOrientation.debugReset();
    requests.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        requests.add(List<String>.from(call.arguments as List));
      }
      return null;
    });
  });

  tearDown(() {
    FlavorConfig.current = previous;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  const landscape = [
    'DeviceOrientation.landscapeLeft',
    'DeviceOrientation.landscapeRight',
  ];

  test('movie / trailer player: landscape on exit, never portrait', () async {
    final owner = Object();
    await AppOrientation.enterPlayer(owner, landscapeFirst: true);
    await AppOrientation.exitPlayer(owner);
    expect(requests, isNotEmpty);
    expect(requests.last, landscape);
    expect(requests.expand((r) => r), isNot(contains('DeviceOrientation.portraitUp')));
  });

  test('Mini-Series (portrait-first on phones) stays landscape on TV', () async {
    final owner = Object();
    await AppOrientation.enterPlayer(owner, landscapeFirst: false);
    await AppOrientation.exitPlayer(owner);
    await AppOrientation.restoreDefault();
    expect(requests.expand((r) => r), isNot(contains('DeviceOrientation.portraitUp')));
    expect(requests.last, landscape);
  });
}

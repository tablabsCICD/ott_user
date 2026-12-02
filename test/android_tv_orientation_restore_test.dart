import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/utils/app_orientation.dart';
import 'package:ott/app/flavor/app_flavor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('movie and trailer players keep their TV guard and use AppOrientation',
      () {
    final moviePlayer = File(
      'lib/app/pages/watchlist page/component/playMoviePage.dart',
    ).readAsStringSync();
    final trailerPlayer = File(
      'lib/app/pages/watchlist page/component/DisplayTrailer.dart',
    ).readAsStringSync();

    for (final source in <String>[moviePlayer, trailerPlayer]) {
      expect(source, contains('FlavorConfig.current.isTv'));
      expect(source, contains('AppOrientation.'));
    }
  });

  group('AppOrientation on TV / Jio STB', () {
    final orientationCalls = <MethodCall>[];
    final previous = FlavorConfig.current;

    setUp(() {
      orientationCalls.clear();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          orientationCalls.add(call);
        }
        return null;
      });
    });

    tearDown(() {
      FlavorConfig.current = previous;
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    for (final flavor in [FilmytellFlavor.jio, FilmytellFlavor.tv]) {
      test('${flavor.name}: players never change orientation '
          '(it detaches the video surface on TV)', () async {
        FlavorConfig.current = FlavorConfig.forFlavor(flavor);
        await AppOrientation.applyLaunchDefault();
        await AppOrientation.lockLandscape();
        await AppOrientation.restoreDefault();
        expect(orientationCalls, isEmpty);
      });
    }

    test('mobile: player still locks landscape and restores portrait',
        () async {
      FlavorConfig.current = FlavorConfig.forFlavor(FilmytellFlavor.mobile);
      await AppOrientation.lockLandscape();
      await AppOrientation.restoreDefault();
      expect(orientationCalls.length, 2);
      expect(orientationCalls.first.arguments,
          ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight']);
      expect(orientationCalls.last.arguments, ['DeviceOrientation.portraitUp']);
    });
  });
}

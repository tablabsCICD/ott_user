import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('TV direct playback bypass remains isolated before secure playback', () {
    final source = File(
      'lib/app/pages/watchlist page/component/playMoviePage.dart',
    ).readAsStringSync();

    final bypass = source.indexOf('if (FlavorConfig.current.isTv)');
    final securePlayback = source.indexOf('await _startSecurePlayback(');

    expect(bypass, greaterThanOrEqualTo(0));
    expect(securePlayback, greaterThan(bypass));
    expect(source, contains('preferAndroidNativeDirect: true'));
    // Since the final_ott sync every Android stream uses the native player
    // (media_kit only when forced), which covers the TV direct path.
    expect(
      source,
      contains('defaultTargetPlatform == TargetPlatform.android'),
    );
    expect(source, contains('await _setupNativeVideoPlayer('));
  });
}

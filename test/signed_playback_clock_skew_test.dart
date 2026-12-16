// Signed playback expiry measured in server time, so a device clock that is
// days off (Android TV emulator restored from an old quick-boot snapshot,
// STBs without network time) neither refreshes days late nor rejects a
// valid link.
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/provider/secure_playback_controller.dart';
import 'package:ott/data/models/anti_piracy_models.dart';

void main() {
  final server = DateTime.utc(2026, 12, 15, 13, 32, 39);
  final serverExpiry = server.add(const Duration(minutes: 10));
  Map<String, dynamic> body() => {
        'playbackUrl': 'https://cdn.example/v/master.m3u8',
        'signedUrl': 'https://cdn.example/v/master.m3u8?Policy=x',
        'sessionId': 's1',
        'expiresAtEpochSeconds': serverExpiry.millisecondsSinceEpoch ~/ 1000,
      };

  test('parses the HTTP Date header', () {
    expect(parseHttpDate('Tue, 15 Dec 2026 13:32:39 GMT'), server);
    expect(parseHttpDate('garbage'), isNull);
    expect(parseHttpDate(null), isNull);
  });

  test('device 13 days behind: refresh follows the real 10-minute life', () {
    final device = server.subtract(const Duration(days: 13));
    final r = SignedPlaybackResponse.fromJson(body(), now: device, serverNow: server);
    expect(r.expiresAt, device.add(const Duration(minutes: 10)));
    final delay = SecurePlaybackController.refreshDelay(
      expiresAt: r.expiresAt,
      now: device,
      lead: const Duration(seconds: 60),
    );
    expect(delay, const Duration(minutes: 9)); // not ~13 days
  });

  test('device 1 hour ahead: a valid link is not rejected as expired', () {
    final device = server.add(const Duration(hours: 1));
    final r = SignedPlaybackResponse.fromJson(body(), now: device, serverNow: server);
    expect(r.expiresAt, device.add(const Duration(minutes: 10)));
  });

  test('without a server time the expiry is used as sent (unchanged)', () {
    final r = SignedPlaybackResponse.fromJson(body(), now: server);
    expect(r.expiresAt, serverExpiry);
  });

  test('a link already expired in server time is still rejected', () {
    final expired = {
      ...body(),
      'expiresAtEpochSeconds':
          server.subtract(const Duration(seconds: 5)).millisecondsSinceEpoch ~/
              1000,
    };
    expect(
      () => SignedPlaybackResponse.fromJson(expired,
          now: server.subtract(const Duration(days: 13)), serverNow: server),
      throwsFormatException,
    );
  });
}

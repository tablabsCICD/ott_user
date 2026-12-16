import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ott/app/core/network/anti_piracy_api_client.dart';
import 'package:ott/app/core/repositories/secure_playback_repository.dart';
import 'package:ott/app/core/services/playback_completion_tracker.dart';
import 'package:ott/app/provider/secure_playback_controller.dart';
import 'package:ott/data/models/anti_piracy_models.dart';

const _device = 'phone-1';

PlaybackCompletionProgressResponse _ack({
  bool completed = false,
  int? max = 5,
  int? used = 0,
  int? remaining = 5,
}) =>
    PlaybackCompletionProgressResponse(
      sessionId: 's-1',
      durationMs: 60000,
      watchedMs: null,
      completed: completed,
      attempts: PlaybackAttemptInfo(
        maxAttempts: max,
        attemptsUsed: used,
        attemptsRemaining: remaining,
      ),
    );

SecurePlaybackException _http(int status, [String? code]) =>
    SecurePlaybackException(
      status >= 500
          ? SecurePlaybackFailure.server
          : SecurePlaybackFailure.accessDenied,
      'rejected',
      statusCode: status,
      code: code,
    );

PlaybackCompletionTracker _tracker(
  List<Map<String, dynamic>> sent, {
  FutureOr<PlaybackCompletionProgressResponse> Function(
          Map<String, dynamic> body)?
      respond,
  void Function(PlaybackCompletionTermination, SecurePlaybackException?)?
      onTerminated,
  void Function(PlaybackAttemptInfo)? onAttempts,
}) =>
    PlaybackCompletionTracker(
      sessionId: 's-1',
      deviceId: _device,
      contentId: '100',
      sender: (sessionId, body) async {
        sent.add(body);
        return respond == null ? _ack() : await respond(body);
      },
      onTerminated: onTerminated,
      onAttempts: onAttempts,
      retryDelay: (_) => Duration.zero,
      tooEarlyDelay: (_) => Duration.zero,
    );

/// Plays forward from [fromMs] to [toMs] in 500 ms player updates.
void _play(PlaybackCompletionTracker t, int fromMs, int toMs) {
  for (var ms = fromMs; ms <= toMs; ms += 500) {
    t.onPosition(Duration(milliseconds: ms), isPlaying: true);
  }
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('PlaybackCompletionTracker intervals', () {
    test('sends contiguous ~10 s intervals from actual media positions',
        () async {
      final sent = <Map<String, dynamic>>[];
      final t = _tracker(sent);
      _play(t, 0, 25000);
      t.flush();
      await _settle();
      await _settle();

      expect(sent.map((b) => [b['fromMs'], b['toMs']]).toList(), [
        [0, 10000],
        [10000, 20000],
        [20000, 25000],
      ]);
      expect(sent.every((b) => b['deviceId'] == _device), isTrue);
      expect(sent.every((b) => b['completed'] == false), isTrue);
    });

    test('a seek forward closes the interval and never fills the gap',
        () async {
      final sent = <Map<String, dynamic>>[];
      final t = _tracker(sent);
      _play(t, 0, 4000);
      _play(t, 30000, 33000); // seek forward
      t.flush();
      await _settle();
      await _settle();

      expect(sent.map((b) => [b['fromMs'], b['toMs']]).toList(), [
        [0, 4000],
        [30000, 33000],
      ]);
    });

    test('pause and buffering flush; resume starts at the new position',
        () async {
      final sent = <Map<String, dynamic>>[];
      final t = _tracker(sent);
      _play(t, 0, 3000);
      t.onPosition(const Duration(milliseconds: 3000), isPlaying: false);
      _play(t, 3000, 6000);
      await _settle();
      await _settle();
      t.flush();
      await _settle();

      expect(sent.map((b) => [b['fromMs'], b['toMs']]).toList(), [
        [0, 3000],
        [3000, 6000],
      ]);
    });

    test('never sends an interval longer than 30 s', () async {
      final sent = <Map<String, dynamic>>[];
      final t = PlaybackCompletionTracker(
        sessionId: 's-1',
        deviceId: _device,
        contentId: '100',
        targetIntervalMs: 100000, // force one long open interval
        sender: (_, body) async {
          sent.add(body);
          return _ack();
        },
      );
      _play(t, 0, 70000);
      t.flush();
      for (var i = 0; i < 5; i++) {
        await _settle();
      }
      expect(sent.map((b) => [b['fromMs'], b['toMs']]).toList(), [
        [0, 30000],
        [30000, 60000],
        [60000, 70000],
      ]);
    });
  });

  group('PlaybackCompletionTracker delivery', () {
    test('retries the identical body after a network failure, in order',
        () async {
      final sent = <Map<String, dynamic>>[];
      var failures = 1;
      final t = _tracker(sent, respond: (body) {
        if (failures-- > 0) {
          throw const SecurePlaybackException(
            SecurePlaybackFailure.network,
            'offline',
          );
        }
        return _ack();
      });
      _play(t, 0, 10000);
      for (var i = 0; i < 5; i++) {
        await _settle();
      }
      expect(sent.length, 2);
      expect(
          identical(sent[0], sent[1]) ||
              jsonEncode(sent[0]) == jsonEncode(sent[1]),
          isTrue);
      expect(t.pendingCount, 0);
    });

    test('bounded retries keep the interval queued for the next trigger',
        () async {
      final sent = <Map<String, dynamic>>[];
      final t = _tracker(sent, respond: (_) {
        throw const SecurePlaybackException(
          SecurePlaybackFailure.network,
          'offline',
        );
      });
      _play(t, 0, 10000);
      for (var i = 0; i < 20; i++) {
        await _settle();
      }
      expect(sent.length, 5);
      expect(t.pendingCount, 1);
    });

    test('409 TOO_EARLY retries the same interval', () async {
      final sent = <Map<String, dynamic>>[];
      var tooEarly = 2;
      final t = _tracker(sent, respond: (_) {
        if (tooEarly-- > 0) throw _http(409, playbackProgressTooEarlyCode);
        return _ack();
      });
      _play(t, 0, 10000);
      for (var i = 0; i < 10; i++) {
        await _settle();
      }
      expect(sent.length, 3);
      expect(sent.map(jsonEncode).toSet().length, 1);
      expect(t.pendingCount, 0);
    });

    test('terminal errors discard pending progress and stop reporting',
        () async {
      for (final entry in {
        playbackCompletionSessionInactiveCode:
            PlaybackCompletionTermination.sessionInactive,
        playbackCompletionLimitReachedCode:
            PlaybackCompletionTermination.limitReached,
        playbackCompletionDisabledCode:
            PlaybackCompletionTermination.featureDisabled,
        playbackDurationUnavailableCode:
            PlaybackCompletionTermination.durationUnavailable,
      }.entries) {
        final sent = <Map<String, dynamic>>[];
        PlaybackCompletionTermination? reason;
        final status = entry.key == playbackCompletionLimitReachedCode
            ? 403
            : entry.key == playbackCompletionSessionInactiveCode
                ? 409
                : entry.key == playbackDurationUnavailableCode
                    ? 422
                    : 404;
        final t = _tracker(
          sent,
          respond: (_) => throw _http(status, entry.key),
          onTerminated: (r, _) => reason = r,
        );
        _play(t, 0, 20000);
        for (var i = 0; i < 5; i++) {
          await _settle();
        }
        expect(reason, entry.value, reason: entry.key);
        expect(sent.length, 1, reason: entry.key);
        expect(t.pendingCount, 0, reason: entry.key);
        _play(t, 20000, 40000);
        await _settle();
        expect(sent.length, 1, reason: entry.key);
      }
    });

    test('404 without a code is treated as an unknown session', () async {
      PlaybackCompletionTermination? reason;
      final t = _tracker([],
          respond: (_) => throw _http(404), onTerminated: (r, _) => reason = r);
      _play(t, 0, 10000);
      await _settle();
      await _settle();
      expect(reason, PlaybackCompletionTermination.sessionNotFound);
    });

    test('attempt counters from responses are reported', () async {
      final seen = <PlaybackAttemptInfo>[];
      final t = _tracker([],
          respond: (_) => _ack(used: 1, remaining: 4), onAttempts: seen.add);
      _play(t, 0, 10000);
      await _settle();
      await _settle();
      expect(seen.single.attemptsUsed, 1);
      expect(seen.single.attemptsRemaining, 4);
    });
  });

  group('PlaybackCompletionTracker completion', () {
    test('genuine completion sends the final interval with completed=true',
        () async {
      final sent = <Map<String, dynamic>>[];
      final t = _tracker(sent);
      _play(t, 0, 59500);
      final acknowledged = await t.complete(
        position: const Duration(milliseconds: 60000),
        duration: const Duration(milliseconds: 60000),
      );
      expect(acknowledged, isTrue);
      expect(sent.last, {
        'deviceId': _device,
        'fromMs': 50000,
        'toMs': 60000,
        'completed': true,
      });
    });

    test(
        'sends {deviceId, completed:true} when the last interval was already '
        'delivered', () async {
      final sent = <Map<String, dynamic>>[];
      final t = _tracker(sent);
      _play(t, 0, 60000);
      t.flush();
      await _settle();
      await _settle();
      await t.complete(
        position: const Duration(milliseconds: 60000),
        duration: const Duration(milliseconds: 60000),
      );
      expect(sent.last, {'deviceId': _device, 'completed': true});
    });

    test('seeking to the end is not reported as a completion', () async {
      final sent = <Map<String, dynamic>>[];
      final t = _tracker(sent);
      _play(t, 0, 5000);
      _play(t, 58000, 59500); // seek to the end
      final acknowledged = await t.complete(
        position: const Duration(milliseconds: 60000),
        duration: const Duration(milliseconds: 60000),
      );
      expect(acknowledged, isFalse);
      expect(sent.any((b) => b['completed'] == true), isFalse);
    });

    test('retries a lost final request with the same body', () async {
      final sent = <Map<String, dynamic>>[];
      var lose = 1;
      final t = _tracker(sent, respond: (body) {
        if (body['completed'] == true && lose-- > 0) {
          throw const SecurePlaybackException(
            SecurePlaybackFailure.network,
            'lost',
          );
        }
        return _ack(completed: body['completed'] == true);
      });
      _play(t, 0, 59500);
      final acknowledged = await t.complete(
        position: const Duration(milliseconds: 60000),
        duration: const Duration(milliseconds: 60000),
      );
      final finals = sent.where((b) => b['completed'] == true).toList();
      expect(acknowledged, isTrue);
      expect(finals.length, 2);
      expect(jsonEncode(finals[0]), jsonEncode(finals[1]));
    });
  });

  group('PlaybackAttemptInfo', () {
    test('null limits mean unlimited', () {
      final info = PlaybackAttemptInfo.fromJson({
        'maxAttempts': null,
        'attemptsUsed': 2,
        'attemptsRemaining': null,
      })!;
      expect(info.isUnlimited, isTrue);
      expect(PlaybackAttemptInfo.fromJson({'sessionId': 'x'}), isNull);
    });
  });

  group('AntiPiracyApiClient completion routes', () {
    test('signed-url omits playbackUrl and refresh passes sessionId', () async {
      final requests = <http.Request>[];
      final expiry = DateTime.now().toUtc().add(const Duration(minutes: 10));
      final api = AntiPiracyApiClient(
        tokenProvider: () async => 'jwt',
        client: MockClient((request) async {
          requests.add(request);
          return http.Response(
            jsonEncode({
              'signedUrl': 'https://cdn.example.com/master.m3u8?sig=1',
              'authorizationType': 'CLOUDFRONT_SIGNED_URL',
              'sessionId': 'session-1',
              'expiresAtEpochSeconds': expiry.millisecondsSinceEpoch ~/ 1000,
              'maxAttempts': 5,
              'attemptsUsed': 1,
              'attemptsRemaining': 4,
            }),
            200,
          );
        }),
      );
      final request = SignedPlaybackRequest(
        contentId: '100',
        deviceId: _device,
        playbackUrl: '',
        type: 'MOVIE',
        country: 'IN',
        platform: 'IOS',
        deviceIntegrity: const DeviceIntegrityStatus(
          rooted: false,
          jailbroken: false,
          emulator: false,
        ),
      );

      final created = await api.createCompletionSignedPlayback(request);
      await api.createCompletionSignedPlayback(request, sessionId: 'session-1');

      expect(requests[0].url.path,
          endsWith('/anti-piracy/playback/completion/signed-url'));
      expect(requests[0].url.queryParameters, isEmpty);
      final body = jsonDecode(requests[0].body) as Map<String, dynamic>;
      expect(body.containsKey('playbackUrl'), isFalse);
      expect(body['type'], 'MOVIE');
      expect(body['contentId'], '100');
      expect(body['platform'], 'IOS');
      expect(body['deviceIntegrity'], isA<Map>());
      expect(requests[0].headers['authorization'], 'Bearer jwt');
      expect(requests[1].url.queryParameters['sessionId'], 'session-1');
      expect(created.sessionId, 'session-1');
      expect(created.attempts?.attemptsRemaining, 4);
    });

    test('progress posts to the session path and maps error codes', () async {
      late http.Request captured;
      final api = AntiPiracyApiClient(
        tokenProvider: () async => 'jwt',
        client: MockClient((request) async {
          captured = request;
          return http.Response(
            jsonEncode({
              'code': 'PLAYBACK_COMPLETION_LIMIT_REACHED',
              'message': 'You have used all 5 views of this title.',
            }),
            403,
          );
        }),
      );
      await expectLater(
        api.sendCompletionProgress('abc', {'deviceId': _device}),
        throwsA(isA<SecurePlaybackException>()
            .having((e) => e.statusCode, 'status', 403)
            .having((e) => e.code, 'code', playbackCompletionLimitReachedCode)
            .having((e) => e.userMessage, 'message',
                'You have used all 5 views of this title.')),
      );
      expect(captured.url.path,
          endsWith('/anti-piracy/playback/completion/abc/progress'));
    });
  });

  group('SecurePlaybackController completion mode', () {
    tearDown(PlaybackCompletionFeature.debugReset);

    test('route switch off keeps the legacy signed-url flow', () async {
      PlaybackCompletionFeature.debugOverride = false;
      final repo = _Repo();
      final controller = _controller(repo);
      await controller.start();
      expect(repo.legacyCalls, 1);
      expect(repo.completionCalls, isEmpty);
      expect(controller.isCompletionCounting, isFalse);
      controller.dispose();
    });

    test('short-part (ineligible) players never use the completion route',
        () async {
      PlaybackCompletionFeature.debugOverride = true;
      final repo = _Repo();
      final controller = _controller(repo, eligible: false);
      await controller.start();
      expect(repo.legacyCalls, 1);
      expect(repo.completionCalls, isEmpty);
      controller.dispose();
    });

    test('refresh keeps the sessionId and does not rebind analytics', () async {
      PlaybackCompletionFeature.debugOverride = true;
      final repo = _Repo();
      final controller = _controller(repo);
      await controller.start();
      expect(controller.attempts?.attemptsRemaining, 4);
      controller.onPlayingChanged(true);
      await controller.refreshNow();

      expect(repo.completionCalls, [null, 'session-1']);
      expect(repo.legacyCalls, 0);
      expect(repo.analytics, [PlaybackAnalyticsEvent.start]);
      expect(repo.analyticsSessions.toSet(), {'session-1'});
      controller.dispose();
    });

    test('final progress is acknowledged before PLAYBACK_STOP', () async {
      PlaybackCompletionFeature.debugOverride = true;
      final repo = _Repo();
      final controller = _controller(repo);
      await controller.start();
      controller.onPlayingChanged(true);
      for (var ms = 0; ms <= 59500; ms += 500) {
        controller.onPlaybackPosition(Duration(milliseconds: ms),
            isPlaying: true);
      }
      await controller.completePlayback(
        position: const Duration(milliseconds: 60000),
        duration: const Duration(milliseconds: 60000),
      );
      final completedIndex = repo.log.indexOf('progress:completed');
      final stopIndex = repo.log.indexOf('analytics:PLAYBACK_STOP');
      expect(completedIndex, greaterThanOrEqualTo(0));
      expect(stopIndex, greaterThan(completedIndex));
      expect(controller.attempts?.attemptsUsed, 1);
      controller.dispose();
    });

    test(
        'PLAYBACK_COMPLETION_DISABLED falls back to legacy and turns the '
        'switch off', () async {
      PlaybackCompletionFeature.debugOverride = true;
      final repo = _Repo()
        ..startError = _http(404, playbackCompletionDisabledCode);
      final controller = _controller(repo);
      await controller.start();
      expect(repo.legacyCalls, 1);
      expect(controller.isCompletionCounting, isFalse);
      expect(PlaybackCompletionFeature.isEnabled, isFalse);
      controller.dispose();
    });

    test('attempt limit stops further authorization requests', () async {
      PlaybackCompletionFeature.debugOverride = true;
      final repo = _Repo()
        ..startError = const SecurePlaybackException(
          SecurePlaybackFailure.accessDenied,
          'Limit reached',
          statusCode: 403,
          code: playbackCompletionLimitReachedCode,
        );
      final controller = _controller(repo);
      await controller.start();
      await controller.start(); // e.g. the existing Retry button
      expect(repo.completionCalls.length, 1);
      expect(repo.legacyCalls, 0);
      expect(controller.state, SecurePlaybackState.accessDenied);
      expect(controller.errorMessage, 'Limit reached');
      controller.dispose();
    });
  });
}

SecurePlaybackController _controller(_Repo repo, {bool eligible = true}) =>
    SecurePlaybackController(
      contentId: '100',
      originalPlaybackUrl: 'https://origin.example.com/master.m3u8',
      country: 'IN',
      type: 'MOVIE',
      repository: repo,
      completionCountingEligible: eligible,
      mediaLoader: (authorization, {required isRefresh}) async =>
          const SecureMediaRestoreResult(isPlaying: true),
      pausePlayer: () async {},
    );

class _Repo extends SecurePlaybackRepository {
  int legacyCalls = 0;
  final List<String?> completionCalls = [];
  final List<PlaybackAnalyticsEvent> analytics = [];
  final List<String> analyticsSessions = [];
  final List<String> log = [];
  SecurePlaybackException? startError;

  @override
  Future<DeviceIdentity> get identity async => const DeviceIdentity(
        deviceId: _device,
        deviceType: 'IOS',
        deviceName: 'iPhone',
        osVersion: '18',
      );

  SignedPlaybackResponse _response(String sessionId) {
    final expiresAt = DateTime.now().toUtc().add(const Duration(minutes: 10));
    return SignedPlaybackResponse(
      playbackUrl: 'https://cdn.example.com/master.m3u8',
      signedUrl: 'https://cdn.example.com/master.m3u8?sig=$sessionId',
      authorizationType: SignedPlaybackResponse.cloudFrontSignedUrl,
      cookies: const {},
      sessionId: sessionId,
      expiresAt: expiresAt,
      expiresAtEpochSeconds: expiresAt.millisecondsSinceEpoch ~/ 1000,
      attempts: const PlaybackAttemptInfo(
        maxAttempts: 5,
        attemptsUsed: 1,
        attemptsRemaining: 4,
      ),
    );
  }

  @override
  Future<SignedPlaybackResponse> createSignedPlaybackSession({
    required String contentId,
    required String playbackUrl,
    required String country,
    required String type,
  }) async {
    legacyCalls++;
    return _response('legacy-$legacyCalls');
  }

  @override
  Future<SignedPlaybackResponse> createCompletionSignedPlaybackSession({
    required String contentId,
    required String country,
    required String type,
    String? sessionId,
  }) async {
    completionCalls.add(sessionId);
    final error = startError;
    if (error != null && sessionId == null) throw error;
    return _response(sessionId ?? 'session-1');
  }

  @override
  Future<PlaybackCompletionProgressResponse> sendCompletionProgress({
    required String sessionId,
    required Map<String, dynamic> body,
  }) async {
    final completed = body['completed'] == true;
    log.add(completed ? 'progress:completed' : 'progress');
    return _ack(completed: completed, used: completed ? 1 : 0, remaining: 4);
  }

  @override
  Future<WatermarkData> getCurrentWatermark() async => WatermarkData(
        userId: '1',
        userName: 'Viewer',
        email: 'viewer@example.com',
        deviceId: _device,
        timestamp: DateTime(2026, 11, 30),
        signature: '',
      );

  @override
  Future<void> sendAnalytics({
    required String contentId,
    required String sessionId,
    required String country,
    required PlaybackAnalyticsEvent event,
  }) async {
    analytics.add(event);
    analyticsSessions.add(sessionId);
    log.add('analytics:${event.apiValue}');
  }
}

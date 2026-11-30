import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/utils/playback_watch_tracker.dart';

/// Simulates a player that reports progress every 500 ms.
class _Sim {
  _Sim({this.duration = const Duration(minutes: 100)});

  final Duration duration;
  String key = 'movie_1';
  Duration position = Duration.zero;
  int views = 0;
  int fulls = 0;
  late final PlaybackWatchTracker tracker = PlaybackWatchTracker(
    onViewThreshold: (_) => views++,
    onFullyWatched: (_) => fulls++,
  );

  void tick({bool playing = true}) => tracker.onProgress(
      sessionKey: key,
      position: position,
      duration: duration,
      isPlaying: playing);

  /// Plays forward until [fraction] of the duration (at [speed]).
  void playTo(double fraction, {double speed = 1}) {
    final target = duration * fraction;
    tick();
    while (position < target) {
      final step = Duration(milliseconds: (500 * speed).round());
      position = position + step > target ? target : position + step;
      tick();
    }
  }

  void seekTo(double fraction) {
    position = duration * fraction;
    tick();
  }

  void complete() {
    position = duration;
    tracker.onCompleted(
        sessionKey: key, position: position, duration: duration);
  }
}

void main() {
  test('1. open and exit immediately: neither milestone', () {
    final s = _Sim()..tick();
    expect((s.views, s.fulls), (0, 0));
  });

  test('2-3. 25% and 50%: neither milestone', () {
    final s = _Sim()..playTo(0.25);
    expect((s.views, s.fulls), (0, 0));
    s.playTo(0.50);
    expect((s.views, s.fulls), (0, 0));
  });

  test('4-5. 75% fires the view once; 90% and 99% do not fire again', () {
    final s = _Sim()..playTo(0.74);
    expect(s.views, 0);
    s.playTo(0.75);
    expect(s.views, 1);
    s.playTo(0.90);
    s.playTo(0.99);
    expect((s.views, s.fulls), (1, 0));
  });

  test('6. watching to the end fires the 100% milestone once', () {
    final s = _Sim()..playTo(1.0);
    s.complete();
    s.complete(); // a repeated completion event
    expect((s.views, s.fulls), (1, 1));
  });

  test('7. pause and resume: no duplicate calls and paused time does not count',
      () {
    final s = _Sim()..playTo(0.40);
    for (var i = 0; i < 2000; i++) {
      s.tick(playing: false); // paused for a long time
    }
    expect(s.tracker.watched, s.duration * 0.40);
    s.playTo(0.80);
    s.tick(playing: false);
    s.playTo(0.85);
    expect(s.views, 1);
  });

  test('8. seeking from 10% to 100% counts no skipped content', () {
    final s = _Sim()..playTo(0.10);
    s.seekTo(1.0);
    s.complete();
    expect((s.views, s.fulls), (0, 0));
    expect(s.tracker.watched, s.duration * 0.10);
  });

  test('8b. small skip-forward jumps (10 s) are not counted as watched', () {
    final s = _Sim(duration: const Duration(minutes: 10))..playTo(0.05);
    final before = s.tracker.watched;
    s.position += const Duration(seconds: 10);
    s.tick();
    expect(s.tracker.watched, before);
  });

  test(
      '9. player rebuilt mid-session (signed URL refresh): no reset, no double count',
      () {
    final s = _Sim()..playTo(0.60);
    s.tracker.resetAnchor();
    s.position = s.duration * 0.60; // restored position
    s.playTo(0.80);
    expect(s.views, 1);
    expect(s.tracker.watched, s.duration * 0.80);
  });

  test('10. a new session (replay or next episode) is evaluated independently',
      () {
    final s = _Sim()..playTo(1.0);
    s.complete();
    expect((s.views, s.fulls), (1, 1));
    s.key = 'episode_2';
    s.position = Duration.zero;
    s.playTo(0.50);
    expect((s.views, s.fulls), (1, 1));
    s.playTo(1.0);
    s.complete();
    expect((s.views, s.fulls), (2, 2));
  });

  test('faster playback speed still counts as watched', () {
    final s = _Sim()..playTo(0.80, speed: 2);
    expect(s.views, 1);
  });

  test('rewinding does not add watched time', () {
    final s = _Sim()..playTo(0.50);
    s.seekTo(0.20);
    expect(s.tracker.watched, s.duration * 0.50);
  });

  test('View and 100% milestones are independent', () {
    final s = _Sim()..playTo(0.80);
    s.seekTo(0.99);
    s.complete();
    // 80% watched: view yes, full no (not watched to the end).
    expect((s.views, s.fulls), (1, 0));
  });
}

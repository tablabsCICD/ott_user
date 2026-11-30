import 'package:flutter/foundation.dart';

/// Progress of one playback session at the moment a milestone is reached.
@immutable
class PlaybackWatchSnapshot {
  const PlaybackWatchSnapshot({
    required this.sessionKey,
    required this.position,
    required this.duration,
    required this.watched,
  });

  final String sessionKey;
  final Duration position;
  final Duration duration;

  /// Time actually played forward (seeks, pauses and buffering excluded).
  final Duration watched;

  double get watchedFraction => duration.inMilliseconds <= 0
      ? 0
      : (watched.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);

  int get watchedPercent => (watchedFraction * 100).floor();

  int get positionPercent => duration.inMilliseconds <= 0
      ? 0
      : ((position.inMilliseconds / duration.inMilliseconds) * 100)
          .clamp(0, 100)
          .floor();

  @override
  String toString() => 'session=$sessionKey position=${position.inSeconds}s '
      'duration=${duration.inSeconds}s watched=${watched.inSeconds}s '
      'watchedPercent=$watchedPercent positionPercent=$positionPercent';
}

/// Counts how much of a movie or episode was actually watched and fires two
/// independent, once-per-session milestones:
///
/// * [onViewThreshold]: at least [viewFraction] (75%) of the duration has
///   been watched.
/// * [onFullyWatched]: the player reported the end of the content **and**
///   at least [fullWatchFraction] of it was actually watched. The tolerance
///   only absorbs the last moments between two progress updates; seeking to
///   the end does not qualify.
///
/// Only normal forward playback counts: a position jump larger than
/// [maxNaturalStep] (a seek or skip), a backward jump, or time spent paused
/// or buffering adds nothing. A new session key (for example the next
/// episode) starts a fresh session with both milestones re-armed.
class PlaybackWatchTracker {
  PlaybackWatchTracker({
    required this.onViewThreshold,
    required this.onFullyWatched,
    this.viewFraction = 0.75,
    this.fullWatchFraction = 0.95,
    this.maxNaturalStep = const Duration(seconds: 4),
    this.log,
  });

  final void Function(PlaybackWatchSnapshot snapshot) onViewThreshold;
  final void Function(PlaybackWatchSnapshot snapshot) onFullyWatched;
  final double viewFraction;
  final double fullWatchFraction;
  final Duration maxNaturalStep;

  /// Optional debug logger (tag, message).
  final void Function(String tag, String message)? log;

  String? _sessionKey;
  Duration _watched = Duration.zero;
  Duration? _lastPosition;
  bool _viewFired = false;
  bool _fullFired = false;
  int _lastLoggedQuarter = 0;

  String? get sessionKey => _sessionKey;
  Duration get watched => _watched;
  bool get viewFired => _viewFired;
  bool get fullFired => _fullFired;

  /// Starts a new session when [key] differs from the current one.
  void _ensureSession(String key) {
    if (_sessionKey == key) return;
    _sessionKey = key;
    _watched = Duration.zero;
    _lastPosition = null;
    _viewFired = false;
    _fullFired = false;
    _lastLoggedQuarter = 0;
    log?.call('PLAYBACK_SESSION', 'New playback session $key.');
  }

  /// Forget the last position without ending the session (for example after
  /// the player is rebuilt for a refreshed signed URL and restored to its
  /// previous position), so the restore is not counted as watching or seeking.
  void resetAnchor() => _lastPosition = null;

  /// Feed every player progress update here.
  void onProgress({
    required String sessionKey,
    required Duration position,
    required Duration duration,
    required bool isPlaying,
  }) {
    _ensureSession(sessionKey);
    if (duration <= Duration.zero) return;
    _accumulate(position, isPlaying);
    _evaluate(position, duration);
  }

  /// The player reached the end of the content.
  void onCompleted({
    required String sessionKey,
    required Duration position,
    required Duration duration,
  }) {
    _ensureSession(sessionKey);
    if (duration <= Duration.zero) return;
    // Count the final moments since the last progress update.
    _accumulate(position, true);
    _evaluate(position, duration);
    if (_fullFired) return;
    final snapshot = _snapshot(position, duration);
    if (snapshot.watchedFraction >= fullWatchFraction) {
      _fullFired = true;
      log?.call('NUMBER_OF_ATTEMPTS',
          'Condition met (end reached, watched ${snapshot.watchedPercent}%): $snapshot');
      onFullyWatched(snapshot);
    } else {
      log?.call(
          'NUMBER_OF_ATTEMPTS',
          'End reached but only ${snapshot.watchedPercent}% was actually watched '
              '(skipped content does not count); not triggered. $snapshot');
    }
  }

  void _accumulate(Duration position, bool isPlaying) {
    final last = _lastPosition;
    _lastPosition = position;
    if (!isPlaying || last == null) return;
    final step = position - last;
    if (step > Duration.zero && step <= maxNaturalStep) {
      _watched += step;
    }
  }

  void _evaluate(Duration position, Duration duration) {
    if (_watched > duration) _watched = duration;
    final snapshot = _snapshot(position, duration);
    final quarter = (snapshot.watchedFraction * 4).floor();
    if (quarter > _lastLoggedQuarter) {
      _lastLoggedQuarter = quarter;
      log?.call('PLAYBACK_PROGRESS', 'Watched ${quarter * 25}%: $snapshot');
    }
    if (!_viewFired && snapshot.watchedFraction >= viewFraction) {
      _viewFired = true;
      log?.call('VIEW_API',
          'Condition met (watched ${snapshot.watchedPercent}% >= ${(viewFraction * 100).round()}%): $snapshot');
      onViewThreshold(snapshot);
    }
  }

  PlaybackWatchSnapshot _snapshot(Duration position, Duration duration) =>
      PlaybackWatchSnapshot(
        sessionKey: _sessionKey ?? '',
        position: position,
        duration: duration,
        watched: _watched,
      );
}

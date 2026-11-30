import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'package:ott/app/core/network/anti_piracy_api_client.dart';
import 'package:ott/app/core/utils/security_debug_log.dart';
import 'package:ott/data/models/anti_piracy_models.dart';

/// Frontend route switch for completion-based playback attempt counting.
///
/// Disabled by default. The backend feature is opt-in, so this stays off
/// until the backend migration and server-side flag are confirmed ready.
/// Enable for controlled testing with:
///
///   flutter run --dart-define=PLAYBACK_COMPLETION_COUNTING=true
///
/// When disabled, the legacy POST /anti-piracy/playback/signed-url flow runs
/// exactly as before. The mode is chosen once per watch session and never
/// switched midway (see SecurePlaybackController).
class PlaybackCompletionFeature {
  PlaybackCompletionFeature._();

  static const bool _enabledInBuild = bool.fromEnvironment(
    'PLAYBACK_COMPLETION_COUNTING',
    defaultValue: false,
  );

  static bool _disabledByBackend = false;

  @visibleForTesting
  static bool? debugOverride;

  static bool get isEnabled =>
      (debugOverride ?? _enabledInBuild) && !_disabledByBackend;

  /// Called on 404 PLAYBACK_COMPLETION_DISABLED: the switch stays off for the
  /// rest of this app run so the completion endpoints are not called again.
  static void disableForRun() {
    if (_disabledByBackend) return;
    _disabledByBackend = true;
    SecurityDebugLog.event(
      'COMPLETION',
      'Backend reported completion counting disabled; route switch turned off for this run.',
    );
  }

  @visibleForTesting
  static void debugReset() {
    _disabledByBackend = false;
    debugOverride = null;
  }
}

/// Why a completion session stopped reporting progress.
enum PlaybackCompletionTermination {
  featureDisabled,
  sessionNotFound,
  sessionInactive,
  limitReached,
  durationUnavailable,
  rejected,
}

typedef CompletionProgressSender = Future<PlaybackCompletionProgressResponse>
    Function(String sessionId, Map<String, dynamic> body);

class _PendingProgress {
  _PendingProgress(this.body, {required this.completed});

  /// Built once and never modified, so every retry sends an identical body.
  final Map<String, dynamic> body;
  final bool completed;
  bool acknowledged = false;
  int failures = 0;
  int tooEarlyRetries = 0;

  int get intervalMs {
    final from = body['fromMs'];
    final to = body['toMs'];
    return from is int && to is int ? to - from : 0;
  }
}

enum _Outcome { retry, tooEarly, drop, pause }

/// Tracks the media actually played in one completion-counted watch session
/// and reports it as contiguous intervals to
/// POST /anti-piracy/playback/completion/{sessionId}/progress.
///
/// * Positions come from the player only (never wall-clock time).
/// * Only forward playback counts: pauses, buffering, seeks and position
///   jumps larger than [maxNaturalStepMs] close the current interval, and
///   the gap is never filled.
/// * Each interval starts at the previous interval's exact end, is sent at
///   about every [targetIntervalMs] of media and never exceeds
///   [maxIntervalMs].
/// * Pending intervals stay in an ordered queue and are retried with their
///   original body after network failures, with bounded retries per trigger.
class PlaybackCompletionTracker {
  PlaybackCompletionTracker({
    required this.sessionId,
    required this.deviceId,
    required this.contentId,
    required CompletionProgressSender sender,
    this.onAttempts,
    this.onTerminated,
    this.targetIntervalMs = 10000,
    this.maxIntervalMs = 30000,
    this.maxNaturalStepMs = 4000,
    this.fullWatchFraction = 0.95,
    this.maxFailuresPerTrigger = 5,
    this.maxTooEarlyRetries = 6,
    Duration Function(int failures)? retryDelay,
    Duration Function(int intervalMs)? tooEarlyDelay,
  })  : _sender = sender,
        _retryDelay = retryDelay ?? _defaultRetryDelay,
        _tooEarlyDelay = tooEarlyDelay ?? _defaultTooEarlyDelay;

  final String sessionId;
  final String deviceId;
  final String contentId;
  final CompletionProgressSender _sender;
  final void Function(PlaybackAttemptInfo attempts)? onAttempts;
  final void Function(
    PlaybackCompletionTermination reason,
    SecurePlaybackException? error,
  )? onTerminated;
  final int targetIntervalMs;
  final int maxIntervalMs;
  final int maxNaturalStepMs;

  /// Share of the duration that must have been played in this session for
  /// the end-of-media event to count as a genuine completion (same tolerance
  /// as PlaybackWatchTracker). Seeking to the end never qualifies.
  final double fullWatchFraction;
  final int maxFailuresPerTrigger;
  final int maxTooEarlyRetries;
  final Duration Function(int failures) _retryDelay;
  final Duration Function(int intervalMs) _tooEarlyDelay;

  static Duration _defaultRetryDelay(int failures) =>
      Duration(seconds: math.min(16, 1 << (failures - 1)));

  static Duration _defaultTooEarlyDelay(int intervalMs) =>
      Duration(milliseconds: intervalMs.clamp(2000, 30000));

  final List<_PendingProgress> _queue = [];
  final List<List<int>> _recorded = [];
  int? _anchorMs;
  int? _lastMs;
  bool _completionStarted = false;
  Future<bool>? _completion;
  Future<void>? _drainRequest;
  PlaybackCompletionTermination? _termination;

  PlaybackCompletionTermination? get termination => _termination;
  bool get isTerminated => _termination != null;
  int get pendingCount => _queue.length;

  @visibleForTesting
  List<Map<String, dynamic>> get pendingBodies =>
      _queue.map((item) => item.body).toList(growable: false);

  /// Feed every player position update. [isPlaying] must be false while
  /// paused or buffering.
  void onPosition(Duration position, {required bool isPlaying}) {
    if (isTerminated || _completionStarted) return;
    if (!isPlaying) {
      if (_anchorMs != null) flush();
      return;
    }
    final positionMs = position.inMilliseconds;
    if (positionMs < 0) return;
    final anchor = _anchorMs;
    final last = _lastMs;
    if (anchor == null || last == null) {
      _anchorMs = positionMs;
      _lastMs = positionMs;
      return;
    }
    final step = positionMs - last;
    if (step == 0) return;
    if (step < 0 || step > maxNaturalStepMs) {
      // Seek, skip or restore: close what was watched, never fill the gap.
      _closeOpenInterval();
      _anchorMs = positionMs;
      _lastMs = positionMs;
      unawaited(_drain());
      return;
    }
    _lastMs = positionMs;
    if (positionMs - anchor >= targetIntervalMs) {
      _enqueueInterval(anchor, positionMs, completed: false);
      _anchorMs = positionMs;
      unawaited(_drain());
    }
  }

  /// Closes the current interval (before seek, pause, background, stall or
  /// credential reload) and delivers pending intervals. The next interval
  /// starts from the actual media position reported after this call.
  void flush() {
    if (isTerminated) return;
    if (!_completionStarted) {
      _closeOpenInterval();
      _anchorMs = null;
      _lastMs = null;
    }
    unawaited(_drain());
  }

  /// Retries pending intervals (for example after returning to foreground).
  Future<void> resumeDelivery() => _drain();

  /// Handles the player's genuine end-of-media event. Sends the final
  /// interval with completed=true (or `{deviceId, completed: true}` when the
  /// last interval was already delivered) and resolves once that request is
  /// acknowledged or its bounded retries are exhausted. Returns true only if
  /// a completion was acknowledged by the backend.
  Future<bool> complete({
    required Duration position,
    required Duration duration,
  }) =>
      _completion ??= _complete(position: position, duration: duration);

  Future<bool> _complete({
    required Duration position,
    required Duration duration,
  }) async {
    if (isTerminated) return false;
    _completionStarted = true;
    final durationMs = duration.inMilliseconds;
    final finalMs = position.inMilliseconds;
    List<int>? open;
    final anchor = _anchorMs;
    final last = _lastMs;
    if (anchor != null && last != null) {
      final step = finalMs - last;
      var end = step >= 0 && step <= maxNaturalStepMs ? finalMs : last;
      if (durationMs > 0) end = math.min(end, durationMs);
      if (end > anchor) open = [anchor, end];
    }
    _anchorMs = null;
    _lastMs = null;

    final covered = _coveredMs(extra: open);
    final genuine =
        durationMs > 0 && covered >= (durationMs * fullWatchFraction).floor();
    if (!genuine) {
      SecurityDebugLog.event(
        'COMPLETION',
        'End reached but only ${covered}ms of ${durationMs}ms was played in this session; not reported as completed.',
      );
      if (open != null) _enqueueInterval(open[0], open[1], completed: false);
      await _drain();
      return false;
    }

    final _PendingProgress finalItem;
    if (open != null) {
      finalItem = _enqueueInterval(open[0], open[1], completed: true);
    } else {
      finalItem = _enqueue(
        {'deviceId': deviceId, 'completed': true},
        completed: true,
      );
    }
    SecurityDebugLog.event(
      'COMPLETION',
      'Genuine completion; flushing pending intervals and the final completed=true request.',
    );
    await _drain();
    if (!finalItem.acknowledged) {
      SecurityDebugLog.event(
        'COMPLETION',
        'Final completion request was not acknowledged after bounded retries.',
      );
    }
    return finalItem.acknowledged;
  }

  void _closeOpenInterval() {
    final anchor = _anchorMs;
    final last = _lastMs;
    if (anchor != null && last != null && last > anchor) {
      _enqueueInterval(anchor, last, completed: false);
    }
  }

  _PendingProgress _enqueueInterval(
    int fromMs,
    int toMs, {
    required bool completed,
  }) {
    var from = math.max(0, fromMs);
    while (toMs - from > maxIntervalMs) {
      final chunkEnd = from + maxIntervalMs;
      _enqueueRange(from, chunkEnd, completed: false);
      from = chunkEnd;
    }
    return _enqueueRange(from, toMs, completed: completed);
  }

  _PendingProgress _enqueueRange(int from, int to, {required bool completed}) {
    _recorded.add([from, to]);
    return _enqueue(
      {
        'deviceId': deviceId,
        'fromMs': from,
        'toMs': to,
        'completed': completed,
      },
      completed: completed,
    );
  }

  _PendingProgress _enqueue(
    Map<String, dynamic> body, {
    required bool completed,
  }) {
    final item = _PendingProgress(
      Map<String, dynamic>.unmodifiable(body),
      completed: completed,
    );
    _queue.add(item);
    return item;
  }

  int _coveredMs({List<int>? extra}) {
    final ranges = [..._recorded, if (extra != null) extra]
      ..sort((a, b) => a[0].compareTo(b[0]));
    var total = 0;
    int? start;
    int? end;
    for (final range in ranges) {
      if (start == null || end == null || range[0] > end) {
        if (start != null && end != null) total += end - start;
        start = range[0];
        end = range[1];
      } else if (range[1] > end) {
        end = range[1];
      }
    }
    if (start != null && end != null) total += end - start;
    return total;
  }

  Future<void> _drain() {
    if (isTerminated || _queue.isEmpty) return Future.value();
    return _drainRequest ??=
        _runDrain().whenComplete(() => _drainRequest = null);
  }

  Future<void> _runDrain() async {
    while (_queue.isNotEmpty && !isTerminated) {
      final item = _queue.first;
      try {
        final response = await _sender(sessionId, item.body);
        if (isTerminated) return;
        item.acknowledged = true;
        _queue.remove(item);
        final attempts = response.attempts;
        if (attempts != null) onAttempts?.call(attempts);
        if (item.completed) {
          SecurityDebugLog.event(
            'COMPLETION',
            'Completion acknowledged; ${attempts ?? 'no attempt counters returned'}.',
          );
        }
      } on SecurePlaybackException catch (error) {
        final outcome = _classify(error);
        if (outcome == null) return; // terminated
        switch (outcome) {
          case _Outcome.drop:
            SecurityDebugLog.event(
              'COMPLETION',
              'Backend rejected progress interval '
                  '${item.body['fromMs']}-${item.body['toMs']}ms as invalid; it is dropped, not modified.',
            );
            _queue.remove(item);
            continue;
          case _Outcome.pause:
            return;
          case _Outcome.tooEarly:
            item.tooEarlyRetries++;
            if (item.tooEarlyRetries > maxTooEarlyRetries) {
              item.tooEarlyRetries = 0;
              return;
            }
            await Future<void>.delayed(_tooEarlyDelay(item.intervalMs));
            continue;
          case _Outcome.retry:
            item.failures++;
            if (item.failures >= maxFailuresPerTrigger) {
              // Kept in order; retried with the same body on the next trigger.
              item.failures = 0;
              SecurityDebugLog.event(
                'COMPLETION',
                'Progress delivery paused after $maxFailuresPerTrigger failures; ${_queue.length} interval(s) kept.',
              );
              return;
            }
            await Future<void>.delayed(_retryDelay(item.failures));
            continue;
        }
      } catch (_) {
        item.failures++;
        if (item.failures >= maxFailuresPerTrigger) {
          item.failures = 0;
          return;
        }
        await Future<void>.delayed(_retryDelay(item.failures));
      }
    }
  }

  /// Null means the session was terminated.
  _Outcome? _classify(SecurePlaybackException error) {
    final status = error.statusCode;
    switch (error.code) {
      case playbackCompletionDisabledCode:
        _terminate(PlaybackCompletionTermination.featureDisabled, error);
        return null;
      case playbackCompletionSessionInactiveCode:
        _terminate(PlaybackCompletionTermination.sessionInactive, error);
        return null;
      case playbackCompletionLimitReachedCode:
        _terminate(PlaybackCompletionTermination.limitReached, error);
        return null;
      case playbackDurationUnavailableCode:
        _terminate(PlaybackCompletionTermination.durationUnavailable, error);
        return null;
      case playbackProgressTooEarlyCode:
        return _Outcome.tooEarly;
    }
    if (status == 422) {
      _terminate(PlaybackCompletionTermination.durationUnavailable, error);
      return null;
    }
    if (status == 400) return _Outcome.drop;
    if (status == 404) {
      _terminate(PlaybackCompletionTermination.sessionNotFound, error);
      return null;
    }
    if (status == 401) return _Outcome.pause;
    if (status == 403 || status == 409) {
      _terminate(PlaybackCompletionTermination.rejected, error);
      return null;
    }
    return _Outcome.retry;
  }

  void _terminate(
    PlaybackCompletionTermination reason,
    SecurePlaybackException? error,
  ) {
    if (isTerminated) return;
    _termination = reason;
    final discarded = _queue.length;
    _queue.clear();
    _anchorMs = null;
    _lastMs = null;
    SecurityDebugLog.event(
      'COMPLETION',
      reason == PlaybackCompletionTermination.durationUnavailable
          ? 'Backend media duration unavailable for contentId=$contentId; progress reporting stopped.'
          : 'Completion session ended (${reason.name}); $discarded pending interval(s) discarded.',
    );
    onTerminated?.call(reason, error);
  }
}

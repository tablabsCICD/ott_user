import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:ott/app/core/network/anti_piracy_api_client.dart';
import 'package:ott/app/core/repositories/secure_playback_repository.dart';
import 'package:ott/app/core/services/playback_analytics_coordinator.dart';
import 'package:ott/app/core/services/playback_completion_tracker.dart';
import 'package:ott/app/core/utils/security_debug_log.dart';
import 'package:ott/data/models/anti_piracy_models.dart';
import 'package:ott/app/core/utils/app_l10n.dart';

enum SecurePlaybackState {
  preparingSecurity,
  requestingPlaybackAccess,
  initializingPlayer,
  ready,
  playing,
  paused,
  refreshingUrl,
  accessDenied,
  playbackError,
  disposed,
}

class SecureMediaRestoreResult {
  const SecureMediaRestoreResult({required this.isPlaying});
  final bool isPlaying;
}

typedef SecureMediaLoader = Future<SecureMediaRestoreResult> Function(
  SignedPlaybackResponse authorization, {
  required bool isRefresh,
});
typedef SecureMediaPauser = Future<void> Function();

class SecurePlaybackController extends ChangeNotifier {
  SecurePlaybackController({
    required this.contentId,
    required this.originalPlaybackUrl,
    required this.country,
    required this.type,
    required SecureMediaLoader mediaLoader,
    required SecureMediaPauser pausePlayer,
    SecurePlaybackRepository? repository,
    this.refreshLead = const Duration(seconds: 60),
    this.watermarkInterval = const Duration(seconds: 60),
    this.completionCountingEligible = false,
  })  : _repository = repository ?? SecurePlaybackRepository.instance,
        _mediaLoader = mediaLoader,
        _pausePlayer = pausePlayer {
    _analytics = PlaybackAnalyticsCoordinator(
      repository: _repository,
      contentId: contentId,
      country: country,
    );
    SecurePlaybackSessionRegistry.instance.add(this);
  }

  final String contentId;
  final String originalPlaybackUrl;
  final String country;
  final String type; // 🔒 added type parameter
  final Duration refreshLead;
  final Duration watermarkInterval;
  final SecurePlaybackRepository _repository;
  final SecureMediaLoader _mediaLoader;
  final SecureMediaPauser _pausePlayer;
  late final PlaybackAnalyticsCoordinator _analytics;
  SecurePlaybackState _state = SecurePlaybackState.preparingSecurity;
  SecurePlaybackState get state => _state;
  SignedPlaybackResponse? _currentAuthorization;
  String? _sessionId;
  DateTime? _expiresAt;
  WatermarkData? _watermark;
  WatermarkData? get watermark => _watermark;
  String? _errorMessage;
  String? get errorMessage => _errorMessage;
  SecurePlaybackFailure? _failure;
  SecurePlaybackFailure? get failure => _failure;
  Timer? _refreshTimer;
  Timer? _watermarkTimer;
  Future<void>? _refreshRequest;
  Future<void>? _startRequest;
  bool _disposed = false;
  bool _handledPlayer403 = false;

  /// True for movies, short films and series episodes on the main player.
  /// Short-part playback leaves it false and always uses the legacy route.
  final bool completionCountingEligible;

  /// Fixed per watch session: once a session is authorized through one route
  /// it is refreshed through the same route until a new watch starts.
  bool _completionMode = false;
  PlaybackCompletionTracker? _completion;
  PlaybackAttemptInfo? _attempts;
  bool _attemptLimitReached = false;
  String? _attemptLimitMessage;
  Future<void>? _completionStop;

  bool get isCompletionCounting => _completionMode;

  /// Latest attempt counters from a successful completion-route response
  /// (null on the legacy route). Null limits mean the title is unlimited.
  PlaybackAttemptInfo? get attempts => _attempts;

  Future<void> start() {
    return _startRequest ??= _start().whenComplete(() => _startRequest = null);
  }

  Future<void> _start() async {
    if (_disposed) return;
    SecurityDebugLog.event(
      'FLOW',
      'Player controller requested protected playback.',
    );
    if (_attemptLimitReached) {
      // The backend reported the attempt limit; do not request access again.
      await _handleFailure(_attemptLimitException());
      return;
    }
    _setState(SecurePlaybackState.preparingSecurity);
    try {
      _setState(SecurePlaybackState.requestingPlaybackAccess);
      final response = await _authorizeNewWatch();
      if (_disposed) return;
      final secondsUntilExpiry =
          response.expiresAt.difference(DateTime.now().toUtc()).inSeconds;
      SecurityDebugLog.event(
        'FLOW',
        'Playback authorization validated in memory; expires in approximately $secondsUntilExpiry seconds.',
      );
      _applySession(response);
      _analytics.bindSession(response.sessionId);
      _setState(SecurePlaybackState.initializingPlayer);
      SecurityDebugLog.event(
        'PLAYER',
        'Calling the media loader with the normalized platform authorization.',
      );
      final restored = await _mediaLoader(response, isRefresh: false);
      if (_disposed) return;
      SecurityDebugLog.event(
        'PLAYER',
        'Signed media source initialized; playing=${restored.isPlaying}.',
      );
      _setState(restored.isPlaying
          ? SecurePlaybackState.playing
          : SecurePlaybackState.ready);
      _analytics.onPlayingChanged(restored.isPlaying);
      _scheduleRefresh();
      await _refreshWatermark();
      _watermarkTimer?.cancel();
      _watermarkTimer = Timer.periodic(
        watermarkInterval,
        (_) => unawaited(_refreshWatermark()),
      );
    } on SecurePlaybackException catch (error) {
      SecurityDebugLog.event(
        'ERROR',
        'Secure startup failed with category ${error.failure.name}.',
      );
      await _analytics.stopCurrentSession();
      await _handleFailure(error);
    } catch (error, stackTrace) {
      SecurityDebugLog.exception(
        'SECURE_STARTUP',
        error,
        stackTrace,
      );
      SecurityDebugLog.event(
        'ERROR',
        'Secure startup failed with an unexpected error; sanitized details are in HTTP_DIAGNOSTIC.',
      );
      await _analytics.stopCurrentSession();
      await _handleFailure(SecurePlaybackException(
        SecurePlaybackFailure.invalidResponse,
        appL10n().msgSecurePlaybackNotPrepared,
      ));
    }
  }

  /// Chooses the authorization route for a new watch. Completion counting is
  /// used only when this player is eligible and the route switch is on; it
  /// falls back to the unchanged legacy request only before any completion
  /// session exists (feature disabled or duration unavailable).
  Future<SignedPlaybackResponse> _authorizeNewWatch() async {
    _completion?.flush();
    _completion = null;
    _completionStop = null;
    _completionMode = false;
    if (completionCountingEligible && PlaybackCompletionFeature.isEnabled) {
      try {
        final response =
            await _repository.createCompletionSignedPlaybackSession(
          contentId: contentId,
          country: country,
          type: type,
        );
        final identity = await _repository.identity;
        _completionMode = true;
        _attempts = response.attempts;
        _completion = PlaybackCompletionTracker(
          sessionId: response.sessionId,
          deviceId: identity.deviceId,
          contentId: contentId,
          sender: (sessionId, body) => _repository.sendCompletionProgress(
            sessionId: sessionId,
            body: body,
          ),
          onAttempts: _onAttemptsUpdated,
          onTerminated: _onCompletionTerminated,
        );
        SecurityDebugLog.event(
          'COMPLETION',
          'Completion-counted session authorized; $_attempts.',
        );
        return response;
      } on SecurePlaybackException catch (error) {
        if (error.code == playbackCompletionDisabledCode) {
          PlaybackCompletionFeature.disableForRun();
        } else if (error.code == playbackDurationUnavailableCode ||
            error.statusCode == 422) {
          SecurityDebugLog.event(
            'COMPLETION',
            'Backend media duration unavailable for contentId=$contentId; using legacy authorization for this watch.',
          );
        } else {
          if (error.code == playbackCompletionLimitReachedCode) {
            _attemptLimitReached = true;
            _attemptLimitMessage = error.userMessage;
          }
          rethrow;
        }
      }
    }
    return _repository.createSignedPlaybackSession(
      contentId: contentId,
      playbackUrl: originalPlaybackUrl,
      country: country,
      type: type,
    );
  }

  void _onAttemptsUpdated(PlaybackAttemptInfo attempts) {
    if (_disposed) return;
    _attempts = attempts;
    notifyListeners();
  }

  void _onCompletionTerminated(
    PlaybackCompletionTermination reason,
    SecurePlaybackException? error,
  ) {
    if (_disposed) return;
    switch (reason) {
      case PlaybackCompletionTermination.featureDisabled:
        PlaybackCompletionFeature.disableForRun();
        break;
      case PlaybackCompletionTermination.limitReached:
        _attemptLimitReached = true;
        _attemptLimitMessage = error?.userMessage;
        break;
      case PlaybackCompletionTermination.sessionNotFound:
      case PlaybackCompletionTermination.sessionInactive:
      case PlaybackCompletionTermination.durationUnavailable:
      case PlaybackCompletionTermination.rejected:
        break;
    }
  }

  SecurePlaybackException _attemptLimitException() => SecurePlaybackException(
        SecurePlaybackFailure.accessDenied,
        _attemptLimitMessage ?? appL10n().sysPlaybackNotAllowed,
        statusCode: 403,
        code: playbackCompletionLimitReachedCode,
      );

  /// Player position updates for completion counting. [isPlaying] must be
  /// false while paused or buffering. No-op on the legacy route.
  void onPlaybackPosition(Duration position, {required bool isPlaying}) {
    if (_disposed ||
        !_completionMode ||
        _state == SecurePlaybackState.refreshingUrl) {
      return;
    }
    _completion?.onPosition(position, isPlaying: isPlaying);
  }

  /// Closes the current watched interval (before a seek or stall).
  void flushCompletionProgress() {
    if (_disposed || !_completionMode) return;
    _completion?.flush();
  }

  /// Genuine end-of-media event. On the completion route the final progress
  /// (completed=true) is acknowledged before PLAYBACK_STOP is sent; on the
  /// legacy route this is exactly [stop].
  Future<void> completePlayback({
    required Duration position,
    required Duration duration,
  }) {
    final tracker = _completion;
    if (!_completionMode || tracker == null) return stop();
    return _completionStop ??= () async {
      await tracker.complete(position: position, duration: duration);
      await _analytics.stopCurrentSession();
    }();
  }

  void onPlayingChanged(bool isPlaying) {
    if (_disposed || _state == SecurePlaybackState.refreshingUrl) return;
    if (!isPlaying && _completionMode) _completion?.flush();
    _setState(
      isPlaying ? SecurePlaybackState.playing : SecurePlaybackState.paused,
    );
    _analytics.onPlayingChanged(isPlaying);
  }

  Future<void> refreshNow() {
    return _refreshRequest ??= _refresh().whenComplete(() {
      _refreshRequest = null;
    });
  }

  Future<void> _refresh() async {
    if (_disposed || _sessionId == null) return;
    if (_completionMode) return _refreshCompletionSession();
    SecurityDebugLog.event(
      'REFRESH',
      'Refreshing signed access while preserving player state.',
    );
    _refreshTimer?.cancel();
    _setState(SecurePlaybackState.refreshingUrl);
    try {
      final response = await _requestRefreshWithRetry();
      if (_disposed) return;
      SecurityDebugLog.event(
        'REFRESH',
        'New signed response validated; replacing the player media source.',
      );
      final restored = await _mediaLoader(response, isRefresh: true);
      if (_disposed) return;
      await _analytics.stopCurrentSession();
      _applySession(response);
      _analytics.bindSession(response.sessionId);
      _setState(restored.isPlaying
          ? SecurePlaybackState.playing
          : SecurePlaybackState.paused);
      _analytics.onPlayingChanged(restored.isPlaying);
      _scheduleRefresh();
      SecurityDebugLog.event(
        'REFRESH',
        'Player state restored and the next refresh was scheduled.',
      );
    } on SecurePlaybackException catch (error) {
      await _pausePlayer();
      await _handleFailure(error);
    } catch (error, stackTrace) {
      SecurityDebugLog.exception(
        'SIGNED_URL_REFRESH',
        error,
        stackTrace,
      );
      await _pausePlayer();
      await _handleFailure(SecurePlaybackException(
        SecurePlaybackFailure.invalidResponse,
        appL10n().msgSecurePlaybackNotRefreshed,
      ));
    }
  }

  Future<SignedPlaybackResponse> _requestRefreshWithRetry() async {
    try {
      return await _repository.createSignedPlaybackSession(
        contentId: contentId,
        playbackUrl: originalPlaybackUrl,
        country: country,
        type: type,
      );
    } on SecurePlaybackException catch (error) {
      if (!error.isTransient || _disposed) rethrow;
      await Future<void>.delayed(const Duration(seconds: 2));
      if (_disposed) rethrow;
      return _repository.createSignedPlaybackSession(
        contentId: contentId,
        playbackUrl: originalPlaybackUrl,
        country: country,
        type: type,
      );
    }
  }

  /// Replaces only the CDN credentials of the current completion session:
  /// same sessionId, no new streaming session, no attempt spent, pending
  /// progress and watched coverage preserved.
  Future<void> _refreshCompletionSession() async {
    final sessionId = _sessionId!;
    final tracker = _completion;
    _refreshTimer?.cancel();
    if (_attemptLimitReached) {
      await _pausePlayer();
      await _handleFailure(_attemptLimitException());
      return;
    }
    final termination = tracker?.termination;
    if (tracker == null ||
        termination == PlaybackCompletionTermination.sessionNotFound ||
        termination == PlaybackCompletionTermination.sessionInactive ||
        termination == PlaybackCompletionTermination.rejected) {
      SecurityDebugLog.event(
        'REFRESH',
        'Completion session is no longer active; it is not refreshed.',
      );
      await _pausePlayer();
      await _handleFailure(SecurePlaybackException(
        SecurePlaybackFailure.notFound,
        appL10n().sysPlaybackContentOrSessionNotFound,
      ));
      return;
    }
    SecurityDebugLog.event(
      'REFRESH',
      'Refreshing CDN credentials of the completion session.',
    );
    tracker.flush();
    _setState(SecurePlaybackState.refreshingUrl);
    try {
      final response = await _requestCompletionRefreshWithRetry(sessionId);
      if (_disposed) return;
      final restored = await _mediaLoader(response, isRefresh: true);
      if (_disposed) return;
      _applySession(response);
      _sessionId = sessionId;
      if (response.attempts != null) _attempts = response.attempts;
      _setState(restored.isPlaying
          ? SecurePlaybackState.playing
          : SecurePlaybackState.paused);
      _analytics.onPlayingChanged(restored.isPlaying);
      _scheduleRefresh();
    } on SecurePlaybackException catch (error) {
      if (error.code == playbackCompletionLimitReachedCode) {
        _attemptLimitReached = true;
        _attemptLimitMessage = error.userMessage;
      }
      await _pausePlayer();
      await _handleFailure(error);
    } catch (error, stackTrace) {
      SecurityDebugLog.exception(
        'COMPLETION_SIGNED_URL_REFRESH',
        error,
        stackTrace,
      );
      await _pausePlayer();
      await _handleFailure(SecurePlaybackException(
        SecurePlaybackFailure.invalidResponse,
        appL10n().msgSecurePlaybackNotRefreshed,
      ));
    }
  }

  Future<SignedPlaybackResponse> _requestCompletionRefreshWithRetry(
    String sessionId,
  ) async {
    Future<SignedPlaybackResponse> request() =>
        _repository.createCompletionSignedPlaybackSession(
          contentId: contentId,
          country: country,
          type: type,
          sessionId: sessionId,
        );
    try {
      return await request();
    } on SecurePlaybackException catch (error) {
      if (!error.isTransient || _disposed) rethrow;
      await Future<void>.delayed(const Duration(seconds: 2));
      if (_disposed) rethrow;
      return request();
    }
  }

  Future<void> handlePlayerHttp403() async {
    if (_disposed || _handledPlayer403) return;
    _handledPlayer403 = true;
    SecurityDebugLog.event(
      'PLAYER',
      'Player reported HTTP 403; starting the single controlled refresh.',
    );
    await refreshNow();
  }

  Future<void> onBackground() async {
    if (_disposed) return;
    if (_completionMode) _completion?.flush();
    await _pausePlayer();
  }

  Future<void> onForeground() async {
    if (!_disposed && _completionMode) {
      unawaited(_completion?.resumeDelivery());
    }
    if (_disposed || _currentAuthorization == null || _expiresAt == null) {
      return;
    }
    if (DateTime.now().toUtc().isAfter(_expiresAt!.subtract(refreshLead))) {
      await refreshNow();
    }
  }

  static const Duration minimumRefreshInterval = Duration(seconds: 45);

  static Duration refreshDelay({
    required DateTime expiresAt,
    required DateTime now,
    Duration lead = const Duration(seconds: 60),
  }) {
    final delay = expiresAt.toUtc().difference(now.toUtc()) - lead;
    return delay.isNegative ? Duration.zero : delay;
  }

  void _scheduleRefresh() {
    _refreshTimer?.cancel();
    final expiry = _expiresAt;
    if (_disposed || expiry == null) return;
    final computed =
        refreshDelay(expiresAt: expiry, now: DateTime.now(), lead: refreshLead);
    // Never refresh back-to-back. With a short-lived link or a TV whose clock
    // runs ahead of the server, the computed delay is zero after every
    // refresh, and each refresh rebuilds the player: an endless loop of
    // loader / play / pause. If the link really expires sooner, the player's
    // HTTP 403 triggers handlePlayerHttp403() as before.
    final delay =
        computed < minimumRefreshInterval ? minimumRefreshInterval : computed;
    SecurityDebugLog.event(
      'REFRESH',
      'Next signed-access refresh scheduled in ${delay.inSeconds} seconds.',
    );
    _refreshTimer = Timer(
      delay,
      () => unawaited(refreshNow()),
    );
  }

  Future<void> _refreshWatermark() async {
    if (_disposed) return;
    try {
      SecurityDebugLog.event(
        'WATERMARK',
        'Requesting the current forensic watermark.',
      );
      final value = await _repository.getCurrentWatermark();
      if (_disposed) return;
      _watermark = value;
      SecurityDebugLog.event(
        'WATERMARK',
        'Watermark loaded successfully; protected credential values remain redacted.',
      );
      notifyListeners();
    } catch (error, stackTrace) {
      SecurityDebugLog.exception(
        'WATERMARK_REFRESH',
        error,
        stackTrace,
      );
      SecurityDebugLog.event(
        'WATERMARK',
        'Watermark refresh failed; playback continues.',
      );
      // Watermark refresh failure must not expose data or crash playback.
    }
  }

  void _applySession(SignedPlaybackResponse response) {
    _currentAuthorization = response;
    _sessionId = response.sessionId;
    _expiresAt = response.expiresAt;
    _failure = null;
    _errorMessage = null;
  }

  Future<void> _handleFailure(SecurePlaybackException error) async {
    if (_disposed) return;
    _refreshTimer?.cancel();
    _watermarkTimer?.cancel();
    _refreshTimer = null;
    _watermarkTimer = null;
    _currentAuthorization = null;
    _sessionId = null;
    _expiresAt = null;
    _failure = error.failure;
    _errorMessage = error.userMessage;
    SecurityDebugLog.event(
      'ERROR',
      'Mapped failure ${error.failure.name} to a safe player error state.',
    );
    _setState(error.failure == SecurePlaybackFailure.accessDenied ||
            error.failure == SecurePlaybackFailure.unauthenticated ||
            error.failure == SecurePlaybackFailure.integrityUnavailable ||
            error.failure == SecurePlaybackFailure.unsupportedPlatform
        ? SecurePlaybackState.accessDenied
        : SecurePlaybackState.playbackError);
  }

  void _setState(SecurePlaybackState value) {
    if (_disposed || _state == value) return;
    SecurityDebugLog.state(_state.name, value.name);
    _state = value;
    notifyListeners();
  }

  Future<void> stop() {
    if (_completionMode) {
      // After a genuine completion, PLAYBACK_STOP is sent by
      // completePlayback() once the final progress is acknowledged.
      if (_completionStop != null) return Future<void>.value();
      _completion?.flush();
    }
    return _analytics.stopCurrentSession();
  }

  @override
  void dispose() {
    if (_disposed) return;
    final completionStop = _completionStop;
    if (_completionMode && completionStop == null) _completion?.flush();
    _disposed = true;
    _state = SecurePlaybackState.disposed;
    _refreshTimer?.cancel();
    _watermarkTimer?.cancel();
    _refreshTimer = null;
    _watermarkTimer = null;
    _currentAuthorization = null;
    _sessionId = null;
    _expiresAt = null;
    _watermark = null;
    SecurePlaybackSessionRegistry.instance.remove(this);
    if (completionStop != null) {
      // Keep PLAYBACK_STOP after the final progress acknowledgement.
      unawaited(completionStop.whenComplete(_analytics.dispose));
    } else {
      unawaited(_analytics.dispose());
    }
    super.dispose();
  }
}

class SecurePlaybackSessionRegistry {
  SecurePlaybackSessionRegistry._();
  static final SecurePlaybackSessionRegistry instance =
      SecurePlaybackSessionRegistry._();

  final Set<SecurePlaybackController> _controllers = {};

  void add(SecurePlaybackController controller) => _controllers.add(controller);
  void remove(SecurePlaybackController controller) =>
      _controllers.remove(controller);

  Future<void> stopAll() async {
    final controllers = List<SecurePlaybackController>.from(_controllers);
    await Future.wait(controllers.map((controller) => controller.stop()));
    for (final controller in controllers) {
      controller.dispose();
    }
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:http/http.dart' as http;
import 'package:ott/app/core/utils/content_type.dart';
import 'package:ott/app/core/utils/app_orientation.dart';
import 'package:ott/app/core/network/anti_piracy_api_client.dart';
import 'package:ott/app/core/services/anti_piracy_service.dart';
import 'package:ott/app/core/utils/playback_watch_tracker.dart';
import 'package:ott/app/core/utils/security_debug_log.dart';
import 'package:ott/app/core/services/session_manager.dart';
import 'package:ott/app/provider/secure_playback_controller.dart';
import 'package:ott/data/models/anti_piracy_models.dart';
import 'package:ott/data/models/seriesModel.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart' as native_video;
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:youtube_player_flutter/youtube_player_flutter.dart' as youtube;

import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/widgets/playback_watermark_overlay.dart';
import 'package:ott/app/widgets/show_toast.dart';
import 'package:ott/app/widgets/video_skip_controls.dart';
import 'package:ott/data/models/content.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';
import '../../../provider/offline_download_provider.dart';
import '../../../provider/playMediaProvider.dart';

String? _extractYoutubeId(String urlOrId) {
  final value = urlOrId.trim();
  if (value.isEmpty) return null;

  final converted = youtube.YoutubePlayer.convertUrlToId(value);
  if (converted != null && converted.isNotEmpty) return converted;

  final looksLikeVideoId = RegExp(r'^[a-zA-Z0-9_-]{11}$').hasMatch(value);
  return looksLikeVideoId ? value : null;
}

String _resolvePlaybackCountryCode() {
  final countryCode =
      WidgetsBinding.instance.platformDispatcher.locale.countryCode;
  final normalized = countryCode?.trim().toUpperCase();
  if (normalized != null && RegExp(r'^[A-Z]{2}$').hasMatch(normalized)) {
    return normalized;
  }
  return 'IN';
}

const Duration _nativeNetworkInitializeTimeout = Duration(seconds: 12);
const Duration _mediaKitOpenTimeout = Duration(seconds: 25);

class _SeekDirectionFlash extends StatefulWidget {
  const _SeekDirectionFlash({required this.visible, required this.forward});

  final bool visible;
  final bool forward;

  @override
  State<_SeekDirectionFlash> createState() => _SeekDirectionFlashState();
}

class _SeekDirectionFlashState extends State<_SeekDirectionFlash>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    if (widget.visible) _controller.repeat();
  }

  @override
  void didUpdateWidget(covariant _SeekDirectionFlash oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!widget.visible && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget _travellingChevrons() {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final chevrons = List.generate(3, (i) {
          final t = (_controller.value + i / 3) % 1.0;
          final opacity = (1 - (2 * t - 1).abs()).clamp(0.15, 1.0);
          final dx = (widget.forward ? 1 : -1) * (t * 8 - 4);
          return Opacity(
            opacity: opacity,
            child: Transform.translate(
              offset: Offset(dx, 0),
              child: Icon(
                widget.forward
                    ? Icons.chevron_right_rounded
                    : Icons.chevron_left_rounded,
                color: Colors.white,
                size: 24,
                shadows: _shadows,
              ),
            ),
          );
        });
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: widget.forward ? chevrons : chevrons.reversed.toList(),
        );
      },
    );
  }

  static const List<Shadow> _shadows = [
    Shadow(color: Colors.black87, blurRadius: 8, offset: Offset(0, 1)),
    Shadow(color: Colors.black54, blurRadius: 3),
  ];

  @override
  Widget build(BuildContext context) {
    const label = Text(
      '10',
      style: TextStyle(
        color: Colors.white,
        fontSize: 22,
        fontWeight: FontWeight.w800,
        shadows: _shadows,
      ),
    );

    return AnimatedOpacity(
      opacity: widget.visible ? 1 : 0,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      child: AnimatedScale(
        scale: widget.visible ? 1 : 0.6,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutBack,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: widget.forward
              ? [label, const SizedBox(width: 2), _travellingChevrons()]
              : [_travellingChevrons(), const SizedBox(width: 2), label],
        ),
      ),
    );
  }
}

class PlayMediaPage extends StatefulWidget {
  final Content? content;
  final int? seasonIndex;
  final int? episodeIndex;
  final List<SeasonEntity>? seasons;
  final String videoUrl;

  const PlayMediaPage({
    super.key,
    required this.videoUrl,
    this.content,
    this.seasonIndex,
    this.episodeIndex,
    this.seasons,
  });

  @override
  State<PlayMediaPage> createState() => _PlayMediaPageState();
}

class _PlayMediaPageState extends State<PlayMediaPage>
    with WidgetsBindingObserver {
  Player? _player;
  VideoController? _videoController;
  native_video.VideoPlayerController? _nativeNetworkPlayer;
  youtube.YoutubePlayerController? _youtubeController;
  final List<StreamSubscription<dynamic>> _playerSubscriptions = [];
  Timer? _progressTimer;

  bool _loading = true;
  bool _hasPlaybackError = false;
  bool _handlingEnd = false;

  /// Movie id, or the episode id for series; follows Play Next.
  int? _viewMediaId;

  /// View API at 75% actually watched; 100% completion detection. Each fires
  /// once per playback session (see PlaybackWatchTracker).
  late final PlaybackWatchTracker _watchTracker = PlaybackWatchTracker(
    onViewThreshold: _recordView,
    onFullyWatched: _onFullyWatched,
    log: (tag, message) {
      if (kDebugMode) debugPrint('[$tag] mediaId=$_viewMediaId $message');
    },
  );
  Duration _lastSavedPosition = Duration.zero;
  bool _wakelockEnabled = false;
  bool _isDisposed = false;
  bool _isExiting = false;
  int _setupToken = 0;
  bool _isOfflinePlayback = false;
  String? _playbackMessage;
  String? _currentRemotePlaybackUrl;
  SecurePlaybackController? _securePlaybackController;
  bool _handlingSecureAuthenticationFailure = false;
  Duration? _lastLoggedDuration;
  bool _showResumeBanner = false;
  String? _resumedTimeText;
  Timer? _resumeBannerTimer;
  bool _showForwardIndicator = false;
  bool _showBackwardIndicator = false;
  Timer? _seekIndicatorTimer;
  final bool _isMicMuted = false;
  double _playbackSpeed = 1.0;
  bool _controlsVisible = true;
  bool _isSliding = false;
  Timer? _hideControlsTimer;
  int? _currentSeasonId;
  int? _currentEpisodeId;

  static const Duration _controlsHideDelay = Duration(seconds: 3);

  void _scheduleHideControls() {
    _hideControlsTimer?.cancel();
    if (_isSliding) return;
    _hideControlsTimer = Timer(_controlsHideDelay, () {
      if (!mounted || _isSliding) return;
      setState(() => _controlsVisible = false);
    });
  }

  void _toggleControlsVisibility() {
    if (!mounted) return;
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) {
      _scheduleHideControls();
    } else {
      _hideControlsTimer?.cancel();
    }
  }

  void _revealControls() {
    if (mounted && !_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleHideControls();
  }

  static const List<double> _speedOptions = [
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
  ];

  void _triggerResumeBanner(int seconds) {
    if (seconds <= 10) return;
    final duration = Duration(seconds: seconds);
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final secs = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    final formatted = duration.inHours > 0
        ? '${duration.inHours}:$minutes:$secs'
        : '$minutes:$secs';
    _resumeBannerTimer?.cancel();
    if (mounted) {
      setState(() {
        _resumedTimeText = formatted;
        _showResumeBanner = true;
      });
    }
    _resumeBannerTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showResumeBanner = false);
    });
  }

  bool get _isSeries =>
      widget.content?.type?.toLowerCase() == "series" &&
      widget.seasons != null &&
      widget.episodeIndex != null;

  bool get _canUseNativeSignedUrlPlayer =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  bool get _hasReadyPlayerSurface =>
      _youtubeController != null ||
      (_nativeNetworkPlayer?.value.isInitialized ?? false) ||
      (_player != null && _videoController != null);

  @override
  void initState() {
    super.initState();
    _currentSeasonId = widget.seasonIndex;
    _currentEpisodeId = widget.episodeIndex;
    _viewMediaId = _isSeries ? widget.episodeIndex : widget.content?.id;
    SecurityDebugLog.event(
      'ROUTE',
      'PlayMediaPage.initState reached from the Watch Movie route.',
    );
    WidgetsBinding.instance.addObserver(this);
    unawaited(AntiPiracyService.instance.enableScreenProtection());
    unawaited(_startFullscreenPlayback());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_player?.pause());
      unawaited(_nativeNetworkPlayer?.pause());
      _youtubeController?.pause();
      unawaited(_securePlaybackController?.onBackground());
      _saveProgress();
    } else if (state == AppLifecycleState.resumed) {
      unawaited(_securePlaybackController?.onForeground());
    }
  }

  Future<void> _enterLandscapePlayback() async {
    // Opens in landscape as before; rotation is allowed on this page only.
    await AppOrientation.enterPlayer(this, landscapeFirst: true);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  Future<void> _restorePortraitPlayback() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    // Portrait-only again once no other player page is open.
    await AppOrientation.exitPlayer(this);
    await AntiPiracyService.instance.disableScreenProtection();
  }

  Future<void> _startFullscreenPlayback() async {
    SecurityDebugLog.event(
      'FLOW',
      'Fullscreen player startup began.',
    );
    try {
      await _enterLandscapePlayback();
      SecurityDebugLog.event(
        'PLAYER',
        'Landscape fullscreen mode was enabled.',
      );
    } catch (_) {
      SecurityDebugLog.event(
        'PLAYER',
        'Fullscreen/orientation setup is unavailable; continuing secure playback.',
      );
    }
    if (!mounted || _isDisposed) return;

    SecurityDebugLog.event(
      'FLOW',
      'Calling secure playback preparation.',
    );
    await _preparePlayback();
    // The View API is no longer sent on open: it is sent once 75% of the
    // content has actually been watched (see _watchTracker).
  }

  String get _watchSessionKey =>
      '${_isSeries ? 'episode' : 'movie'}_${_viewMediaId ?? 'unknown'}';

  /// View API: called once per session by _watchTracker at 75% watched.
  void _recordView(PlaybackWatchSnapshot snapshot) {
    final mediaId = _viewMediaId;
    if (mediaId == null || !mounted || _isDisposed) return;
    final provider = context.read<PlayMediaProvider>();
    unawaited(provider.addView(mediaId: mediaId, isSeries: _isSeries).then(
      (ok) {
        if (kDebugMode) {
          debugPrint('[VIEW_API] mediaId=$mediaId response success=$ok');
        }
      },
    ));
  }

  /// 100% watched (end reached after watching the content). The backend has
  /// no separate "number of attempts" endpoint: attempts are tracked in the
  /// signed playback URL response (attemptsUsed / attemptsRemaining), so this
  /// only logs until such an endpoint exists.
  void _onFullyWatched(PlaybackWatchSnapshot snapshot) {
    if (kDebugMode) {
      debugPrint('[NUMBER_OF_ATTEMPTS] mediaId=$_viewMediaId 100% watched; '
          'no client endpoint to call. $snapshot');
    }
  }

  void _feedWatchTracker({
    required Duration position,
    required Duration duration,
    required bool isPlaying,
  }) {
    _watchTracker.onProgress(
      sessionKey: _watchSessionKey,
      position: position,
      duration: duration,
      isPlaying: isPlaying,
    );
  }

  Future<void> _preparePlayback() async {
    SecurityDebugLog.event(
      'FLOW',
      'Resolving the media source before requesting signed access.',
    );
    String sourceUrl = await _resolveOfflineSourceUrl(widget.videoUrl.trim());
    if (!_isSeries &&
        widget.content?.contentUrl != null &&
        widget.content!.contentUrl!.trim().isNotEmpty &&
        (sourceUrl == widget.content?.trailerUrl?.trim() ||
            sourceUrl == widget.content?.teaserUrl?.trim())) {
      SecurityDebugLog.event(
        'FLOW',
        'Trailer URL was supplied to movie player; replacing with the canonical movie content URL.',
      );
      sourceUrl = widget.content!.contentUrl!.trim();
    }
    if (sourceUrl.isEmpty) {
      SecurityDebugLog.event(
        'FLOW',
        'Secure playback stopped because the media source is empty.',
      );
      _showPlaybackError();
      return;
    }

    final youtubeId = _extractYoutubeId(sourceUrl);

    if (youtubeId != null && youtubeId.isNotEmpty) {
      SecurityDebugLog.event(
        'FLOW',
        'External YouTube source identified; using the existing YouTube player path.',
      );
      await _setupYoutubePlayer(youtubeId);
      return;
    }

    if (_isOfflinePlayback) {
      SecurityDebugLog.event(
        'FLOW',
        'Signed API was not called because an existing offline file was selected.',
      );
      // Existing downloaded files are local media and do not have a CloudFront
      // URL to sign. Online protected content always follows the secure flow.
      await _setupPlayer(sourceUrl, playFromFile: true);
      return;
    }

    final contentId = _isSeries ? widget.episodeIndex : widget.content?.id;
    if (contentId == null) {
      SecurityDebugLog.event(
        'FLOW',
        'Signed API was not called because the content ID is missing.',
      );
      _showPlaybackError((lang) => lang.playerContentNotFound);
      return;
    }
    SecurityDebugLog.event(
      'FLOW',
      'Online protected content identified; starting the anti-piracy API flow.',
    );
    await _startSecurePlayback(
      sourceUrl: sourceUrl,
      contentId: contentId.toString(),
    );
  }

  Future<String> _resolveOfflineSourceUrl(String sourceUrl) async {
    if (sourceUrl.isNotEmpty && await _isExistingLocalFile(sourceUrl)) {
      _isOfflinePlayback = true;
      return sourceUrl;
    }

    final content = widget.content;
    if (content == null) {
      _isOfflinePlayback = false;
      return sourceUrl;
    }

    if (!mounted) return sourceUrl;
    final offlinePath =
        await context.read<OfflineDownloadProvider>().getOfflinePath(content);
    if (offlinePath != null &&
        offlinePath.trim().isNotEmpty &&
        await _isExistingLocalFile(offlinePath)) {
      _isOfflinePlayback = true;
      return offlinePath.trim();
    }

    _isOfflinePlayback = false;
    return sourceUrl;
  }

  Future<bool> _isExistingLocalFile(String value) async {
    if (kIsWeb || value.trim().isEmpty) return false;

    final fileUri = Uri.tryParse(value);
    final path = fileUri?.scheme == 'file' ? fileUri!.toFilePath() : value;

    try {
      return File(path).exists();
    } catch (_) {
      return false;
    }
  }

  Future<void> _startSecurePlayback({
    required String sourceUrl,
    required String contentId,
  }) async {
    SecurityDebugLog.event(
      'PLAYER',
      'Protected player route is calling SecurePlaybackController.start().',
    );
    final previous = _securePlaybackController;
    if (previous != null) {
      previous.removeListener(_onSecurePlaybackChanged);
      await previous.stop();
      previous.dispose();
    }
    _currentRemotePlaybackUrl = sourceUrl;
    final playbackType = widget.content!.type!.toLowerCase() == "series"
        ? "EPISODE"
        : widget.content!.type!;
    final normalizedType = playbackType == "EPISODE"
        ? "EPISODE"
        : ContentType.normalize(playbackType);
    final controller = SecurePlaybackController(
        contentId: contentId,
        originalPlaybackUrl: sourceUrl,
        country: _resolvePlaybackCountryCode(),
        mediaLoader: _loadSecureMedia,
        pausePlayer: _pauseActivePlayer,
        type: playbackType,
        // Completion-based attempt counting (behind its own route switch)
        // applies to movies, short films and series episodes (as final_ott).
        completionCountingEligible: !kIsWeb &&
            (normalizedType == 'EPISODE' ||
                normalizedType == ContentType.movie ||
                normalizedType == ContentType.shortFilm));
    _securePlaybackController = controller;
    controller.addListener(_onSecurePlaybackChanged);
    await controller.start();
  }

  void _onSecurePlaybackChanged() {
    if (!mounted || _isDisposed) return;
    final controller = _securePlaybackController;
    if (controller == null) return;
    if (controller.failure == SecurePlaybackFailure.unauthenticated &&
        !_handlingSecureAuthenticationFailure) {
      _handlingSecureAuthenticationFailure = true;
      unawaited(
        SessionManager.instance.handleSessionExpired(
            AppLocalizations.of(context)!.playerSessionExpired),
      );
    }
    setState(() {
      _playbackMessage = controller.errorMessage;
      _hasPlaybackError =
          controller.state == SecurePlaybackState.accessDenied ||
              controller.state == SecurePlaybackState.playbackError;
    });
  }

  Future<SecureMediaRestoreResult> _loadSecureMedia(
    SignedPlaybackResponse authorization, {
    required bool isRefresh,
  }) async {
    final playbackConfig = authorization.toPlaybackConfig();
    SecurityDebugLog.event(
      'PLAYER',
      isRefresh
          ? 'Received refreshed ${playbackConfig.authorizationType}; reinitializing the secure media player.'
          : 'Received ${playbackConfig.authorizationType}; initializing the secure media player now.',
    );
    final playbackUri = Uri.tryParse(playbackConfig.playbackUrl);
    SecurityDebugLog.diagnostic(
      'SIGNED_MEDIA_METADATA validUri=${playbackUri != null} '
      'scheme=${playbackUri?.scheme ?? '<missing>'} '
      'host=${playbackUri?.host ?? '<missing>'} '
      'authorizationType=${playbackConfig.authorizationType} '
      'usesSignedCookies=${playbackConfig.usesSignedCookies} '
      'httpHeaderCount=${playbackConfig.httpHeaders.length} '
      'audioTracks=${playbackConfig.audioTracks.length} '
      'subtitleTracks=${playbackConfig.subtitleTracks.length} '
      'credentialValuesRedacted=true',
    );
    final previous = _player?.state;
    final previousNative = _nativeNetworkPlayer?.value;
    final position =
        previousNative?.position ?? previous?.position ?? Duration.zero;
    final wasPlaying = previousNative?.isPlaying ?? previous?.playing ?? true;
    final volume = previousNative == null
        ? previous?.volume ?? 100
        : previousNative.volume * 100;
    final rate = previousNative?.playbackSpeed ?? previous?.rate ?? 1;
    final audioTrack = previous?.track.audio;
    final subtitleTrack = previous?.track.subtitle;

    await _setupPlayer(
      playbackConfig.playbackUrl,
      httpHeaders: playbackConfig.httpHeaders.isEmpty
          ? null
          : playbackConfig.httpHeaders,
      diagnoseSignedHls: playbackConfig.usesSignedCookies,
      audioTracks: playbackConfig.audioTracks,
      subtitleTracks: playbackConfig.subtitleTracks,
      preferNativeNetworkPlayer:
          playbackConfig.usesSignedUrl && _canUseNativeSignedUrlPlayer,
    );
    final player = _player;
    final nativePlayer = _nativeNetworkPlayer;
    if ((player == null && nativePlayer == null) || _hasPlaybackError) {
      SecurityDebugLog.event(
        'PLAYER',
        'The secure media player could not initialize the signed media source.',
      );
      throw StateError('Secure media initialization failed');
    }

    if (isRefresh) {
      if (nativePlayer != null) {
        if (position > Duration.zero) await nativePlayer.seekTo(position);
        await nativePlayer.setVolume((volume / 100).clamp(0.0, 1.0));
        await nativePlayer.setPlaybackSpeed(rate);
        if (wasPlaying) {
          await nativePlayer.play();
        } else {
          await nativePlayer.pause();
        }
      } else if (player != null) {
        if (position > Duration.zero) await player.seek(position);
        await player.setVolume(volume);
        await player.setRate(rate);
        if (audioTrack != null) await player.setAudioTrack(audioTrack);
        if (subtitleTrack != null) await player.setSubtitleTrack(subtitleTrack);
        if (wasPlaying) {
          await player.play();
        } else {
          await player.pause();
        }
      }
    }
    SecurityDebugLog.event(
      'PLAYER',
      nativePlayer != null
          ? 'AVPlayer accepted the signed-url source; URL credentials remain redacted.'
          : 'media_kit accepted the authorized source; URL and credentials remain redacted.',
    );
    return SecureMediaRestoreResult(
      isPlaying: nativePlayer?.value.isPlaying ?? player!.state.playing,
    );
  }

  Future<void> _pauseActivePlayer() async {
    await _player?.pause();
    await _nativeNetworkPlayer?.pause();
    _youtubeController?.pause();
  }

  void _showPlaybackError([String Function(AppLocalizations lang)? message]) {
    if (!mounted || _isDisposed) return;
    final lang = AppLocalizations.of(context)!;

    setState(() {
      _loading = false;
      _hasPlaybackError = true;
      _playbackMessage =
          message != null ? message(lang) : lang.playerVideoUnavailable;
    });
  }

  Future<void> _setupYoutubePlayer(String videoId) async {
    final token = ++_setupToken;

    final secureController = _securePlaybackController;
    if (secureController != null) {
      secureController.removeListener(_onSecurePlaybackChanged);
      await secureController.stop();
      secureController.dispose();
      _securePlaybackController = null;
    }

    if (mounted) {
      setState(() {
        _loading = true;
        _hasPlaybackError = false;
        _playbackMessage = null;
      });
    }

    _progressTimer?.cancel();
    await _disposePlayer(saveProgress: false);
    _watchTracker.resetAnchor();
    if (_isDisposed || !mounted || token != _setupToken) return;

    final provider = context.read<PlayMediaProvider>();
    final localResumeSeconds = provider.getLocalResume(
      contentId: widget.content!.id!,
      seasonId: _isSeries ? widget.seasonIndex : null,
      episodeId: _isSeries ? widget.episodeIndex : null,
    );
    final backendResumeSeconds = widget.content?.watchedSeconds ?? 0;
    final resumeSeconds = localResumeSeconds > backendResumeSeconds
        ? localResumeSeconds
        : backendResumeSeconds;

    final controller = youtube.YoutubePlayerController(
      initialVideoId: videoId,
      flags: youtube.YoutubePlayerFlags(
        autoPlay: true,
        mute: false,
        loop: false,
        hideControls: true,
        startAt: resumeSeconds > 5 ? resumeSeconds : 0,
      ),
    );

    controller.addListener(() {
      if (_isDisposed || !mounted || token != _setupToken) return;

      final value = controller.value;
      _handlePlayingChanged(value.isPlaying);

      if (value.hasError) {
        SecurityDebugLog.event(
          'PLAYER',
          'YouTube player reported a sanitized playback error.',
        );
        _showPlaybackError((lang) => lang.playerFailedToLoadVideo);
      }

      if (value.playerState == youtube.PlayerState.ended) {
        _handlePlaybackCompleted();
      }

      setState(() {});
    });

    if (_isDisposed || !mounted || token != _setupToken) {
      controller.dispose();
      return;
    }

    _youtubeController = controller;
    controller.setPlaybackRate(_playbackSpeed);
    SecurityDebugLog.event(
      'PLAYER',
      'YouTube player initialized without exposing the source URL.',
    );

    if (mounted && token == _setupToken) {
      setState(() => _loading = false);
      _scheduleHideControls();
    }

    _progressTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _saveProgress(),
    );
  }

  Future<void> _setupPlayer(
    String url, {
    bool playFromFile = false,
    bool diagnoseSignedHls = false,
    Map<String, String>? httpHeaders,
    List<PlaybackTrackInfo> audioTracks = const [],
    List<PlaybackTrackInfo> subtitleTracks = const [],
    bool preferNativeNetworkPlayer = false,
  }) async {
    final token = ++_setupToken;

    if (mounted) {
      setState(() {
        _loading = true;
        _hasPlaybackError = false;
        _playbackMessage = null;
      });
    }

    _progressTimer?.cancel();
    await _disposePlayer(saveProgress: false);
    _watchTracker.resetAnchor();
    if (_isDisposed || !mounted || token != _setupToken) return;

    await Future.delayed(const Duration(milliseconds: 250));
    if (_isDisposed || !mounted || token != _setupToken) return;

    if (kDebugMode && diagnoseSignedHls) {
      await _probeSignedHls(
        url,
        cookieHeader: httpHeaders?['Cookie'],
      );
      if (_isDisposed || !mounted || token != _setupToken) return;
    }

    if (!playFromFile && preferNativeNetworkPlayer) {
      final nativeReady = await _setupNativeNetworkPlayer(
        url,
        httpHeaders: httpHeaders ?? const {},
        token: token,
      );
      if (_isDisposed || !mounted || token != _setupToken) return;
      if (nativeReady) return;
      SecurityDebugLog.event(
        'PLAYER',
        'AVPlayer could not initialize the signed-url source; falling back to media_kit.',
      );
    }

    final player = Player();
    final controller = VideoController(player);

    try {
      // Media.httpHeaders is the supported media_kit API. Configure libmpv as
      // well so native HLS child playlists and segments keep protected headers.
      if (!kIsWeb && !playFromFile && httpHeaders != null) {
        final nativeHeaderFields = httpHeaders.entries
            .map((entry) => '${entry.key}: ${entry.value}')
            .join('\n');
        await (player.platform as dynamic).setProperty(
          'http-header-fields',
          nativeHeaderFields,
        );
        SecurityDebugLog.diagnostic(
          'MEDIA_KIT_NATIVE_PROPERTIES '
          'headers=${httpHeaders.keys.toList()} '
          'cookieHeaderPresent=${httpHeaders['Cookie']?.isNotEmpty == true} '
          'credentialValuesRedacted=true',
        );
      }
      // media_kit is the underlying playback engine; the route keeps the
      // existing fullscreen, resume, continue-watching and auto-next behavior.
      final openFuture = player.open(
        Media(
          playFromFile ? _localFileMediaUri(url) : url,
          httpHeaders: httpHeaders,
        ),
        play: false,
      );
      if (preferNativeNetworkPlayer) {
        await openFuture.timeout(_mediaKitOpenTimeout);
      } else {
        await openFuture;
      }
      await player.setVolume(100);
      await _applySecurePlaybackTracks(
        player,
        audioTracks: audioTracks,
        subtitleTracks: subtitleTracks,
      );
    } catch (error, stackTrace) {
      SecurityDebugLog.exception(
        'MEDIA_KIT_OPEN',
        _sanitizeSecurityText(error),
        stackTrace,
      );
      SecurityDebugLog.event(
        'PLAYER',
        'media_kit initialization failed; sanitized details are in HTTP_DIAGNOSTIC.',
      );
      await player.dispose();
      if (mounted && token == _setupToken) {
        if (playFromFile && widget.content?.id != null) {
          SecurityDebugLog.event(
            'PLAYER',
            'Local downloaded playback failed to initialize; falling back to online protected streaming.',
          );
          _isOfflinePlayback = false;
          await _startSecurePlayback(
            sourceUrl: _currentRemotePlaybackUrl ?? widget.videoUrl.trim(),
            contentId: widget.content!.id.toString(),
          );
          return;
        }
        _showPlaybackError((lang) => lang.playerFailedToLoadVideo);
      }
      return;
    }

    if (_isDisposed || !mounted || token != _setupToken) {
      await player.dispose();
      return;
    }

    _player = player;
    _videoController = controller;
    _bindPlayerStreams(player);
    SecurityDebugLog.event(
      'PLAYER',
      'media_kit open completed and player streams were attached.',
    );

    if (mounted && token == _setupToken) {
      setState(() => _loading = false);
      _scheduleHideControls();
    }

    await _resumeAndPlay(token);
  }

  Future<bool> _setupNativeNetworkPlayer(
    String url, {
    required Map<String, String> httpHeaders,
    required int token,
  }) async {
    if (!_canUseNativeSignedUrlPlayer) return false;

    final uri = Uri.tryParse(url);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      SecurityDebugLog.event(
        'PLAYER',
        'AVPlayer was skipped because the signed-url media URI is invalid.',
      );
      return false;
    }

    SecurityDebugLog.event(
      'PLAYER',
      'Using AVPlayer for iOS signed-url HLS playback.',
    );
    SecurityDebugLog.diagnostic(
      'NATIVE_PLAYER_METADATA validUri=true '
      'scheme=${uri.scheme} '
      'host=${uri.host} '
      'queryPresent=${uri.hasQuery} '
      'httpHeaderCount=${httpHeaders.length} '
      'credentialValuesRedacted=true',
    );

    final controller = native_video.VideoPlayerController.networkUrl(
      uri,
      formatHint: _looksLikeHlsUri(uri) ? native_video.VideoFormat.hls : null,
      httpHeaders: httpHeaders,
      videoPlayerOptions: native_video.VideoPlayerOptions(
        mixWithOthers: false,
      ),
    );

    var lastBuffering = false;
    var completionReported = false;
    var errorReported = false;

    void listener() {
      if (_isDisposed || !mounted || token != _setupToken) return;

      final value = controller.value;
      _handlePlayingChanged(value.isPlaying);

      if (value.isInitialized && value.duration != _lastLoggedDuration) {
        _lastLoggedDuration = value.duration;
        SecurityDebugLog.event(
          'PLAYER',
          'Native media duration updated to ${value.duration.inMilliseconds} ms.',
        );
      }

      if (value.isBuffering != lastBuffering) {
        lastBuffering = value.isBuffering;
        if (value.isBuffering) {
          _securePlaybackController?.flushCompletionProgress();
        }
        SecurityDebugLog.event(
          'PLAYER',
          'AVPlayer buffering=${value.isBuffering} positionMs=${value.position.inMilliseconds}.',
        );
      }

      if (value.hasError && !errorReported) {
        errorReported = true;
        final description = value.errorDescription ?? 'Native player error';
        SecurityDebugLog.exception(
          'NATIVE_PLAYER_STREAM',
          _sanitizeSecurityText(description),
        );
        final isForbidden = description.contains('403');
        if (isForbidden && _securePlaybackController != null) {
          unawaited(_securePlaybackController!.handlePlayerHttp403());
        } else {
          _showPlaybackError((lang) => lang.playerFailedToLoadVideo);
        }
      }

      if (value.isCompleted && !completionReported) {
        completionReported = true;
        SecurityDebugLog.event('PLAYER', 'AVPlayer reported completion.');
        _handlePlaybackCompleted();
      }

      _handlePositionChanged();
      if (mounted) setState(() {});
    }

    controller.addListener(listener);
    try {
      await controller.initialize().timeout(_nativeNetworkInitializeTimeout);
      await controller.setLooping(false);
      await controller.setVolume(1.0);
    } catch (error, stackTrace) {
      SecurityDebugLog.exception(
        'NATIVE_PLAYER_INITIALIZE',
        _sanitizeSecurityText(error),
        stackTrace,
      );
      controller.removeListener(listener);
      await controller.dispose();
      return false;
    }

    if (_isDisposed || !mounted || token != _setupToken) {
      controller.removeListener(listener);
      await controller.dispose();
      return false;
    }

    _nativeNetworkPlayer = controller;
    SecurityDebugLog.event(
      'PLAYER',
      'AVPlayer initialization completed for the signed-url source.',
    );

    if (mounted && token == _setupToken) {
      setState(() => _loading = false);
      _scheduleHideControls();
    }

    await _resumeAndPlay(token);
    return true;
  }

  Future<void> _applySecurePlaybackTracks(
    Player player, {
    required List<PlaybackTrackInfo> audioTracks,
    required List<PlaybackTrackInfo> subtitleTracks,
  }) async {
    final hlsAudioTracks = audioTracks.where((track) => track.isHls).toList();
    final vttSubtitleTracks =
        subtitleTracks.where((track) => track.isVtt).toList();
    if (hlsAudioTracks.isNotEmpty) {
      final track = hlsAudioTracks.first;
      await player.setAudioTrack(
        AudioTrack.uri(
          track.url,
          title: track.label.isEmpty ? null : track.label,
          language: track.language.isEmpty ? null : track.language,
        ),
      );
    }
    if (vttSubtitleTracks.isNotEmpty) {
      final track = vttSubtitleTracks.first;
      await player.setSubtitleTrack(
        SubtitleTrack.uri(
          track.url,
          title: track.label.isEmpty ? null : track.label,
          language: track.language.isEmpty ? null : track.language,
        ),
      );
    }
    SecurityDebugLog.diagnostic(
      'SECURE_TRACKS appliedAudio=${hlsAudioTracks.isNotEmpty} '
      'appliedSubtitle=${vttSubtitleTracks.isNotEmpty} '
      'ignoredAudio=${audioTracks.length - hlsAudioTracks.length} '
      'ignoredSubtitle=${subtitleTracks.length - vttSubtitleTracks.length} '
      'trackUrlsRedacted=true',
    );
  }

  Future<void> _probeSignedHls(
    String playbackUrl, {
    required String? cookieHeader,
  }) async {
    final uri = Uri.tryParse(playbackUrl);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      SecurityDebugLog.event(
        'HLS_PROBE',
        'Signed media URL is not a valid HTTPS URL.',
      );
      return;
    }

    SecurityDebugLog.event(
      'HLS_PROBE',
      'Requesting the top-level HLS resource with redacted CloudFront cookies before media_kit opens it.',
    );
    if (cookieHeader == null || cookieHeader.isEmpty) {
      SecurityDebugLog.event(
        'HLS_PROBE',
        'CloudFront cookie header is missing; the protected request was not sent.',
      );
      return;
    }
    try {
      final response = await http.get(
        uri,
        headers: {
          'Accept': 'application/vnd.apple.mpegurl, application/x-mpegURL, */*',
          'Range': 'bytes=0-65535',
          'Cookie': cookieHeader,
        },
      ).timeout(const Duration(seconds: 10));
      final contentType = response.headers['content-type'] ?? '<missing>';
      final cloudFrontResult = response.headers['x-cache'] ?? '<missing>';
      SecurityDebugLog.diagnostic(
        'HLS_PROBE_RESPONSE status=${response.statusCode} '
        'contentType=$contentType bytes=${response.bodyBytes.length} '
        'cloudFrontXCache=$cloudFrontResult',
      );

      if (response.statusCode < 200 || response.statusCode >= 300) {
        final errorBody = utf8.decode(
          response.bodyBytes.take(2048).toList(growable: false),
          allowMalformed: true,
        );
        SecurityDebugLog.exception(
          'HLS_PROBE_HTTP_${response.statusCode}',
          errorBody.isEmpty
              ? 'CloudFront returned an empty error body.'
              : _sanitizeSecurityText(errorBody),
        );
        return;
      }

      final playlist = utf8.decode(response.bodyBytes, allowMalformed: true);
      final isHls = playlist.trimLeft().startsWith('#EXTM3U');
      final mediaUris = playlist
          .split(RegExp(r'\r?\n'))
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty && !line.startsWith('#'))
          .toList(growable: false);
      var relativeUris = 0;
      var absoluteUris = 0;
      for (final value in mediaUris) {
        final child = Uri.tryParse(value);
        if (child == null) continue;
        if (child.hasScheme) {
          absoluteUris++;
        } else {
          relativeUris++;
        }
      }
      SecurityDebugLog.diagnostic(
        'HLS_PLAYLIST_CHECK validM3u8=$isHls childUriCount=${mediaUris.length} '
        'relativeChildUris=$relativeUris absoluteChildUris=$absoluteUris '
        'cookieAuthorizationApplied=true',
      );
    } catch (error, stackTrace) {
      SecurityDebugLog.exception(
        'HLS_PROBE_NETWORK',
        _sanitizeSecurityText(error),
        stackTrace,
      );
    }
  }

  String _sanitizeSecurityText(Object? value) {
    var text = value?.toString() ?? '';
    if (text.isEmpty) return text;
    text = text.replaceAllMapped(
      RegExp(r'''https?://[^\s'")<>]+'''),
      (match) {
        final uri = Uri.tryParse(match.group(0)!);
        if (uri == null) return '<redacted-url>';
        return uri
            .replace(query: uri.hasQuery ? '<redacted>' : null)
            .toString();
      },
    );
    text = text.replaceAllMapped(
      RegExp(
        r'CloudFront-(Policy|Signature|Key-Pair-Id)=[^\s;]+',
        caseSensitive: false,
      ),
      (match) => 'CloudFront-${match.group(1)}=<redacted>',
    );
    text = text.replaceAll(
      RegExp(r'Cookie:\s*[^\r\n]+', caseSensitive: false),
      'Cookie: <redacted>',
    );
    return text;
  }

  void _bindPlayerStreams(Player player) {
    _playerSubscriptions
      ..add(player.stream.playing.listen((isPlaying) {
        _handlePlayingChanged(isPlaying);
        if (mounted) setState(() {});
      }))
      ..add(player.stream.position.listen((_) => _handlePositionChanged()))
      ..add(player.stream.duration.listen((_) {
        final duration = player.state.duration;
        if (duration != _lastLoggedDuration) {
          _lastLoggedDuration = duration;
          SecurityDebugLog.event(
            'PLAYER',
            'Media duration updated to ${duration.inMilliseconds} ms.',
          );
        }
        if (mounted) setState(() {});
      }))
      ..add(player.stream.buffering.listen((isBuffering) {
        if (isBuffering) {
          _securePlaybackController?.flushCompletionProgress();
        }
        SecurityDebugLog.event(
          'PLAYER',
          'media_kit buffering=$isBuffering positionMs=${player.state.position.inMilliseconds}.',
        );
      }))
      ..add(player.stream.completed.listen((completed) {
        if (completed) {
          SecurityDebugLog.event('PLAYER', 'media_kit reported completion.');
          _handlePlaybackCompleted();
        }
      }))
      ..add(player.stream.error.listen((error) {
        SecurityDebugLog.exception(
          'MEDIA_KIT_STREAM',
          _sanitizeSecurityText(error),
        );
        final isForbidden = error.toString().contains('403');
        if (isForbidden && _securePlaybackController != null) {
          unawaited(_securePlaybackController!.handlePlayerHttp403());
          return;
        }
        if (mounted) {
          _showPlaybackError((lang) => lang.playerFailedToLoadVideo);
        }
      }));
  }

  Future<void> _resumeAndPlay(int token) async {
    final player = _player;
    final nativePlayer = _nativeNetworkPlayer;
    if ((player == null && nativePlayer == null) || !mounted) return;
    if (_isDisposed || token != _setupToken) return;

    final provider = context.read<PlayMediaProvider>();
    if (nativePlayer != null) {
      await nativePlayer.setVolume(1.0);
      await nativePlayer.setPlaybackSpeed(_playbackSpeed);
    } else {
      await player!.setVolume(100);
      await player.setRate(_playbackSpeed);
    }

    final localResumeSeconds = provider.getLocalResume(
      contentId: widget.content!.id!,
      seasonId: _isSeries ? widget.seasonIndex : null,
      episodeId: _isSeries ? widget.episodeIndex : null,
    );
    final backendResumeSeconds = widget.content?.watchedSeconds ?? 0;
    final resumeSeconds = localResumeSeconds > backendResumeSeconds
        ? localResumeSeconds
        : backendResumeSeconds;

    if (resumeSeconds > 5) {
      final resumePosition = Duration(seconds: resumeSeconds);
      if (nativePlayer != null) {
        await nativePlayer.seekTo(resumePosition);
      } else {
        await player!.seek(resumePosition);
      }
      _triggerResumeBanner(resumeSeconds);
    }

    if (nativePlayer != null) {
      SecurityDebugLog.event(
        'PLAYER',
        'Requesting AVPlayer play at positionMs=${nativePlayer.value.position.inMilliseconds}.',
      );
      await nativePlayer.play();
      SecurityDebugLog.event(
        'PLAYER',
        'AVPlayer play returned playing=${nativePlayer.value.isPlaying} buffering=${nativePlayer.value.isBuffering}.',
      );
    } else {
      SecurityDebugLog.event(
        'PLAYER',
        'Requesting media_kit play at positionMs=${player!.state.position.inMilliseconds}.',
      );
      await player.play();
      SecurityDebugLog.event(
        'PLAYER',
        'media_kit play returned playing=${player.state.playing} buffering=${player.state.buffering}.',
      );
    }
    if (_isDisposed || token != _setupToken) return;

    _progressTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _saveProgress(),
    );
  }

  void _handlePlayingChanged(bool isPlaying) {
    if (_isDisposed || !mounted) return;

    _securePlaybackController?.onPlayingChanged(isPlaying);

    if (isPlaying && !_wakelockEnabled) {
      WakelockPlus.enable();
      _wakelockEnabled = true;
    } else if (!isPlaying && _wakelockEnabled) {
      WakelockPlus.disable();
      _wakelockEnabled = false;
    }
  }

  void _handlePositionChanged() {
    if (_isDisposed || !mounted || _handlingEnd) return;

    final nativeValue = _nativeNetworkPlayer?.value;
    if (nativeValue != null && nativeValue.isInitialized) {
      _feedWatchTracker(
        position: nativeValue.position,
        duration: nativeValue.duration,
        isPlaying: nativeValue.isPlaying && !nativeValue.isBuffering,
      );
      _securePlaybackController?.onPlaybackPosition(
        nativeValue.position,
        isPlaying: nativeValue.isPlaying && !nativeValue.isBuffering,
      );
      if (nativeValue.isPlaying &&
          (nativeValue.position - _lastSavedPosition).inSeconds >= 15) {
        _saveProgress();
      }

      if (!nativeValue.isPlaying &&
          nativeValue.position > Duration.zero &&
          nativeValue.position != _lastSavedPosition) {
        _saveProgress();
      }

      if (mounted) setState(() {});
      return;
    }

    if (_player == null) return;

    final state = _player!.state;
    _feedWatchTracker(
      position: state.position,
      duration: state.duration,
      isPlaying: state.playing && !state.buffering,
    );
    _securePlaybackController?.onPlaybackPosition(
      state.position,
      isPlaying: state.playing && !state.buffering,
    );

    if (state.playing &&
        (state.position - _lastSavedPosition).inSeconds >= 15) {
      _saveProgress();
    }

    if (!state.playing &&
        state.position > Duration.zero &&
        state.position != _lastSavedPosition) {
      _saveProgress();
    }

    if (mounted) setState(() {});
  }

  void _handlePlaybackCompleted() {
    final nativeValue = _nativeNetworkPlayer?.value;
    final duration = nativeValue?.isInitialized == true
        ? nativeValue!.duration
        : _player?.state.duration;
    if (duration != null && duration > Duration.zero) {
      _watchTracker.onCompleted(
        sessionKey: _watchSessionKey,
        position: duration,
        duration: duration,
      );
    }
    // Legacy route: identical to stop(). Completion route: the final progress
    // (completed=true) is acknowledged before PLAYBACK_STOP; seeking to the
    // end is not reported as a completion.
    unawaited(_securePlaybackController?.completePlayback(
      position: (nativeValue?.isInitialized == true
              ? nativeValue!.position
              : _player?.state.position) ??
          Duration.zero,
      duration: duration ?? Duration.zero,
    ));
    if (_handlingEnd || !_isSeries) return;
    _handlingEnd = true;
    unawaited(_playNextEpisode());
  }

  Future<void> _saveProgressAsync({bool force = false}) async {
    if (widget.content?.id == null) return;

    final nativeValue = _nativeNetworkPlayer?.value;
    final nativePosition =
        nativeValue?.isInitialized == true ? nativeValue!.position : null;
    final nativeDuration =
        nativeValue?.isInitialized == true ? nativeValue!.duration : null;
    final position = _youtubeController?.value.position ??
        nativePosition ??
        _player?.state.position;
    final duration = _youtubeController?.value.metaData.duration ??
        nativeDuration ??
        _player?.state.duration;

    if (position == null || duration == null) return;

    if (duration.inSeconds == 0) return;

    _lastSavedPosition = position;

    final activeEpisodeId = _currentEpisodeId ?? widget.episodeIndex;
    final activeSeasonId = _currentSeasonId ?? widget.seasonIndex;

    String? episodeTitle;
    int? episodeNumber;
    int? seasonNumber;
    String? episodePosterUrl;
    final seriesTitle = widget.content?.title;

    if (_isSeries && widget.seasons != null) {
      for (final s in widget.seasons!) {
        for (final ep in s.episodes) {
          if (ep.episodeId == activeEpisodeId) {
            episodeTitle = ep.title;
            episodeNumber = ep.episodeNumber;
            seasonNumber = s.seasonNumber;
            episodePosterUrl = ep.posterUrl;
            break;
          }
        }
        if (episodeTitle != null) break;
      }
    }

    episodeTitle ??= widget.content?.episodeTitle;
    episodeNumber ??= widget.content?.episodeNumber;
    seasonNumber ??= widget.content?.seasonNumber;
    episodePosterUrl ??= widget.content?.episodePosterUrl;

    final playMediaProvider = context.read<PlayMediaProvider>();
    await playMediaProvider.saveLocalResume(
      contentId: widget.content!.id!,
      seasonId: _isSeries ? activeSeasonId : null,
      episodeId: _isSeries ? activeEpisodeId : null,
      episodeTitle: _isSeries ? episodeTitle : null,
      episodeNumber: _isSeries ? episodeNumber : null,
      seasonNumber: _isSeries ? seasonNumber : null,
      episodePosterUrl: _isSeries ? episodePosterUrl : null,
      seriesTitle: _isSeries ? seriesTitle : null,
      seconds: position.inSeconds,
      totalDuration: duration.inSeconds,
    );

    try {
      await playMediaProvider
          .saveContinueWatching(
            contentId: widget.content!.id!,
            seasonId: _isSeries ? activeSeasonId : null,
            episodeId: _isSeries ? activeEpisodeId : null,
            episodeTitle: _isSeries ? episodeTitle : null,
            episodeNumber: _isSeries ? episodeNumber : null,
            seasonNumber: _isSeries ? seasonNumber : null,
            episodePosterUrl: _isSeries ? episodePosterUrl : null,
            seriesTitle: _isSeries ? seriesTitle : null,
            position: position,
            duration: duration,
            force: force,
          )
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  void _saveProgress() {
    unawaited(_saveProgressAsync());
  }

  Future<void> _playNextEpisode() async {
    if (!_isSeries ||
        widget.seasons == null ||
        widget.seasonIndex == null ||
        widget.episodeIndex == null) {
      return;
    }

    final provider = context.read<PlayMediaProvider>();

    final next = provider.getNextEpisode(
      seasons: widget.seasons!,
      seasonId: widget.seasonIndex!,
      episodeId: widget.episodeIndex!,
    );

    if (next == null) {
      if (mounted) Navigator.pop(context);
      return;
    }

    _handlingEnd = false;
    // New episode = new view session.
    _viewMediaId = next.episodeId;
    final nextUrl = next.videoUrl?.trim() ?? "";
    if (nextUrl.isEmpty) {
      _showPlaybackError();
      return;
    }

    final youtubeId = _extractYoutubeId(nextUrl);
    if (youtubeId != null && youtubeId.isNotEmpty) {
      await _setupYoutubePlayer(youtubeId);
    } else {
      await _startSecurePlayback(
        sourceUrl: nextUrl,
        contentId: next.episodeId.toString(),
      );
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _setupToken++;
    _hideControlsTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    final secureController = _securePlaybackController;
    secureController?.removeListener(_onSecurePlaybackChanged);
    secureController?.dispose();
    _securePlaybackController = null;
    _disposePlayerSync(saveProgress: true);
    unawaited(_restorePortraitPlayback());
    super.dispose();
  }

  Future<void> _disposePlayer({bool saveProgress = true}) async {
    if (saveProgress) {
      await _saveProgressAsync(force: true);
    }
    _progressTimer?.cancel();
    _progressTimer = null;

    for (final subscription in _playerSubscriptions) {
      await subscription.cancel();
    }
    _playerSubscriptions.clear();

    final player = _player;
    final nativePlayer = _nativeNetworkPlayer;
    final youtubeController = _youtubeController;
    _player = null;
    _videoController = null;
    _nativeNetworkPlayer = null;
    _youtubeController = null;

    if (player != null) {
      try {
        await player.pause();
      } catch (_) {}
      try {
        await player.setVolume(0);
      } catch (_) {}
      await player.dispose();
    }

    if (nativePlayer != null) {
      try {
        await nativePlayer.pause();
      } catch (_) {}
      await nativePlayer.dispose();
    }

    youtubeController?.pause();
    youtubeController?.dispose();

    if (_wakelockEnabled) {
      WakelockPlus.disable();
      _wakelockEnabled = false;
    }
  }

  void _disposePlayerSync({bool saveProgress = true}) {
    if (saveProgress) {
      _saveProgress();
    }
    _progressTimer?.cancel();
    _progressTimer = null;

    for (final subscription in _playerSubscriptions) {
      unawaited(subscription.cancel());
    }
    _playerSubscriptions.clear();

    final player = _player;
    final nativePlayer = _nativeNetworkPlayer;
    final youtubeController = _youtubeController;
    _player = null;
    _videoController = null;
    _nativeNetworkPlayer = null;
    _youtubeController = null;

    if (player != null) {
      try {
        player.pause();
      } catch (_) {}
      try {
        player.setVolume(0);
      } catch (_) {}
      player.dispose();
    }

    if (nativePlayer != null) {
      try {
        nativePlayer.pause();
      } catch (_) {}
      unawaited(nativePlayer.dispose());
    }

    youtubeController?.pause();
    youtubeController?.dispose();

    if (_wakelockEnabled) {
      WakelockPlus.disable();
      _wakelockEnabled = false;
    }
  }

  Future<void> _handleExit() async {
    if (_isExiting) return;
    _isExiting = true;
    await _securePlaybackController?.stop();
    await _disposePlayer(saveProgress: true);
    await _restorePortraitPlayback();
    if (mounted) {
      Navigator.pop(context, true);
    }
  }

  KeyEventResult _handleRemoteKey(FocusNode node, KeyEvent event) {
    if (!ResponsiveWidget.isTabletOrTv(context) || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.gameButtonA) {
      _revealControls();
      _togglePlayback();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _revealControls();
      _seekBy(const Duration(seconds: 10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _revealControls();
      _seekBy(const Duration(seconds: -10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack) {
      unawaited(_handleExit());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _setPlaybackSpeed(double rate) async {
    if (mounted) {
      setState(() => _playbackSpeed = rate);
    } else {
      _playbackSpeed = rate;
    }

    final youtubeController = _youtubeController;
    if (youtubeController != null) {
      youtubeController.setPlaybackRate(rate);
      return;
    }

    final nativePlayer = _nativeNetworkPlayer;
    if (nativePlayer != null) {
      await nativePlayer.setPlaybackSpeed(rate);
      return;
    }

    await _player?.setRate(rate);
  }

  String _speedLabel(double rate) {
    final isWhole = rate == rate.roundToDouble();
    final value = isWhole
        ? rate.toStringAsFixed(0)
        : rate.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
    return '${value}x';
  }

  void _showSpeedSelector() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black.withValues(alpha: 0.92),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetContext) {
        final maxHeight = MediaQuery.sizeOf(sheetContext).height * 0.7;
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      AppLocalizations.of(context)!.playerPlaybackSpeed,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(bottom: 8),
                    children: [
                      for (final option in _speedOptions)
                        ListTile(
                          title: Text(
                            _speedLabel(option),
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: option == _playbackSpeed
                                  ? FontWeight.w700
                                  : FontWeight.w400,
                            ),
                          ),
                          trailing: option == _playbackSpeed
                              ? Icon(Icons.check,
                                  color: Theme.of(context).primaryColor)
                              : null,
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            unawaited(_setPlaybackSpeed(option));
                          },
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _speedButton() {
    return Material(
      color: Colors.black.withValues(alpha: 0.25),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: _showSpeedSelector,
        child: SizedBox(
          height: 36,
          width: 36,
          child: Center(
            child: Text(
              _speedLabel(_playbackSpeed),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _togglePlayback() {
    final youtubeController = _youtubeController;
    if (youtubeController != null) {
      if (youtubeController.value.isPlaying) {
        youtubeController.pause();
      } else {
        youtubeController.play();
      }
      return;
    }

    final nativePlayer = _nativeNetworkPlayer;
    if (nativePlayer != null && nativePlayer.value.isInitialized) {
      if (nativePlayer.value.isPlaying) {
        unawaited(nativePlayer.pause());
      } else {
        unawaited(nativePlayer.play());
      }
      return;
    }

    final player = _player;
    if (player != null) {
      unawaited(player.playOrPause());
    }
  }

  void _seekBy(Duration delta) {
    _securePlaybackController?.flushCompletionProgress();
    // _showControls();
    _seekIndicatorTimer?.cancel();
    setState(() {
      if (delta.inSeconds > 0) {
        _showForwardIndicator = true;
        _showBackwardIndicator = false;
      } else {
        _showBackwardIndicator = true;
        _showForwardIndicator = false;
      }
    });
    _seekIndicatorTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) {
        setState(() {
          _showForwardIndicator = false;
          _showBackwardIndicator = false;
        });
      }
    });

    final youtubeController = _youtubeController;
    if (youtubeController != null) {
      final duration = youtubeController.value.metaData.duration;
      youtubeController.seekTo(
        boundedSeekPosition(
          position: youtubeController.value.position,
          duration: duration,
          offset: delta,
        ),
      );
      if (mounted) setState(() {});
      return;
    }

    final nativePlayer = _nativeNetworkPlayer;
    if (nativePlayer != null && nativePlayer.value.isInitialized) {
      final duration = nativePlayer.value.duration;
      unawaited(
        nativePlayer.seekTo(
          boundedSeekPosition(
            position: nativePlayer.value.position,
            duration: duration,
            offset: delta,
          ),
        ),
      );
      if (mounted) setState(() {});
      return;
    }

    final player = _player;
    if (player != null) {
      final duration = player.state.duration;
      unawaited(
        player.seek(
          boundedSeekPosition(
            position: player.state.position,
            duration: duration,
            offset: delta,
          ),
        ),
      );
      if (mounted) setState(() {});
    }
  }

  void _seekTo(Duration position) {
    _securePlaybackController?.flushCompletionProgress();
    final duration = _currentDuration;
    final target = _boundedPosition(position, duration);
    final youtubeController = _youtubeController;
    if (youtubeController != null) {
      youtubeController.seekTo(target);
      if (mounted) setState(() {});
      return;
    }

    final nativePlayer = _nativeNetworkPlayer;
    if (nativePlayer != null && nativePlayer.value.isInitialized) {
      unawaited(nativePlayer.seekTo(target));
      if (mounted) setState(() {});
      return;
    }

    final player = _player;
    if (player != null) {
      unawaited(player.seek(target));
      if (mounted) setState(() {});
    }
  }

  Duration _boundedPosition(Duration position, Duration duration) {
    if (position <= Duration.zero) return Duration.zero;
    if (duration > Duration.zero && position >= duration) return duration;
    return position;
  }

  Duration get _currentPosition {
    final youtubeController = _youtubeController;
    if (youtubeController != null) return youtubeController.value.position;

    final nativeValue = _nativeNetworkPlayer?.value;
    if (nativeValue != null && nativeValue.isInitialized) {
      return nativeValue.position;
    }

    return _player?.state.position ?? Duration.zero;
  }

  Duration get _currentDuration {
    final youtubeController = _youtubeController;
    if (youtubeController != null) {
      return youtubeController.value.metaData.duration;
    }

    final nativeValue = _nativeNetworkPlayer?.value;
    if (nativeValue != null && nativeValue.isInitialized) {
      return nativeValue.duration;
    }

    return _player?.state.duration ?? Duration.zero;
  }

  bool get _isPlaybackPlaying {
    final youtubeController = _youtubeController;
    if (youtubeController != null) return youtubeController.value.isPlaying;

    final nativeValue = _nativeNetworkPlayer?.value;
    if (nativeValue != null && nativeValue.isInitialized) {
      return nativeValue.isPlaying;
    }

    return _player?.state.playing ?? false;
  }

  /// Progress-bar time label, always HH:MM:SS (e.g. 00:30:00, 01:30:00).
  String _formatPlaybackTime(Duration value) {
    final safeValue = value.isNegative ? Duration.zero : value;
    final totalSeconds = safeValue.inSeconds;
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(hours)}:${two(minutes)}:${two(seconds)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeProvider>().getTheme;
    final secureState = _securePlaybackController?.state;
    final playerSurfaceReady = _hasReadyPlayerSurface;
    final secureLoading =
        (secureState == SecurePlaybackState.preparingSecurity ||
                secureState == SecurePlaybackState.requestingPlaybackAccess ||
                secureState == SecurePlaybackState.initializingPlayer ||
                secureState == SecurePlaybackState.refreshingUrl) &&
            !(secureState == SecurePlaybackState.initializingPlayer &&
                playerSurfaceReady);
    final showLoading = (_loading && !playerSurfaceReady) || secureLoading;
    final watermark = _securePlaybackController?.watermark;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        await _handleExit();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: null,
        body: Focus(
          autofocus: ResponsiveWidget.isTabletOrTv(context),
          onKeyEvent: _handleRemoteKey,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Video surface layer — rendered first (behind everything).
              Positioned.fill(
                child: showLoading
                    ? Center(
                        child: CircularProgressIndicator(
                          color: theme.primaryColor,
                        ),
                      )
                    : _hasPlaybackError
                        ? _secureErrorView()
                        : ResponsiveWidget.isDesktop(context)
                            ? _desktopPlayer()
                            : _mobilePlayer(),
              ),
              if (!showLoading && !_hasPlaybackError && watermark != null)
                Positioned.fill(
                  child: PlaybackWatermarkOverlay(
                    watermark: watermark,
                  ),
                ),
              // Tap-intercept layer — sits above the native player surface so
              // iOS AVPlayer touch absorption does not swallow the tap.
              // When controls are hidden this transparent layer still receives
              // taps and reveals them; when visible, the controls overlay
              // itself handles interaction normally.
              if (!showLoading && !_hasPlaybackError)
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: _toggleControlsVisibility,
                    child: const SizedBox.expand(),
                  ),
                ),
              if (!showLoading && !_hasPlaybackError)
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: !_controlsVisible,
                    child: AnimatedOpacity(
                      opacity: _controlsVisible ? 1 : 0,
                      duration: const Duration(milliseconds: 220),
                      child: Listener(
                        onPointerDown: (_) => _scheduleHideControls(),
                        child: _playbackControlsOverlay(theme),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _secureErrorView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.lock_outline, color: Colors.white70, size: 42),
            const SizedBox(height: 12),
            Text(
              _playbackMessage ??
                  AppLocalizations.of(context)!.playerVideoUnavailable,
              style: const TextStyle(color: Colors.white),
              textAlign: TextAlign.center,
            ),
            if (_securePlaybackController != null) ...[
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () => unawaited(_securePlaybackController!.start()),
                child: Text(AppLocalizations.of(context)!.retry),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _downloadButton() {
    final content = widget.content;
    final contentId = content?.id;
    final sourceUrl = _downloadSourceUrl(content);

    if (content == null ||
        contentId == null ||
        content.isDownloadable != true ||
        sourceUrl.isEmpty) {
      return const SizedBox.shrink();
    }

    return Material(
      color: Colors.black.withValues(alpha: 0.25),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () async {
          final offlineProvider = context.read<OfflineDownloadProvider>();
          if (offlineProvider.isDownloading(contentId)) return;

          final result = offlineProvider.isDownloaded(contentId)
              ? <String, Object>{
                  'success': true,
                  'message': AppLocalizations.of(context)!
                      .playerMovieAlreadyDownloaded,
                }
              : await offlineProvider.downloadContent(
                  content,
                  sourceUrl: sourceUrl,
                );

          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                result['message']?.toString() ??
                    AppLocalizations.of(context)!.detailsDownloadUpdated,
              ),
              backgroundColor: result['success'] == true
                  ? Colors.green.shade700
                  : Colors.red.shade700,
            ),
          );
        },
        child: const SizedBox(
          height: 40,
          width: 40,
          child: Icon(
            Icons.download_rounded,
            color: Colors.white,
            size: 20,
          ),
        ),
      ),
    );
  }

  String _downloadSourceUrl(Content? content) {
    final currentUrl = _currentRemotePlaybackUrl?.trim() ?? '';
    if (_isRemoteHttpUrl(currentUrl)) return currentUrl;

    final widgetUrl = widget.videoUrl.trim();
    if (_isRemoteHttpUrl(widgetUrl)) return widgetUrl;

    final contentUrl = content?.contentUrl?.trim() ?? '';
    return _isRemoteHttpUrl(contentUrl) ? contentUrl : '';
  }

  bool _isRemoteHttpUrl(String value) {
    final uri = Uri.tryParse(value);
    return uri?.scheme == 'https' || uri?.scheme == 'http';
  }

  Widget _backButton() {
    return Material(
      color: Colors.black.withValues(alpha: 0.25),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: _handleExit,
        child: const SizedBox(
          height: 36,
          width: 36,
          child: Icon(
            Icons.arrow_back_ios_new_rounded,
            color: Colors.white,
            size: 18,
          ),
        ),
      ),
    );
  }

  Widget _playbackControlsOverlay(ThemeData theme) {
    return Stack(
      children: [
        Positioned(
          top: 8,
          left: 8,
          child: SafeArea(child: _backButton()),
        ),
        Positioned(
          top: 12,
          right: 12,
          child: SafeArea(
            child: Row(
              children: [
                _speedButton(),
                const SizedBox(width: 8),
                _downloadButton(),
              ],
            ),
          ),
        ),
        Center(
          child: _centerPlaybackControls(),
        ),
        _seekFlashOverlay(),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: SafeArea(
            top: false,
            minimum: EdgeInsets.fromLTRB(
              ResponsiveWidget.isMobile(context) ? 16 : 28,
              0,
              ResponsiveWidget.isMobile(context) ? 16 : 28,
              ResponsiveWidget.isMobile(context) ? 14 : 22,
            ),
            child: _progressControls(theme),
          ),
        ),
      ],
    );
  }

  Widget _seekFlashOverlay() {
    return Positioned.fill(
      child: IgnorePointer(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.center,
                child: _SeekDirectionFlash(
                  visible: _showBackwardIndicator,
                  forward: false,
                ),
              ),
            ),
            const Spacer(flex: 2),
            Expanded(
              child: Align(
                alignment: Alignment.center,
                child: _SeekDirectionFlash(
                  visible: _showForwardIndicator,
                  forward: true,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _centerPlaybackControls() {
    final compact = MediaQuery.sizeOf(context).shortestSide < 420;
    final skipSize = compact ? 52.0 : 58.0;
    final playSize = compact ? 68.0 : 78.0;
    final gap = compact ? 48.0 : 70.0;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _roundPlaybackButton(
          icon: Icons.replay_10_rounded,
          size: skipSize,
          iconSize: compact ? 34 : 38,
          tooltip: AppLocalizations.of(context)!.playerRewind10Seconds,
          onTap: () => _seekBy(const Duration(seconds: -10)),
        ),
        SizedBox(width: gap),
        _roundPlaybackButton(
          icon: _isPlaybackPlaying
              ? Icons.pause_rounded
              : Icons.play_arrow_rounded,
          size: playSize,
          iconSize: compact ? 46 : 52,
          tooltip: _isPlaybackPlaying
              ? AppLocalizations.of(context)!.playerPause
              : AppLocalizations.of(context)!.playerPlay,
          onTap: _togglePlayback,
          opacity: 0.28,
        ),
        SizedBox(width: gap),
        _roundPlaybackButton(
          icon: Icons.forward_10_rounded,
          size: skipSize,
          iconSize: compact ? 34 : 38,
          tooltip: AppLocalizations.of(context)!.playerForward10Seconds,
          onTap: () => _seekBy(const Duration(seconds: 10)),
        ),
      ],
    );
  }

  Widget _roundPlaybackButton({
    required IconData icon,
    required double size,
    required double iconSize,
    required String tooltip,
    required VoidCallback onTap,
    double opacity = 0.22,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.black.withValues(alpha: opacity),
        shape: const CircleBorder(),
        elevation: 8,
        shadowColor: Colors.black54,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            height: size,
            width: size,
            child: Icon(
              icon,
              color: Colors.white,
              size: iconSize,
            ),
          ),
        ),
      ),
    );
  }

  Widget _progressControls(ThemeData theme) {
    final duration = _currentDuration;
    final position = _boundedPosition(_currentPosition, duration);
    final durationMs = duration.inMilliseconds;
    final sliderMax = durationMs > 0 ? durationMs.toDouble() : 1.0;
    final sliderValue = durationMs > 0
        ? position.inMilliseconds.clamp(0, durationMs).toDouble()
        : 0.0;
    // Left label: watched time. Right label: remaining time (total - watched),
    // shown with a minus sign while playback is in progress. Unknown/invalid
    // duration -> no remaining time is shown as negative.
    final remaining = durationMs > 0
        ? Duration(
            milliseconds: durationMs - position.inMilliseconds.clamp(0, durationMs))
        : Duration.zero;
    final remainingLabel = remaining.inSeconds > 0
        ? '-${_formatPlaybackTime(remaining)}'
        : _formatPlaybackTime(Duration.zero);

    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.30),
        borderRadius: BorderRadius.circular(8),
        boxShadow: const [
          BoxShadow(
            color: Colors.black54,
            blurRadius: 16,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        children: [
          _timeLabel(_formatPlaybackTime(position)),
          const SizedBox(width: 10),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 5,
                activeTrackColor: theme.primaryColor,
                inactiveTrackColor: Colors.white.withValues(alpha: 0.34),
                thumbColor: theme.primaryColor,
                overlayColor: theme.primaryColor.withValues(alpha: 0.18),
                thumbShape: const RoundSliderThumbShape(
                  enabledThumbRadius: 8,
                  disabledThumbRadius: 8,
                ),
                overlayShape: const RoundSliderOverlayShape(
                  overlayRadius: 16,
                ),
              ),
              child: Slider(
                value: sliderValue,
                min: 0,
                max: sliderMax,
                onChangeStart: durationMs <= 0
                    ? null
                    : (_) {
                        _hideControlsTimer?.cancel();
                        if (mounted) setState(() => _isSliding = true);
                      },
                onChangeEnd: durationMs <= 0
                    ? null
                    : (_) {
                        if (mounted) setState(() => _isSliding = false);
                        _scheduleHideControls();
                      },
                onChanged: durationMs <= 0
                    ? null
                    : (value) => _seekTo(
                          Duration(milliseconds: value.round()),
                        ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          _timeLabel(remainingLabel),
        ],
      ),
    );
  }

  Widget _timeLabel(String value) {
    // Fixed width fits "-00:00:00" so the labels don't shift as time changes.
    return SizedBox(
      width: 76,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.center,
        child: Text(
          value,
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 17,
            fontWeight: FontWeight.w800,
            letterSpacing: 0,
          ),
        ),
      ),
    );
  }

  Widget _mobilePlayer() {
    return SizedBox.expand(
      child: _playerSurface(),
    );
  }

  Widget _desktopPlayer() {
    return SizedBox.expand(
      child: _playerSurface(),
    );
  }

  Widget _playerSurface() {
    final theme = Theme.of(context);

    if (_youtubeController != null) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final height = constraints.maxHeight;
          if (width <= 0 || height <= 0) return const SizedBox.expand();
          final aspectRatio = width / height;

          return SizedBox(
            width: width,
            height: height,
            child: youtube.YoutubePlayer(
              controller: _youtubeController!,
              width: width,
              aspectRatio: aspectRatio,
              showVideoProgressIndicator: false,
              progressIndicatorColor: theme.primaryColor,
            ),
          );
        },
      );
    }

    final nativePlayer = _nativeNetworkPlayer;
    if (nativePlayer != null && nativePlayer.value.isInitialized) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final height = constraints.maxHeight;
          if (width <= 0 || height <= 0) return const SizedBox.expand();

          final aspectRatio = nativePlayer.value.aspectRatio;
          final videoWidth = width;
          final videoHeight = videoWidth / aspectRatio;

          return SizedBox(
            width: width,
            height: height,
            child: FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                width: videoWidth,
                height: videoHeight,
                child: native_video.VideoPlayer(nativePlayer),
              ),
            ),
          );
        },
      );
    }

    if (_player == null || _videoController == null) {
      if (_hasPlaybackError) {
        return Center(
          child: Text(
            _playbackMessage ??
                AppLocalizations.of(context)!.playerVideoUnavailable,
            style: const TextStyle(color: Colors.white),
            textAlign: TextAlign.center,
          ),
        );
      }
      return Center(
        child: CircularProgressIndicator(
          color: theme.primaryColor,
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        if (width <= 0 || height <= 0) return const SizedBox.expand();

        return SizedBox(
          width: width,
          height: height,
          child: Video(
            controller: _videoController!,
            width: width,
            height: height,
            fit: BoxFit.cover,
            fill: Colors.black,
            controls: NoVideoControls,
          ),
        );
      },
    );
  }

  String _localFileMediaUri(String pathOrUri) {
    final uri = Uri.tryParse(pathOrUri);
    if (uri?.scheme == 'file') return pathOrUri;
    return File(pathOrUri).uri.toString();
  }

  bool _looksLikeHlsUri(Uri uri) {
    final value = uri.toString().toLowerCase();
    return uri.path.toLowerCase().endsWith('.m3u8') || value.contains('.m3u8?');
  }
}

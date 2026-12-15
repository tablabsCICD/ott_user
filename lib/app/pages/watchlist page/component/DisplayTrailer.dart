import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:ott/app/core/utils/app_orientation.dart';
import 'package:ott/app/core/utils/direct_trailer_source.dart';
import 'package:ott/app/core/utils/security_debug_log.dart';
import 'package:ott/app/route/route_observer.dart';
import 'package:video_player/video_player.dart' as native_video;
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:youtube_player_flutter/youtube_player_flutter.dart';
import 'package:ott/app/widgets/video_skip_controls.dart';
import 'package:ott/l10n/app_localizations.dart';

import '../../../../data/models/content.dart';
import '../../../core/constant/api_constant.dart';
import '../../../core/network/api_helper.dart';
import '../../../core/utils/sharepreferences.dart';

String? _extractYoutubeId(String urlOrId) {
  final value = urlOrId.trim();
  if (value.isEmpty) return null;

  final converted = YoutubePlayer.convertUrlToId(value);
  if (converted != null && converted.isNotEmpty) return converted;

  final uri = Uri.tryParse(value);
  if (uri != null) {
    final segments = uri.pathSegments.where((part) => part.isNotEmpty).toList();
    if ((uri.host.contains('youtube.com') || uri.host == 'youtu.be') &&
        segments.isNotEmpty) {
      final candidate = uri.host == 'youtu.be'
          ? segments.first
          : segments.first == 'shorts' && segments.length > 1
              ? segments[1]
              : null;
      if (candidate != null &&
          RegExp(r'^[a-zA-Z0-9_-]{11}$').hasMatch(candidate)) {
        return candidate;
      }
    }
  }

  final looksLikeVideoId = RegExp(r'^[a-zA-Z0-9_-]{11}$').hasMatch(value);
  return looksLikeVideoId ? value : null;
}

const Duration _trailerNativeInitializeTimeout = Duration(seconds: 12);
const Duration _trailerMediaKitOpenTimeout = Duration(seconds: 20);

bool get _shouldUseNativeIosTrailerPlayer =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

bool _looksLikeHlsUri(Uri uri) {
  final value = uri.toString().toLowerCase();
  return uri.path.toLowerCase().endsWith('.m3u8') || value.contains('.m3u8?');
}

class TrailerPage extends StatefulWidget {
  final String? trailerUrl;
  final bool isTrailerUrl;
  final Content content;

  const TrailerPage({
    super.key,
    required this.trailerUrl,
    required this.isTrailerUrl,
    required this.content,
  });

  @override
  State<TrailerPage> createState() => _TrailerPageState();
}

class _TrailerPageState extends State<TrailerPage> with WidgetsBindingObserver {
  Player? _player;
  VideoController? _videoController;
  native_video.VideoPlayerController? _nativePlayer;
  YoutubePlayerController? _youtubeController;
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  bool _initialized = false;
  bool _historySaved = false;
  bool _hasError = false;

  String get _trailerUrl =>
      DirectTrailerSource.fromBackend(widget.trailerUrl) ?? '';
  bool get _hasUrl => _trailerUrl.isNotEmpty;
  String? get _youtubeId => _extractYoutubeId(_trailerUrl);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Dedicated trailer player: opens in landscape as before; rotation is
    // allowed on this page only.
    unawaited(AppOrientation.enterPlayer(this, landscapeFirst: true));
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (_hasUrl) _initPlayer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_player?.pause());
      unawaited(_nativePlayer?.pause());
      _youtubeController?.pause();
    }
  }

  Future<void> _initPlayer() async {
    SecurityDebugLog.event(
      'TRAILER',
      'Initializing trailer from the direct backend URL; signed playback API is intentionally bypassed.',
    );
    final youtubeId = _youtubeId;
    if (youtubeId != null && youtubeId.isNotEmpty) {
      _youtubeController = YoutubePlayerController(
        initialVideoId: youtubeId,
        flags: const YoutubePlayerFlags(
          autoPlay: true,
          mute: false,
          loop: false,
        ),
      )..addListener(() {
          if (!mounted) return;
          _youtubeController!.value.isPlaying
              ? WakelockPlus.enable()
              : WakelockPlus.disable();
        });

      if (mounted) {
        setState(() => _initialized = true);
      }
      return;
    }

    final uri = Uri.tryParse(_trailerUrl);
    if (uri == null || !uri.hasScheme) {
      if (mounted) setState(() => _hasError = true);
      return;
    }

    if (_shouldUseNativeIosTrailerPlayer) {
      final initialized = await _initNativeTrailerPlayer(uri);
      if (initialized) return;
      if (!mounted) return;
      SecurityDebugLog.event(
        'TRAILER',
        'Native iOS trailer player could not initialize; falling back to media_kit.',
      );
    }

    Player? player;
    VideoController? controller;

    try {
      player = Player();
      controller = VideoController(player);

      // media_kit powers direct trailer URLs while YouTube URLs keep their
      // existing YouTube-specific controller.
      _subscriptions
        ..add(player.stream.playing.listen((isPlaying) {
          isPlaying ? WakelockPlus.enable() : WakelockPlus.disable();
          if (isPlaying && !_historySaved && !widget.isTrailerUrl) {
            _historySaved = true;
            _saveHistory();
          }
          if (mounted) setState(() {});
        }))
        ..add(player.stream.position.listen((_) {
          if (mounted) setState(() {});
        }))
        ..add(player.stream.duration.listen((_) {
          if (mounted) setState(() {});
        }))
        ..add(player.stream.error.listen((error) {
          debugPrint('Trailer media_kit error: $error');
          if (mounted) setState(() => _hasError = true);
        }));

      SecurityDebugLog.event(
        'TRAILER',
        'Passing the direct backend trailer URL to media_kit.',
      );
      final openFuture = player.open(Media(_trailerUrl), play: true);
      if (_shouldUseNativeIosTrailerPlayer) {
        await openFuture.timeout(_trailerMediaKitOpenTimeout);
      } else {
        await openFuture;
      }
      await player.setVolume(100);

      if (!mounted) {
        await player.dispose();
        return;
      }

      setState(() {
        _player = player;
        _videoController = controller;
        _initialized = true;
      });
    } catch (error) {
      debugPrint('Trailer init error: $error');
      try {
        await player?.dispose();
      } catch (_) {}
      if (mounted) setState(() => _hasError = true);
    }
  }

  Future<bool> _initNativeTrailerPlayer(Uri uri) async {
    SecurityDebugLog.event(
      'TRAILER',
      'Opening trailer with AVPlayer on iOS using the direct backend trailer URL.',
    );
    SecurityDebugLog.diagnostic(
      'TRAILER_NATIVE_METADATA scheme=${uri.scheme} '
      'host=${uri.host} '
      'queryPresent=${uri.hasQuery} '
      'credentialValuesRedacted=true',
    );

    final controller = native_video.VideoPlayerController.networkUrl(
      uri,
      formatHint: _looksLikeHlsUri(uri) ? native_video.VideoFormat.hls : null,
      videoPlayerOptions: native_video.VideoPlayerOptions(
        mixWithOthers: false,
      ),
    );

    var historySaved = false;
    void listener() {
      if (!mounted) return;

      final value = controller.value;
      value.isPlaying ? WakelockPlus.enable() : WakelockPlus.disable();

      if (value.isPlaying &&
          !historySaved &&
          !_historySaved &&
          !widget.isTrailerUrl) {
        historySaved = true;
        _historySaved = true;
        _saveHistory();
      }

      if (value.hasError) {
        SecurityDebugLog.event(
          'TRAILER',
          'AVPlayer reported a trailer playback error.',
        );
        setState(() => _hasError = true);
        return;
      }

      if (value.isCompleted) {
        unawaited(controller.pause());
      }

      setState(() {});
    }

    controller.addListener(listener);
    try {
      await controller.initialize().timeout(_trailerNativeInitializeTimeout);
      await controller.setLooping(false);
      await controller.setVolume(1.0);
      await controller.play();
    } catch (error) {
      debugPrint('Trailer native init error: $error');
      controller.removeListener(listener);
      await controller.dispose();
      return false;
    }

    if (!mounted) {
      controller.removeListener(listener);
      await controller.dispose();
      return true;
    }

    setState(() {
      _nativePlayer = controller;
      _initialized = true;
      _hasError = false;
    });
    return true;
  }

  Future<void> _saveHistory() async {
    try {
      final user = await LocalSharePreferences.localSharePreferences.getUser();
      if (user == null) return;

      final body = {
        "contentId": widget.content.id,
        "resumeTime": _nativePlayer?.value.position.toString() ??
            _player?.state.position.toString() ??
            "0:00",
        "selectedLanguage":
            widget.content.languageList?.first.language ?? "Unknown",
        "userId": user.id,
        "viewDate": DateTime.now().toUtc().toIso8601String(),
      };

      await ApiHelper().postApiWithBody(ApiConstant.saveViewHistory, body);
    } catch (_) {}
  }

  void _seekBy(Duration offset) {
    final youtube = _youtubeController;
    if (youtube != null) {
      youtube.seekTo(
        boundedSeekPosition(
          position: youtube.value.position,
          duration: youtube.value.metaData.duration,
          offset: offset,
        ),
      );
      return;
    }
    final player = _player;
    final nativePlayer = _nativePlayer;
    if (nativePlayer != null && nativePlayer.value.isInitialized) {
      unawaited(
        nativePlayer.seekTo(
          boundedSeekPosition(
            position: nativePlayer.value.position,
            duration: nativePlayer.value.duration,
            offset: offset,
          ),
        ),
      );
      return;
    }
    if (player == null) return;
    unawaited(
      player.seek(
        boundedSeekPosition(
          position: player.state.position,
          duration: player.state.duration,
          offset: offset,
        ),
      ),
    );
  }

  Future<void> _disposePlayer() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();

    final player = _player;
    final nativePlayer = _nativePlayer;
    _player = null;
    _videoController = null;
    _nativePlayer = null;
    if (player != null) {
      try {
        await player.pause();
      } catch (_) {}
      await player.dispose();
    }
    if (nativePlayer != null) {
      try {
        await nativePlayer.pause();
      } catch (_) {}
      await nativePlayer.dispose();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_disposePlayer());
    _youtubeController?.dispose();
    WakelockPlus.disable();

    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    // Portrait-only again once no other player page is open.
    unawaited(AppOrientation.exitPlayer(this));
    if (kDebugMode) {
      debugPrint('TRAILER_FLOW: Trailer player disposed');
    }

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: !_hasUrl
          ? Center(
              child: Text(AppLocalizations.of(context)!.trailerNotAvailable,
                  style: const TextStyle(color: Colors.white)),
            )
          : _hasError
              ? Center(
                  child: Text(
                      AppLocalizations.of(context)!.playerTrailerUnavailable,
                      style: const TextStyle(color: Colors.white)),
                )
              : !_initialized
                  ? Center(
                      child: CircularProgressIndicator(
                        color: Theme.of(context).primaryColor,
                      ),
                    )
                  : Stack(
                      children: [
                        Center(child: _playerSurface()),
                        SafeArea(
                          child: Align(
                            alignment: Alignment.topLeft,
                            child: IconButton(
                              icon: const Icon(Icons.arrow_back_ios,
                                  color: Colors.white),
                              onPressed: () => Navigator.pop(context),
                            ),
                          ),
                        ),
                      ],
                    ),
    );
  }

  Widget _playerSurface() {
    if (_youtubeController != null) {
      return YoutubePlayerBuilder(
        player: YoutubePlayer(
          controller: _youtubeController!,
          showVideoProgressIndicator: true,
          progressIndicatorColor: Colors.redAccent,
          progressColors: const ProgressBarColors(
            playedColor: Colors.redAccent,
            handleColor: Colors.redAccent,
          ),
        ),
        builder: (context, player) {
          return AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                player,
                Center(
                  child: VideoSkipControls(
                    onBackward: () => _seekBy(const Duration(seconds: -10)),
                    onForward: () => _seekBy(const Duration(seconds: 10)),
                    gap: 92,
                  ),
                ),
              ],
            ),
          );
        },
      );
    }

    final nativePlayer = _nativePlayer;
    if (nativePlayer != null && nativePlayer.value.isInitialized) {
      return AspectRatio(
        aspectRatio: 16 / 9,
        child: Stack(
          children: [
            Positioned.fill(
              child: native_video.VideoPlayer(nativePlayer),
            ),
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onDoubleTapDown: (details) {
                  final box = context.findRenderObject() as RenderBox;
                  final local = box.globalToLocal(details.globalPosition);
                  final isLeft = local.dx < box.size.width / 2;
                  _seekBy(Duration(seconds: isLeft ? -10 : 10));
                },
                onLongPressStart: (_) {
                  nativePlayer.setPlaybackSpeed(2.0);
                },
                onLongPressEnd: (_) {
                  nativePlayer.setPlaybackSpeed(1.0);
                },
              ),
            ),
            Center(
              child: VideoSkipControls(
                onBackward: () => _seekBy(const Duration(seconds: -10)),
                onForward: () => _seekBy(const Duration(seconds: 10)),
                gap: 92,
              ),
            ),
          ],
        ),
      );
    }

    final player = _player;
    final controller = _videoController;
    if (player == null || controller == null) {
      return const SizedBox.shrink();
    }

    return AspectRatio(
      aspectRatio: 16 / 9,
      child: Stack(
        children: [
          Positioned.fill(
            child: Video(
              controller: controller,
              fit: BoxFit.contain,
            ),
          ),
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onDoubleTapDown: (details) async {
                final box = context.findRenderObject() as RenderBox;
                final local = box.globalToLocal(details.globalPosition);
                final isLeft = local.dx < box.size.width / 2;

                final current = player.state.position;
                final duration = player.state.duration;

                final target = isLeft
                    ? current - const Duration(seconds: 10)
                    : current + const Duration(seconds: 10);

                await player.seek(
                  target < Duration.zero
                      ? Duration.zero
                      : target > duration
                          ? duration
                          : target,
                );
              },
              onLongPressStart: (_) {
                player.setRate(2.0);
              },
              onLongPressEnd: (_) {
                player.setRate(1.0);
              },
            ),
          ),
          Center(
            child: VideoSkipControls(
              onBackward: () => _seekBy(const Duration(seconds: -10)),
              onForward: () => _seekBy(const Duration(seconds: 10)),
              gap: 92,
            ),
          ),
        ],
      ),
    );
  }
}

class TrailerPreview extends StatefulWidget {
  final String? trailerUrl;
  final Content content;
  final TrailerPreviewController controller;
  final bool autoPlay;
  final bool muted;

  const TrailerPreview({
    super.key,
    required this.trailerUrl,
    required this.content,
    required this.controller,
    this.autoPlay = true,
    this.muted = false,
  });

  @override
  State<TrailerPreview> createState() => _TrailerPreviewState();
}

class _TrailerPreviewState extends State<TrailerPreview>
    with WidgetsBindingObserver, RouteAware {
  Player? _player;
  VideoController? _videoController;
  native_video.VideoPlayerController? _nativePlayer;
  YoutubePlayerController? _youtubeController;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  PageRoute<dynamic>? _route;
  bool _showControls = false;
  bool _isDisposed = false;
  bool _hasError = false;
  bool _userPaused = false;
  bool _wasPlayingBeforeRoutePause = false;
  bool _wasPlayingBeforeLifecyclePause = false;

  /// Set when the preview is paused by the host page (scrolled away, another
  /// route pushed, app backgrounded). Prevents an initialization that is still
  /// in flight from starting playback afterwards. Cleared by an explicit play.
  bool _autoplaySuppressed = false;
  int _initToken = 0;
  Future<void>? _initializationFuture;
  final bool _manuallyPaused = false;
  final bool _appIsActive = true;
  bool _isMuted = false;

  String get _trailerUrl =>
      DirectTrailerSource.fromBackend(widget.trailerUrl) ?? '';
  String? get _youtubeId => _extractYoutubeId(_trailerUrl);

  @override
  void initState() {
    super.initState();
    _isMuted = widget.muted;
    WidgetsBinding.instance.addObserver(this);

    widget.controller._owner = this;

    widget.controller.pause = () {
      _pausePreview();
    };

    widget.controller.play = () {
      _autoplaySuppressed = false;
      _playPreview();
    };

    widget.controller.canAutoPlay =
        () => !_userPaused && _trailerUrl.isNotEmpty;

    widget.controller.mute = () {
      if (mounted) setState(() => _isMuted = true);
      _player?.setVolume(0);
      _nativePlayer?.setVolume(0);
      _youtubeController?.mute();
    };

    widget.controller.unmute = () {
      if (mounted) setState(() => _isMuted = false);
      _player?.setVolume(100);
      _nativePlayer?.setVolume(1);
      _youtubeController?.unMute();
    };

    widget.controller.stopAudio = () {
      _player?.setVolume(0);
      _nativePlayer?.setVolume(0);
      _youtubeController?.mute();
    };

    widget.controller.disposePlayer = () async {
      _userPaused = true;
      _disposeController();
    };

    widget.controller.isPlaying = () {
      if (_youtubeController != null) {
        return _youtubeController!.value.isPlaying;
      }
      if (_nativePlayer != null) {
        return _nativePlayer!.value.isPlaying;
      }
      if (_player != null) {
        return _player!.state.playing;
      }
      return false;
    };

    if (widget.trailerUrl?.isNotEmpty == true) _init();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute<dynamic> && route != _route) {
      if (_route != null) {
        routeObserver.unsubscribe(this);
      }
      _route = route;
      routeObserver.subscribe(this, route);
      // A preview built underneath another route (e.g. while the episode
      // player is on top) must not start playing once it finishes loading.
      if (!route.isCurrent) {
        _autoplaySuppressed = true;
        _youtubeController?.pause();
      }
    }
  }

  @override
  void didPushNext() {
    // If the host page already stopped the preview before navigating (e.g.
    // opening an episode), the pause is intentional: do not resume on return.
    // Reading only the async player state here is racy because the host's
    // pause() may not have been applied yet.
    _wasPlayingBeforeRoutePause = _isPreviewPlaying && !_autoplaySuppressed;
    _pausePreview();
  }

  @override
  void didPopNext() {
    if (_wasPlayingBeforeRoutePause && widget.autoPlay && !_userPaused) {
      _autoplaySuppressed = false;
      _playPreview();
    }
    _wasPlayingBeforeRoutePause = false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _wasPlayingBeforeLifecyclePause = _isPreviewPlaying;
      _pausePreview();
    } else if (state == AppLifecycleState.resumed &&
        _wasPlayingBeforeLifecyclePause &&
        widget.autoPlay &&
        !_userPaused) {
      _autoplaySuppressed = false;
      _playPreview();
      _wasPlayingBeforeLifecyclePause = false;
    }
  }

  bool get _isRouteCurrent => _route?.isCurrent ?? true;

  /// Whether playback may start right now: not paused by the user or the host
  /// page, and the preview's route is the visible top-most route.
  bool get _canStartPlayback =>
      !_isDisposed && !_userPaused && !_autoplaySuppressed && _isRouteCurrent;

  bool get _isPreviewPlaying {
    final player = _player;
    if (player != null) return player.state.playing;
    final nativePlayer = _nativePlayer;
    if (nativePlayer != null) return nativePlayer.value.isPlaying;
    return _youtubeController?.value.isPlaying ?? false;
  }

  void _pausePreview() {
    _autoplaySuppressed = true;
    unawaited(_player?.pause());
    unawaited(_nativePlayer?.pause());
    _youtubeController?.pause();
    if (mounted && !_isDisposed) setState(() {});
  }

  void _playPreview() {
    if (!_canStartPlayback) return;
    unawaited(_player?.play());
    unawaited(_nativePlayer?.play());
    _youtubeController?.play();
    if (mounted && !_isDisposed) setState(() {});
  }

  void _toggleManualPlayback() {
    if (_isPreviewPlaying) {
      _userPaused = true;
      _pausePreview();
    } else {
      _userPaused = false;
      _autoplaySuppressed = false;
      // Host pages call stopAudio() (volume 0) when stopping the preview;
      // restore the volume that matches the visible mute state.
      _player?.setVolume(_isMuted ? 0 : 100);
      _nativePlayer?.setVolume(_isMuted ? 0 : 1);
      _isMuted ? _youtubeController?.mute() : _youtubeController?.unMute();
      _playPreview();
    }
  }

  Future<void> _init() async {
    if (_trailerUrl.isEmpty) return;

    SecurityDebugLog.event(
      'TRAILER',
      'Initializing embedded trailer directly; no signed URL is requested.',
    );
    final currentToken = ++_initToken;
    final youtubeId = _youtubeId;
    if (youtubeId != null && youtubeId.isNotEmpty) {
      _youtubeController?.dispose();
      final controller = YoutubePlayerController(
        initialVideoId: youtubeId,
        flags: const YoutubePlayerFlags(
          autoPlay: true,
          mute: true,
          loop: true,
        ),
      );

      if (!widget.muted) {
        controller.unMute();
      }
      if (!widget.autoPlay || !_canStartPlayback) {
        controller.pause();
      }

      if (_isDisposed || currentToken != _initToken) {
        controller.dispose();
        return;
      }

      if (mounted) {
        setState(() {
          _hasError = false;
          _youtubeController = controller;
        });
      }
      return;
    }

    final uri = Uri.tryParse(_trailerUrl);
    if (uri == null || !uri.hasScheme) {
      if (mounted && !_isDisposed) {
        setState(() => _hasError = true);
      }
      return;
    }

    if (_shouldUseNativeIosTrailerPlayer) {
      final nativeReady = await _initNativePreview(uri, currentToken);
      if (_isDisposed || currentToken != _initToken) return;
      if (nativeReady) return;
      SecurityDebugLog.event(
        'TRAILER',
        'Native iOS embedded trailer player could not initialize; falling back to media_kit.',
      );
    }

    Player? player;
    VideoController? controller;

    try {
      player = Player();
      controller = VideoController(player);

      _subscriptions
        ..add(player.stream.position.listen((_) {
          if (mounted) setState(() {});
        }))
        ..add(player.stream.duration.listen((_) {
          if (mounted) setState(() {});
        }))
        ..add(player.stream.playing.listen((_) {
          if (mounted) setState(() {});
        }))
        ..add(player.stream.volume.listen((_) {
          if (mounted) setState(() {});
        }))
        ..add(player.stream.completed.listen((completed) {
          if (completed && !_isDisposed && currentToken == _initToken) {
            player?.seek(Duration.zero);
            player?.play();
          }
        }))
        ..add(player.stream.error.listen((error) {
          debugPrint('Trailer preview media_kit error: $error');
          if (mounted && !_isDisposed) {
            setState(() => _hasError = true);
          }
        }));

      SecurityDebugLog.event(
        'TRAILER',
        'Passing the direct backend trailer URL to the embedded media_kit player.',
      );
      final openFuture = player.open(Media(_trailerUrl), play: false);
      if (_shouldUseNativeIosTrailerPlayer) {
        await openFuture.timeout(_trailerMediaKitOpenTimeout);
      } else {
        await openFuture;
      }
      await player.setVolume(widget.muted ? 0 : 100);

      if (_isDisposed || currentToken != _initToken) {
        await player.dispose();
        return;
      }

      if (mounted) {
        setState(() {
          _hasError = false;
          _player = player;
          _videoController = controller;
        });
      }
      // Decide on autoplay only once initialization has finished, so a pause
      // requested meanwhile (route pushed, scrolled away) is respected.
      if (widget.autoPlay && _canStartPlayback) {
        await player.play();
      }
    } catch (error) {
      debugPrint('Trailer preview init error: $error');
      try {
        await player?.dispose();
      } catch (_) {}
      if (mounted && !_isDisposed) {
        setState(() => _hasError = true);
      }
    }
  }

  Future<bool> _initNativePreview(Uri uri, int currentToken) async {
    SecurityDebugLog.event(
      'TRAILER',
      'Opening embedded trailer with AVPlayer on iOS using the direct backend trailer URL.',
    );
    SecurityDebugLog.diagnostic(
      'TRAILER_PREVIEW_NATIVE_METADATA scheme=${uri.scheme} '
      'host=${uri.host} '
      'queryPresent=${uri.hasQuery} '
      'credentialValuesRedacted=true',
    );

    final controller = native_video.VideoPlayerController.networkUrl(
      uri,
      formatHint: _looksLikeHlsUri(uri) ? native_video.VideoFormat.hls : null,
      videoPlayerOptions: native_video.VideoPlayerOptions(
        mixWithOthers: false,
      ),
    );

    void listener() {
      if (_isDisposed || !mounted || currentToken != _initToken) return;
      if (controller.value.hasError) {
        SecurityDebugLog.event(
          'TRAILER',
          'AVPlayer reported an embedded trailer playback error.',
        );
        setState(() => _hasError = true);
        return;
      }
      setState(() {});
    }

    controller.addListener(listener);
    try {
      await controller.initialize().timeout(_trailerNativeInitializeTimeout);
      await controller.setLooping(true);
      await controller.setVolume(widget.muted ? 0 : 1);
    } catch (error) {
      debugPrint('Trailer preview native init error: $error');
      controller.removeListener(listener);
      await controller.dispose();
      return false;
    }

    if (_isDisposed || currentToken != _initToken) {
      controller.removeListener(listener);
      await controller.dispose();
      return false;
    }

    if (mounted) {
      setState(() {
        _hasError = false;
        _nativePlayer = controller;
      });
    }
    // Decide on autoplay only once initialization has finished, so a pause
    // requested meanwhile (route pushed, scrolled away) is respected.
    if (widget.autoPlay && _canStartPlayback) {
      try {
        await controller.play();
      } catch (error) {
        debugPrint('Trailer preview native play error: $error');
      }
    }
    return true;
  }

  @override
  void didUpdateWidget(covariant TrailerPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trailerUrl != widget.trailerUrl) {
      _disposeController();
      _hasError = false;
      if (widget.trailerUrl?.isNotEmpty == true) {
        _init();
      }
    }
  }

  void _disposeController() {
    _initToken++;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();

    final player = _player;
    final nativePlayer = _nativePlayer;
    _player = null;
    _videoController = null;
    _nativePlayer = null;
    if (player != null) {
      unawaited(player.pause());
      unawaited(player.dispose());
    }
    if (nativePlayer != null) {
      unawaited(nativePlayer.pause());
      unawaited(nativePlayer.dispose());
    }

    _youtubeController?.pause();
    _youtubeController?.dispose();
    _youtubeController = null;
  }

  @override
  void dispose() {
    _isDisposed = true;
    WidgetsBinding.instance.removeObserver(this);
    routeObserver.unsubscribe(this);
    if (identical(widget.controller._owner, this)) {
      widget.controller._owner = null;
      widget.controller.pause = null;
      widget.controller.play = null;
      widget.controller.canAutoPlay = null;
      widget.controller.mute = null;
      widget.controller.unmute = null;
      widget.controller.stopAudio = null;
      widget.controller.disposePlayer = null;
      widget.controller.isPlaying = null;
    }
    _disposeController();
    super.dispose();
  }

  String _format(Duration d) {
    if (d == Duration.zero) return "00:00";
    String two(int n) => n.toString().padLeft(2, '0');
    final hours = d.inHours;
    if (hours > 0) {
      return "${two(hours)}:${two(d.inMinutes.remainder(60))}:${two(d.inSeconds.remainder(60))}";
    }
    return "${two(d.inMinutes.remainder(60))}:${two(d.inSeconds.remainder(60))}";
  }

  void _seekPreviewBy(Duration offset) {
    final youtube = _youtubeController;
    if (youtube != null) {
      youtube.seekTo(
        boundedSeekPosition(
          position: youtube.value.position,
          duration: youtube.value.metaData.duration,
          offset: offset,
        ),
      );
      return;
    }
    final player = _player;
    final nativePlayer = _nativePlayer;
    if (nativePlayer != null && nativePlayer.value.isInitialized) {
      unawaited(
        nativePlayer.seekTo(
          boundedSeekPosition(
            position: nativePlayer.value.position,
            duration: nativePlayer.value.duration,
            offset: offset,
          ),
        ),
      );
      return;
    }
    if (player == null) return;
    unawaited(
      player.seek(
        boundedSeekPosition(
          position: player.state.position,
          duration: player.state.duration,
          offset: offset,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_hasError) {
      return AspectRatio(
        aspectRatio: 16 / 9,
        child: Center(
          child: Text(
            AppLocalizations.of(context)!.playerTrailerUnavailable,
            style: TextStyle(color: Colors.white.withValues(alpha: 0.7)),
          ),
        ),
      );
    }

    final nativePlayer = _nativePlayer;
    if (nativePlayer != null && nativePlayer.value.isInitialized) {
      return _buildNativePreview(nativePlayer);
    }

    if (_player == null || _videoController == null) {
      if (_youtubeController != null) {
        return _buildYoutubePreview();
      }

      return AspectRatio(
        aspectRatio: 16 / 9,
        child: Center(
          child: CircularProgressIndicator(
            color: Theme.of(context).primaryColor,
          ),
        ),
      );
    }

    final player = _player!;
    return MouseRegion(
      onEnter: (_) => setState(() => _showControls = true),
      onExit: (_) => setState(() => _showControls = false),
      child: GestureDetector(
        onTap: () => setState(() => _showControls = !_showControls),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: Stack(
            children: [
              Positioned.fill(
                child: Video(
                  controller: _videoController!,
                  fit: BoxFit.cover,
                  controls: null,
                ),
              ),
              if (_showControls) ...[
                Positioned.fill(
                  child: Container(color: Colors.black.withValues(alpha: 0.35)),
                ),
                Center(
                  child: IconButton(
                    iconSize: 40,
                    icon: Icon(
                      player.state.playing
                          ? Icons.pause_circle_filled
                          : Icons.play_circle_filled,
                      color: Colors.white,
                    ),
                    onPressed: _toggleManualPlayback,
                  ),
                ),
                Center(
                  child: VideoSkipControls(
                    onBackward: () =>
                        _seekPreviewBy(const Duration(seconds: -10)),
                    onForward: () =>
                        _seekPreviewBy(const Duration(seconds: 10)),
                    gap: 72,
                    compact: true,
                  ),
                ),
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 8,
                  child: Row(
                    children: [
                      Text(
                        _format(player.state.position),
                        style:
                            const TextStyle(color: Colors.white, fontSize: 12),
                      ),
                      const SizedBox(width: 6),
                      Expanded(child: _progressSlider(player)),
                      const SizedBox(width: 6),
                      Text(
                        _format(player.state.duration),
                        style:
                            const TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
              Positioned(
                top: 0,
                left: 1,
                child: IconButton(
                  icon: Icon(
                    player.state.volume == 0
                        ? Icons.volume_off
                        : Icons.volume_up,
                    color: Colors.white,
                  ),
                  onPressed: () {
                    final muted = player.state.volume == 0;
                    player.setVolume(muted ? 100 : 0);
                    setState(() {});
                  },
                ),
              ),
              Positioned(
                top: 0,
                right: 1,
                child: IconButton(
                  onPressed: () async {
                    final trailerUrl = widget.trailerUrl;
                    _disposeController();
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => TrailerPage(
                          trailerUrl: trailerUrl,
                          isTrailerUrl: true,
                          content: widget.content,
                        ),
                      ),
                    );
                    if (mounted &&
                        !_isDisposed &&
                        (trailerUrl?.trim().isNotEmpty ?? false)) {
                      _init();
                    }
                  },
                  icon: const Icon(
                    Icons.fullscreen,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNativePreview(native_video.VideoPlayerController player) {
    return MouseRegion(
      onEnter: (_) => setState(() => _showControls = true),
      onExit: (_) => setState(() => _showControls = false),
      child: GestureDetector(
        onTap: () => setState(() => _showControls = !_showControls),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: Stack(
            children: [
              Positioned.fill(
                child: native_video.VideoPlayer(player),
              ),
              if (_showControls) ...[
                Positioned.fill(
                  child: Container(color: Colors.black.withValues(alpha: 0.35)),
                ),
                Center(
                  child: IconButton(
                    iconSize: 40,
                    icon: Icon(
                      player.value.isPlaying
                          ? Icons.pause_circle_filled
                          : Icons.play_circle_filled,
                      color: Colors.white,
                    ),
                    onPressed: _toggleManualPlayback,
                  ),
                ),
                Center(
                  child: VideoSkipControls(
                    onBackward: () =>
                        _seekPreviewBy(const Duration(seconds: -10)),
                    onForward: () =>
                        _seekPreviewBy(const Duration(seconds: 10)),
                    gap: 72,
                    compact: true,
                  ),
                ),
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 8,
                  child: Row(
                    children: [
                      Text(
                        _format(player.value.position),
                        style:
                            const TextStyle(color: Colors.white, fontSize: 12),
                      ),
                      const SizedBox(width: 6),
                      Expanded(child: _nativeProgressSlider(player)),
                      const SizedBox(width: 6),
                      Text(
                        _format(player.value.duration),
                        style:
                            const TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
              Positioned(
                top: 0,
                left: 1,
                child: IconButton(
                  icon: Icon(
                    player.value.volume == 0
                        ? Icons.volume_off
                        : Icons.volume_up,
                    color: Colors.white,
                  ),
                  onPressed: () {
                    final muted = player.value.volume == 0;
                    player.setVolume(muted ? 1 : 0);
                    setState(() {});
                  },
                ),
              ),
              Positioned(
                top: 0,
                right: 1,
                child: IconButton(
                  onPressed: () async {
                    final trailerUrl = widget.trailerUrl;
                    _disposeController();
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => TrailerPage(
                          trailerUrl: trailerUrl,
                          isTrailerUrl: true,
                          content: widget.content,
                        ),
                      ),
                    );
                    if (mounted &&
                        !_isDisposed &&
                        (trailerUrl?.trim().isNotEmpty ?? false)) {
                      _init();
                    }
                  },
                  icon: const Icon(
                    Icons.fullscreen,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _progressSlider(Player player) {
    final durationMs = player.state.duration.inMilliseconds;
    final positionMs = player.state.position.inMilliseconds;
    if (durationMs <= 0) {
      return const LinearProgressIndicator(
        value: 0,
        color: Colors.red,
        backgroundColor: Colors.white24,
      );
    }

    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 3,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
      ),
      child: Slider(
        min: 0,
        max: durationMs.toDouble(),
        value: positionMs.clamp(0, durationMs).toDouble(),
        activeColor: Colors.red,
        inactiveColor: Colors.white24,
        onChanged: (value) {
          player.seek(Duration(milliseconds: value.round()));
        },
      ),
    );
  }

  Widget _nativeProgressSlider(native_video.VideoPlayerController player) {
    final durationMs = player.value.duration.inMilliseconds;
    final positionMs = player.value.position.inMilliseconds;
    if (durationMs <= 0) {
      return const LinearProgressIndicator(
        value: 0,
        color: Colors.red,
        backgroundColor: Colors.white24,
      );
    }

    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 3,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
      ),
      child: Slider(
        min: 0,
        max: durationMs.toDouble(),
        value: positionMs.clamp(0, durationMs).toDouble(),
        activeColor: Colors.red,
        inactiveColor: Colors.white24,
        onChanged: (value) {
          player.seekTo(Duration(milliseconds: value.round()));
        },
      ),
    );
  }

  Widget _buildYoutubePreview() {
    return MouseRegion(
      onEnter: (_) => setState(() => _showControls = true),
      onExit: (_) => setState(() => _showControls = false),
      child: GestureDetector(
        onTap: () => setState(() => _showControls = !_showControls),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: Stack(
            children: [
              Positioned.fill(
                child: YoutubePlayer(
                  controller: _youtubeController!,
                  showVideoProgressIndicator: true,
                  progressIndicatorColor: Colors.red,
                  progressColors: const ProgressBarColors(
                    playedColor: Colors.red,
                    handleColor: Colors.red,
                    bufferedColor: Colors.white54,
                    backgroundColor: Colors.white24,
                  ),
                ),
              ),
              Positioned(
                top: 0,
                right: 1,
                child: IconButton(
                  onPressed: () async {
                    final trailerUrl = widget.trailerUrl;
                    _disposeController();
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => TrailerPage(
                          trailerUrl: trailerUrl,
                          isTrailerUrl: true,
                          content: widget.content,
                        ),
                      ),
                    );
                    if (mounted &&
                        !_isDisposed &&
                        (trailerUrl?.trim().isNotEmpty ?? false)) {
                      _init();
                    }
                  },
                  icon: const Icon(
                    Icons.fullscreen,
                    color: Colors.white,
                  ),
                ),
              ),
              if (_showControls)
                Center(
                  child: VideoSkipControls(
                    onBackward: () =>
                        _seekPreviewBy(const Duration(seconds: -10)),
                    onForward: () =>
                        _seekPreviewBy(const Duration(seconds: 10)),
                    gap: 72,
                    compact: true,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class TrailerPreviewController {
  VoidCallback? pause;
  VoidCallback? play;
  bool Function()? canAutoPlay;
  VoidCallback? mute;
  VoidCallback? unmute;
  VoidCallback? stopAudio;
  Future<void> Function()? disposePlayer;
  bool Function()? isPlaying;

  /// The [TrailerPreview] state whose callbacks are currently bound. When a
  /// page rebuilds into a different layout, the replacement preview binds
  /// before the old one is disposed; tracking the owner stops the old
  /// preview's dispose from clearing the new preview's callbacks.
  Object? _owner;
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' hide PlayerState;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:ott/app/core/utils/app_orientation.dart';
import 'package:ott/app/core/utils/direct_trailer_source.dart';
import 'package:ott/app/core/utils/security_debug_log.dart';
import 'package:ott/app/flavor/app_flavor.dart';
import 'package:video_player/video_player.dart' as native_video;
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:youtube_player_flutter/youtube_player_flutter.dart';
import 'package:ott/app/widgets/ott_tv_app_shell.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/app/widgets/video_skip_controls.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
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

Duration boundedSeekPosition({
  required Duration position,
  required Duration duration,
  required Duration offset,
}) {
  final target = position + offset;
  if (target < Duration.zero) return Duration.zero;
  if (duration > Duration.zero && target > duration) return duration;
  return target;
}

bool get _isAndroidTvBuild => FlavorConfig.current.isTv && !kIsWeb;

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
  // Android TV: focus target when the hidden controls are brought back.
  final FocusNode _tvPlayFocusNode = FocusNode(debugLabel: 'trailer-play');
  Player? _player;
  VideoController? _videoController;
  YoutubePlayerController? _youtubeController;
  native_video.VideoPlayerController? _androidController;
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  bool _initialized = false;
  bool _historySaved = false;
  bool _hasError = false;
  bool _isMuted = false;
  bool _showControls = true;
  Timer? _hideControlsTimer;

  String get _trailerUrl =>
      DirectTrailerSource.fromBackend(widget.trailerUrl) ?? '';
  bool get _hasUrl => _trailerUrl.isNotEmpty;
  String? get _youtubeId => _extractYoutubeId(_trailerUrl);

  Duration get _currentPosition {
    if (_player != null) return _player!.state.position;
    if (_androidController != null && _androidController!.value.isInitialized) {
      return _androidController!.value.position;
    }
    if (_youtubeController != null) return _youtubeController!.value.position;
    return Duration.zero;
  }

  Duration get _totalDuration {
    if (_player != null) return _player!.state.duration;
    if (_androidController != null && _androidController!.value.isInitialized) {
      return _androidController!.value.duration;
    }
    if (_youtubeController != null) {
      return _youtubeController!.value.metaData.duration;
    }
    return Duration.zero;
  }

  bool get _isPlaying {
    if (_player != null) return _player!.state.playing;
    if (_androidController != null && _androidController!.value.isInitialized) {
      return _androidController!.value.isPlaying;
    }
    if (_youtubeController != null) {
      return _youtubeController!.value.isPlaying;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Dedicated trailer player: opens in landscape as before; rotation is
    // allowed on this page only. (AppOrientation is a no-op on TV.)
    unawaited(AppOrientation.enterPlayer(this, landscapeFirst: true));
    // Android TV is always landscape with no system bars; switching modes
    // there only reconfigures the video surface (freeze / misplaced video).
    if (!_isAndroidTvBuild) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    if (_hasUrl) _initPlayer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Not on `inactive`: that is a transient focus loss (TV volume bar,
    // system overlays) and the trailer never resumed afterwards.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(_player?.pause());
      unawaited(_androidController?.pause());
      _youtubeController?.pause();
    }
  }

  Future<void> _initPlayer() async {
    if (kDebugMode) {
      debugPrint(_youtubeId == null
          ? 'TRAILER_FLOW: Opening direct trailer player'
          : 'TRAILER_FLOW: Opening YouTube trailer player');
    }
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
          hideControls: true,
        ),
      )..addListener(() {
          if (!mounted) return;
          _youtubeController!.value.isPlaying
              ? WakelockPlus.enable()
              : WakelockPlus.disable();
          setState(() {});
        });

      if (mounted) {
        setState(() => _initialized = true);
        _scheduleHideControls();
      }
      return;
    }

    final uri = Uri.tryParse(_trailerUrl);
    if (uri == null || !uri.hasScheme) {
      if (mounted) setState(() => _hasError = true);
      return;
    }

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      final controller = native_video.VideoPlayerController.networkUrl(uri);
      try {
        await controller.initialize();
        await controller.setVolume(_isMuted ? 0 : 1);
        if (!mounted) {
          await controller.dispose();
          return;
        }
        _androidController = controller;
        controller.addListener(_onAndroidValueChanged);
        await controller.play();
        WakelockPlus.enable();
        setState(() => _initialized = true);
        _scheduleHideControls();
        return;
      } catch (error) {
        await controller.dispose();
        if (mounted) setState(() => _hasError = true);
        return;
      }
    }

    final player = Player();
    final controller = VideoController(player);

    try {
      _subscriptions
        ..add(player.stream.playing.listen((playing) {
          if (!mounted) return;
          if (playing) {
            WakelockPlus.enable();
            _scheduleHideControls();
          } else {
            WakelockPlus.disable();
          }
          if (mounted) setState(() {});
        }))
        ..add(player.stream.completed.listen((completed) {
          if (completed && !_historySaved) {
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
          if (mounted) setState(() => _hasError = true);
        }));

      SecurityDebugLog.event(
        'TRAILER',
        'Passing the direct backend trailer URL to media_kit.',
      );
      await player.open(Media(_trailerUrl), play: true);
      await player.setVolume(_isMuted ? 0 : 100);

      if (!mounted) {
        await player.dispose();
        return;
      }

      setState(() {
        _player = player;
        _videoController = controller;
        _initialized = true;
      });
      _scheduleHideControls();
    } catch (error) {
      await player.dispose();
      if (mounted) setState(() => _hasError = true);
    }
  }

  void _scheduleHideControls() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _isPlaying) {
        setState(() => _showControls = false);
      }
    });
  }

  void _showControlsTemporarily() {
    _hideControlsTimer?.cancel();
    if (!_showControls) {
      setState(() => _showControls = true);
    }
    _scheduleHideControls();
  }

  Future<void> _saveHistory() async {
    try {
      final user = await LocalSharePreferences.localSharePreferences.getUser();
      if (user == null) return;

      final body = {
        "contentId": widget.content.id,
        "resumeTime": _player?.state.position.toString() ?? "0:00",
        "selectedLanguage":
            widget.content.languageList?.first.language ?? "Unknown",
        "userId": user.id,
        "viewDate": DateTime.now().toUtc().toIso8601String(),
      };

      await ApiHelper().postApiWithBody(ApiConstant.saveViewHistory, body);
    } catch (_) {}
  }

  void _seekBy(Duration offset) {
    _showControlsTemporarily();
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
    final androidController = _androidController;
    if (androidController != null) {
      unawaited(androidController.seekTo(boundedSeekPosition(
        position: androidController.value.position,
        duration: androidController.value.duration,
        offset: offset,
      )));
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
    _hideControlsTimer?.cancel();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();

    final player = _player;
    final androidController = _androidController;
    _player = null;
    _videoController = null;
    _androidController = null;
    if (player != null) {
      try {
        await player.pause();
      } catch (_) {}
      await player.dispose();
    }
    if (androidController != null) {
      androidController.removeListener(_onAndroidValueChanged);
      await androidController.pause();
      await androidController.dispose();
    }
  }

  void _onAndroidValueChanged() {
    if (!mounted) return;
    if (_androidController?.value.isPlaying ?? false) {
      WakelockPlus.enable();
    } else {
      WakelockPlus.disable();
    }
    setState(() {});
  }

  @override
  void dispose() {
    _tvPlayFocusNode.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _hideControlsTimer?.cancel();
    unawaited(_disposePlayer());
    _youtubeController?.dispose();
    WakelockPlus.disable();

    if (!_isAndroidTvBuild) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    // Portrait-only again once no other player page is open (TV: stays
    // landscape; AppOrientation is a no-op there).
    unawaited(AppOrientation.exitPlayer(this));
    if (kDebugMode) {
      debugPrint('TRAILER_FLOW: Trailer player disposed');
    }

    super.dispose();
  }

  void _togglePlayback() {
    _showControlsTemporarily();
    final youtube = _youtubeController;
    if (youtube != null) {
      if (youtube.value.isPlaying) {
        youtube.pause();
      } else {
        youtube.play();
      }
      setState(() {});
      return;
    }
    final androidController = _androidController;
    if (androidController != null) {
      if (androidController.value.isPlaying) {
        unawaited(androidController.pause());
      } else {
        unawaited(androidController.play());
      }
      setState(() {});
      return;
    }
    final player = _player;
    if (player != null) {
      unawaited(player.playOrPause());
      setState(() {});
    }
  }

  void _toggleMute() {
    _showControlsTemporarily();
    final newMuted = !_isMuted;
    _isMuted = newMuted;
    if (_player != null) {
      _player!.setVolume(newMuted ? 0 : 100);
    }
    if (_androidController != null) {
      unawaited(_androidController!.setVolume(newMuted ? 0.0 : 1.0));
    }
    if (_youtubeController != null) {
      newMuted ? _youtubeController!.mute() : _youtubeController!.unMute();
    }
    setState(() {});
  }

  KeyEventResult _handleRemoteKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final wasHidden = !_showControls;
    _showControlsTemporarily();
    final key = event.logicalKey;
    // Android TV: when the controls were hidden, OK/arrows just bring them
    // back (with focus on Play) instead of acting on an invisible button.
    if (wasHidden &&
        ResponsiveWidget.isAndroidTv(context) &&
        (OttTvRemoteKey.isDirectional(key) ||
            OttTvRemoteKey.activate.contains(key))) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tvPlayFocusNode.context != null) {
          _tvPlayFocusNode.requestFocus();
        }
      });
      return KeyEventResult.handled;
    }
    if (OttTvRemoteKey.playPause.contains(key) ||
        key == LogicalKeyboardKey.space) {
      _togglePlayback();
      return KeyEventResult.handled;
    }
    if (OttTvRemoteKey.fastForward.contains(key)) {
      _seekBy(const Duration(seconds: 10));
      return KeyEventResult.handled;
    }
    if (OttTvRemoteKey.rewind.contains(key)) {
      _seekBy(const Duration(seconds: -10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack ||
        key == LogicalKeyboardKey.gameButtonB) {
      Navigator.pop(context);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String _format(Duration d) {
    if (d == Duration.zero) return "00:00";
    String two(int n) => n.toString().padLeft(2, '0');
    return "${two(d.inMinutes.remainder(60))}:${two(d.inSeconds.remainder(60))}";
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _disposePlayer();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          autofocus: ResponsiveWidget.isTv(context),
          onKeyEvent: _handleRemoteKey,
          child: !_hasUrl
              ? Center(
                  child: Text(
                      AppLocalizations.of(context)!.playerTrailerUnavailable,
                      style: const TextStyle(color: Colors.white)),
                )
              : _hasError
                  ? Center(
                      child: Text(
                          AppLocalizations.of(context)!
                              .playerUnableToPlayTrailer,
                          style: const TextStyle(color: Colors.white)),
                    )
                  : !_initialized
                      ? Center(
                          child: CircularProgressIndicator(
                            color: Theme.of(context).primaryColor,
                          ),
                        )
                      : MouseRegion(
                          onHover: (_) => _showControlsTemporarily(),
                          child: GestureDetector(
                            onTap: () {
                              if (_showControls) {
                                setState(() => _showControls = false);
                              } else {
                                _showControlsTemporarily();
                              }
                            },
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Center(child: _playerSurface()),
                                _buildControlOverlay(),
                              ],
                            ),
                          ),
                        ),
        ),
      ),
    );
  }

  Widget _buildControlOverlay() {
    final title = widget.content.title ?? 'Trailer';
    // Android TV: overlay sized for the 540 px TV canvas (20 px safe gutter,
    // smaller transport icons). Presentation only.
    final tv = ResponsiveWidget.isAndroidTv(context);
    final edge = tv ? 20.0 : 16.0;
    final seekIconSize = tv ? 34.0 : 42.0;
    final playIconSize = tv ? 48.0 : 58.0;
    final transportGap = tv ? 28.0 : 36.0;
    return AnimatedOpacity(
      opacity: _showControls ? 1.0 : 0.0,
      duration: const Duration(milliseconds: 250),
      child: IgnorePointer(
        ignoring: !_showControls,
        // Android TV: hidden controls must not keep the remote focus,
        // otherwise OK presses an invisible button.
        child: ExcludeFocus(
        excluding: !_showControls && ResponsiveWidget.isAndroidTv(context),
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.black87,
                Colors.transparent,
                Colors.transparent,
                Colors.black87,
              ],
              stops: [0.0, 0.25, 0.72, 1.0],
            ),
          ),
          child: SafeArea(
            child: Stack(
              children: [
                Positioned(
                  top: 10,
                  left: edge,
                  right: edge,
                  child: Row(
                    children: [
                      OttTvFocus(
                        onTap: () => Navigator.pop(context),
                        borderRadius: 24,
                        semanticLabel: 'Back',
                        child: IconButton(
                          icon: const Icon(Icons.arrow_back_ios_new_rounded,
                              color: Colors.white),
                          onPressed: () => Navigator.pop(context),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: tv ? 16 : 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      OttTvFocus(
                        onTap: _toggleMute,
                        borderRadius: 24,
                        semanticLabel: _isMuted ? 'Unmute' : 'Mute',
                        child: IconButton(
                          icon: Icon(
                            _isMuted
                                ? Icons.volume_off_rounded
                                : Icons.volume_up_rounded,
                            color: Colors.white,
                          ),
                          onPressed: _toggleMute,
                        ),
                      ),
                      const SizedBox(width: 8),
                      OttTvFocus(
                        onTap: () => Navigator.pop(context),
                        borderRadius: 24,
                        semanticLabel: 'Close Full Screen',
                        child: IconButton(
                          icon: const Icon(
                            Icons.fullscreen_exit_rounded,
                            color: Colors.white,
                          ),
                          onPressed: () => Navigator.pop(context),
                        ),
                      ),
                    ],
                  ),
                ),
                Center(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      OttTvFocus(
                        onTap: () => _seekBy(const Duration(seconds: -10)),
                        borderRadius: 30,
                        semanticLabel: 'Rewind 10 seconds',
                        child: IconButton(
                          iconSize: seekIconSize,
                          icon: const Icon(Icons.replay_10_rounded,
                              color: Colors.white),
                          onPressed: () =>
                              _seekBy(const Duration(seconds: -10)),
                        ),
                      ),
                      SizedBox(width: transportGap),
                      OttTvFocus(
                        autofocus: true,
                        focusNode: _tvPlayFocusNode,
                        onTap: _togglePlayback,
                        borderRadius: 36,
                        semanticLabel: _isPlaying ? 'Pause' : 'Play',
                        child: IconButton(
                          iconSize: playIconSize,
                          icon: Icon(
                            _isPlaying
                                ? Icons.pause_circle_filled_rounded
                                : Icons.play_circle_filled_rounded,
                            color: Colors.white,
                          ),
                          onPressed: _togglePlayback,
                        ),
                      ),
                      SizedBox(width: transportGap),
                      OttTvFocus(
                        onTap: () => _seekBy(const Duration(seconds: 10)),
                        borderRadius: 30,
                        semanticLabel: 'Forward 10 seconds',
                        child: IconButton(
                          iconSize: seekIconSize,
                          icon: const Icon(Icons.forward_10_rounded,
                              color: Colors.white),
                          onPressed: () =>
                              _seekBy(const Duration(seconds: 10)),
                        ),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  bottom: 14,
                  left: tv ? edge : 24,
                  right: tv ? edge : 24,
                  child: Row(
                    children: [
                      Text(
                        _format(_currentPosition),
                        style: const TextStyle(
                            color: Colors.white, fontSize: 13),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _buildProgressSlider(),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        _format(_totalDuration),
                        style: const TextStyle(
                            color: Colors.white, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        ),
      ),
    );
  }

  Widget _buildProgressSlider() {
    final durationMs = _totalDuration.inMilliseconds;
    final posMs = _currentPosition.inMilliseconds;
    if (durationMs <= 0) {
      return const LinearProgressIndicator(
        value: 0,
        color: Colors.redAccent,
        backgroundColor: Colors.white24,
      );
    }
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 4,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
        activeTrackColor: Theme.of(context).primaryColor,
        inactiveTrackColor: Colors.white24,
        thumbColor: Theme.of(context).primaryColor,
      ),
      // Android TV: a focused Slider swallows all arrow keys, trapping the
      // remote. Seeking is done with the rewind/forward controls instead.
      child: ExcludeFocus(
        excluding: ResponsiveWidget.isAndroidTv(context),
        child: Slider(
        min: 0,
        max: durationMs.toDouble(),
        value: posMs.clamp(0, durationMs).toDouble(),
        onChanged: (value) {
          final target = Duration(milliseconds: value.round());
          if (_player != null) {
            _player!.seek(target);
          } else if (_androidController != null) {
            _androidController!.seekTo(target);
          } else if (_youtubeController != null) {
            _youtubeController!.seekTo(target);
          }
          setState(() {});
        },
      ),
      ),
    );
  }

  Widget _playerSurface() {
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
            child: YoutubePlayer(
              controller: _youtubeController!,
              width: width,
              aspectRatio: aspectRatio,
              showVideoProgressIndicator: false,
            ),
          );
        },
      );
    }

    final androidController = _androidController;
    if (androidController != null && androidController.value.isInitialized) {
      return SizedBox.expand(
        child: FittedBox(
          fit: BoxFit.contain,
          child: SizedBox(
            width: androidController.value.size.width > 0
                ? androidController.value.size.width
                : 1920,
            height: androidController.value.size.height > 0
                ? androidController.value.size.height
                : 1080,
            child: native_video.VideoPlayer(androidController),
          ),
        ),
      );
    }

    final player = _player;
    final controller = _videoController;
    if (player == null || controller == null) {
      return const SizedBox.shrink();
    }

    return SizedBox.expand(
      child: Video(
        controller: controller,
        fit: BoxFit.contain,
        fill: Colors.black,
        controls: NoVideoControls,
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
    with WidgetsBindingObserver {
  Player? _player;
  VideoController? _videoController;
  native_video.VideoPlayerController? _androidController;
  YoutubePlayerController? _youtubeController;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  bool _showControls = false;
  bool _isDisposed = false;
  bool _hasError = false;
  bool _isMuted = false;
  int _initToken = 0;
  Future<void>? _initializationFuture;
  bool _manuallyPaused = false;
  bool _appIsActive = true;

  String get _trailerUrl =>
      DirectTrailerSource.fromBackend(widget.trailerUrl) ?? '';
  String? get _youtubeId => _extractYoutubeId(_trailerUrl);

  Duration get _currentPosition {
    if (_player != null) return _player!.state.position;
    if (_androidController != null && _androidController!.value.isInitialized) {
      return _androidController!.value.position;
    }
    if (_youtubeController != null) return _youtubeController!.value.position;
    return Duration.zero;
  }

  Duration get _totalDuration {
    if (_player != null) return _player!.state.duration;
    if (_androidController != null && _androidController!.value.isInitialized) {
      return _androidController!.value.duration;
    }
    if (_youtubeController != null) {
      return _youtubeController!.value.metaData.duration;
    }
    return Duration.zero;
  }

  bool get _isPlaying {
    final android = _androidController;
    if (android != null && android.value.isInitialized) {
      return android.value.isPlaying;
    }
    final player = _player;
    if (player != null) {
      return player.state.playing;
    }
    final youtube = _youtubeController;
    if (youtube != null) {
      return youtube.value.isPlaying;
    }
    return false;
  }

  void _onControllerUpdate() {
    if (mounted) {
      setState(() {});
    }
  }

  void _stopAudio() {
    unawaited(_player?.setVolume(0));
    unawaited(_androidController?.setVolume(0));
    _youtubeController?.mute();
  }

  void _pauseTrailer() {
    _manuallyPaused = true;
    _stopAudio();
    unawaited(_player?.pause());
    unawaited(_androidController?.pause());
    _youtubeController?.pause();
    if (mounted) {
      setState(() {});
    }
  }

  void _playTrailer() {
    _manuallyPaused = false;
    if (!_appIsActive) return;

    final androidVol = _isMuted ? 0.0 : 1.0;
    unawaited(_androidController?.setVolume(androidVol));
    unawaited(_androidController?.play());

    final mediaKitVol = _isMuted ? 0.0 : 100.0;
    unawaited(_player?.setVolume(mediaKitVol));
    unawaited(_player?.play());

    if (_youtubeController != null) {
      if (_isMuted) {
        _youtubeController!.mute();
      } else {
        _youtubeController!.unMute();
      }
      _youtubeController!.play();
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _togglePlayPause() {
    if (_isPlaying) {
      _pauseTrailer();
    } else {
      _playTrailer();
    }
  }

  @override
  void initState() {
    super.initState();
    _isMuted = widget.muted;
    WidgetsBinding.instance.addObserver(this);
    _appIsActive = WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

    widget.controller.pause = _pauseTrailer;
    widget.controller.play = _playTrailer;
    widget.controller.stopAudio = _stopAudio;

    widget.controller.mute = () {
      if (mounted) setState(() => _isMuted = true);
      _stopAudio();
    };

    widget.controller.unmute = () {
      if (mounted) setState(() => _isMuted = false);
      if (_isPlaying) {
        unawaited(_player?.setVolume(100));
        unawaited(_androidController?.setVolume(1));
        _youtubeController?.unMute();
      }
    };
    widget.controller.disposePlayer = _disposeControllerAsync;
    widget.controller.isPlaying = () => _isPlaying;

    if (widget.trailerUrl?.isNotEmpty == true) {
      _initializationFuture = _init();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Ignore the transient `inactive` state (TV volume bar, overlays); it
    // made previews stop and restart on their own.
    if (state == AppLifecycleState.inactive) return;
    _appIsActive = state == AppLifecycleState.resumed;
    if (!_appIsActive) {
      _stopAudio();
      unawaited(_player?.pause());
      unawaited(_androidController?.pause());
      _youtubeController?.pause();
    } else if (widget.autoPlay && !_manuallyPaused) {
      _playTrailer();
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
      _youtubeController?.removeListener(_onControllerUpdate);
      _youtubeController?.dispose();
      final controller = YoutubePlayerController(
        initialVideoId: youtubeId,
        flags: YoutubePlayerFlags(
          autoPlay: widget.autoPlay,
          mute: _isMuted,
          loop: true,
        ),
      );

      if (!_isMuted && !_manuallyPaused) {
        controller.unMute();
      } else {
        controller.mute();
      }
      if (!widget.autoPlay || _manuallyPaused || !_appIsActive) {
        controller.pause();
      }

      if (_isDisposed || currentToken != _initToken) {
        controller.dispose();
        return;
      }

      controller.addListener(_onControllerUpdate);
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

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      final controller = native_video.VideoPlayerController.networkUrl(uri);
      try {
        await controller.initialize();
        if (_isDisposed || currentToken != _initToken || _manuallyPaused) {
          await controller.setVolume(0);
          await controller.pause();
          if (_isDisposed || currentToken != _initToken) {
            await controller.dispose();
            return;
          }
        }
        await controller.setLooping(true);
        final vol = (_isMuted || _manuallyPaused) ? 0.0 : 1.0;
        await controller.setVolume(vol);
        if (widget.autoPlay && !_manuallyPaused && _appIsActive) {
          await controller.play();
        } else {
          await controller.pause();
        }
        if (_isDisposed || currentToken != _initToken) {
          await controller.setVolume(0);
          await controller.pause();
          await controller.dispose();
          return;
        }
        controller.addListener(_onControllerUpdate);
        if (mounted) {
          setState(() {
            _hasError = false;
            _androidController = controller;
          });
        }
      } catch (error) {
        await controller.dispose();
        if (mounted && !_isDisposed) setState(() => _hasError = true);
      }
      return;
    }

    final player = Player();
    final controller = VideoController(player);

    try {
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
          if (completed &&
              !_isDisposed &&
              currentToken == _initToken &&
              widget.autoPlay &&
              !_manuallyPaused &&
              _appIsActive) {
            player.seek(Duration.zero);
            player.play();
          }
        }))
        ..add(player.stream.error.listen((error) {
          if (mounted && !_isDisposed) {
            setState(() => _hasError = true);
          }
        }));

      SecurityDebugLog.event(
        'TRAILER',
        'Passing the direct backend trailer URL to the embedded media_kit player.',
      );
      await player.open(Media(_trailerUrl), play: false);
      if (_isDisposed || currentToken != _initToken || _manuallyPaused) {
        await player.setVolume(0);
        await player.pause();
        if (_isDisposed || currentToken != _initToken) {
          await player.dispose();
          return;
        }
      }
      final vol = (_isMuted || _manuallyPaused) ? 0.0 : 100.0;
      await player.setVolume(vol);
      if (widget.autoPlay && !_manuallyPaused && _appIsActive) {
        await player.play();
      } else {
        await player.pause();
      }

      if (_isDisposed || currentToken != _initToken) {
        await player.setVolume(0);
        await player.pause();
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
    } catch (error) {
      await player.dispose();
      if (mounted && !_isDisposed) {
        setState(() => _hasError = true);
      }
    }
  }

  @override
  void didUpdateWidget(covariant TrailerPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trailerUrl != widget.trailerUrl) {
      _manuallyPaused = false;
      _disposeController();
      _hasError = false;
      if (widget.trailerUrl?.isNotEmpty == true) {
        _initializationFuture = _init();
      }
      return;
    }
    if (oldWidget.muted != widget.muted) {
      _isMuted = widget.muted;
      final vol = _isMuted ? 0.0 : 1.0;
      unawaited(_player?.setVolume(_isMuted ? 0 : 100));
      unawaited(_androidController?.setVolume(vol));
      widget.muted ? _youtubeController?.mute() : _youtubeController?.unMute();
    }
    if (oldWidget.autoPlay != widget.autoPlay) {
      if (widget.autoPlay && !_manuallyPaused && _appIsActive) {
        _playTrailer();
      } else {
        _pauseTrailer();
      }
    }
  }

  void _disposeController() {
    _initToken++;
    _stopAudio();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();

    _androidController?.removeListener(_onControllerUpdate);
    _youtubeController?.removeListener(_onControllerUpdate);

    final player = _player;
    final androidController = _androidController;
    _player = null;
    _videoController = null;
    _androidController = null;
    if (player != null) {
      unawaited(player.pause());
      unawaited(player.dispose());
    }
    if (androidController != null) {
      unawaited(androidController.pause());
      unawaited(androidController.dispose());
    }

    _youtubeController?.pause();
    _youtubeController?.dispose();
    _youtubeController = null;
  }

  Future<void> _disposeControllerAsync() async {
    _manuallyPaused = true;
    _initToken++;
    _stopAudio();
    unawaited(_player?.pause());
    unawaited(_androidController?.pause());
    _youtubeController?.pause();

    await _initializationFuture;
    _initializationFuture = null;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();

    _androidController?.removeListener(_onControllerUpdate);
    _youtubeController?.removeListener(_onControllerUpdate);

    final player = _player;
    final androidController = _androidController;
    _player = null;
    _videoController = null;
    _androidController = null;
    if (player != null) {
      SecurityDebugLog.event(
        'TRAILER',
        'Awaiting embedded trailer disposal before secure playback.',
      );
      await player.dispose();
      SecurityDebugLog.event(
        'TRAILER',
        'Embedded trailer disposal completed before secure playback.',
      );
    }
    if (androidController != null) {
      await androidController.pause();
      await androidController.dispose();
    }
    _youtubeController?.pause();
    _youtubeController?.dispose();
    _youtubeController = null;
  }

  @override
  void dispose() {
    _isDisposed = true;
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.pause = null;
    widget.controller.play = null;
    widget.controller.mute = null;
    widget.controller.unmute = null;
    widget.controller.stopAudio = null;
    widget.controller.disposePlayer = null;
    widget.controller.isPlaying = null;
    _disposeController();
    super.dispose();
  }

  String _format(Duration d) {
    if (d == Duration.zero) return "00:00";
    String two(int n) => n.toString().padLeft(2, '0');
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
    final androidController = _androidController;
    if (androidController != null) {
      unawaited(androidController.seekTo(boundedSeekPosition(
        position: androidController.value.position,
        duration: androidController.value.duration,
        offset: offset,
      )));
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

  /// TV / overlay play-pause: routes through final_ott's pause/play so audio
  /// is fully stopped while paused and the mute state is re-applied on play.
  void _togglePlayback() => _togglePlayPause();

  void _toggleMute() {
    setState(() {
      _isMuted = !_isMuted;
    });

    if (_isPlaying) {
      if (_player != null) {
        unawaited(_player!.setVolume(_isMuted ? 0 : 100));
      }
      if (_androidController != null) {
        unawaited(_androidController!.setVolume(_isMuted ? 0 : 1));
      }
      if (_youtubeController != null) {
        if (_isMuted) {
          _youtubeController!.mute();
        } else {
          _youtubeController!.unMute();
        }
      }
    }
  }

  Future<void> _openFullscreenTrailer() async {
    final trailerUrl = _trailerUrl;
    if (trailerUrl.isEmpty) return;

    await _disposeControllerAsync();
    if (!mounted || _isDisposed) return;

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

    if (mounted && !_isDisposed) {
      _initializationFuture = _init();
    }
  }

  Widget _volumeButton({double rightOffset = 56, double bottomOffset = 8}) {
    return Positioned(
      right: rightOffset,
      bottom: bottomOffset,
      child: Semantics(
        button: true,
        label: _isMuted
            ? AppLocalizations.of(context)!.cardUnmuteTrailer
            : AppLocalizations.of(context)!.cardMuteTrailer,
        child: Material(
          color: Colors.black54,
          shape: const CircleBorder(),
          child: IconButton(
            padding: const EdgeInsets.all(4),
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            iconSize: 16,
            tooltip: _isMuted
                ? AppLocalizations.of(context)!.cardUnmuteTrailer
                : AppLocalizations.of(context)!.cardMuteTrailer,
            onPressed: _toggleMute,
            icon: Icon(
              _isMuted ? Icons.volume_off : Icons.volume_up,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }

  Widget _fullscreenButton() {
    return Positioned(
      right: 8,
      bottom: 8,
      child: Semantics(
        button: true,
        label: AppLocalizations.of(context)!.playerPlayTrailerFullscreen,
        child: Material(
          color: Colors.black54,
          shape: const CircleBorder(),
          child: IconButton(
            padding: const EdgeInsets.all(4),
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            iconSize: 16,
            tooltip: AppLocalizations.of(context)!.playerFullscreenTrailer,
            onPressed: _openFullscreenTrailer,
            icon: const Icon(
              Icons.fullscreen,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_hasError) {
      return AspectRatio(
        aspectRatio: 16 / 9,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: Text(
                AppLocalizations.of(context)!.playerTrailerUnavailable,
                style: TextStyle(color: Colors.white.withOpacity(0.7)),
              ),
            ),
            if (_trailerUrl.isNotEmpty) _fullscreenButton(),
          ],
        ),
      );
    }

    final isInitialized = (_youtubeController != null) ||
        (_androidController != null && _androidController!.value.isInitialized) ||
        (_player != null && _videoController != null);

    if (!isInitialized) {
      return AspectRatio(
        aspectRatio: 16 / 9,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: CircularProgressIndicator(
                color: Theme.of(context).primaryColor,
              ),
            ),
            if (_trailerUrl.isNotEmpty) ...[
              _volumeButton(),
              _fullscreenButton(),
            ],
          ],
        ),
      );
    }

    final isTv = ResponsiveWidget.isTv(context);
    final showOverlay = _showControls || isTv;

    return MouseRegion(
      onEnter: (_) => setState(() => _showControls = true),
      onExit: (_) => setState(() => _showControls = false),
      child: GestureDetector(
        onTap: () => setState(() => _showControls = !_showControls),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: Stack(
            fit: StackFit.expand,
            children: [
              _buildSurface(),
              if (showOverlay) ...[
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withOpacity(0.55),
                          Colors.transparent,
                          Colors.black.withOpacity(0.65),
                        ],
                        stops: const [0.0, 0.45, 1.0],
                      ),
                    ),
                  ),
                ),
                Center(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      OttTvFocus(
                        onTap: () => _seekPreviewBy(const Duration(seconds: -10)),
                        borderRadius: 24,
                        semanticLabel: 'Rewind 10s',
                        child: IconButton(
                          iconSize: 32,
                          icon: const Icon(
                            Icons.replay_10_rounded,
                            color: Colors.white,
                          ),
                          onPressed: () =>
                              _seekPreviewBy(const Duration(seconds: -10)),
                        ),
                      ),
                      const SizedBox(width: 16),
                      OttTvFocus(
                        onTap: _togglePlayback,
                        borderRadius: 28,
                        semanticLabel: _isPlaying
                            ? AppLocalizations.of(context)!.playerPauseTrailer
                            : AppLocalizations.of(context)!.playerPlayTrailerAction,
                        child: IconButton(
                          iconSize: 44,
                          icon: Icon(
                            _isPlaying
                                ? Icons.pause_circle_filled_rounded
                                : Icons.play_circle_filled_rounded,
                            color: Colors.white,
                          ),
                          onPressed: _togglePlayback,
                        ),
                      ),
                      const SizedBox(width: 16),
                      OttTvFocus(
                        onTap: () => _seekPreviewBy(const Duration(seconds: 10)),
                        borderRadius: 24,
                        semanticLabel: 'Forward 10s',
                        child: IconButton(
                          iconSize: 32,
                          icon: const Icon(
                            Icons.forward_10_rounded,
                            color: Colors.white,
                          ),
                          onPressed: () =>
                              _seekPreviewBy(const Duration(seconds: 10)),
                        ),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  left: 12,
                  right: 104,
                  bottom: 8,
                  child: Row(
                    children: [
                      Text(
                        _format(_currentPosition),
                        style:
                            const TextStyle(color: Colors.white, fontSize: 11),
                      ),
                      const SizedBox(width: 6),
                      Expanded(child: _buildSlider()),
                      const SizedBox(width: 6),
                      Text(
                        _format(_totalDuration),
                        style:
                            const TextStyle(color: Colors.white, fontSize: 11),
                      ),
                    ],
                  ),
                ),
              ],
              Positioned(
                top: 4,
                left: 4,
                child: OttTvFocus(
                  onTap: _toggleMute,
                  borderRadius: 20,
                  semanticLabel: _isMuted
                      ? AppLocalizations.of(context)!.cardUnmuteTrailer
                      : AppLocalizations.of(context)!.cardMuteTrailer,
                  child: IconButton(
                    iconSize: 22,
                    icon: Icon(
                      _isMuted
                          ? Icons.volume_off_rounded
                          : Icons.volume_up_rounded,
                      color: Colors.white,
                    ),
                    onPressed: _toggleMute,
                  ),
                ),
              ),
              Positioned(
                top: 4,
                right: 4,
                child: OttTvFocus(
                  onTap: _openFullscreenTrailer,
                  borderRadius: 20,
                  semanticLabel:
                      AppLocalizations.of(context)!.playerFullscreenTrailer,
                  child: IconButton(
                    iconSize: 22,
                    onPressed: _openFullscreenTrailer,
                    icon: const Icon(
                      Icons.fullscreen_rounded,
                      color: Colors.white,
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

  Widget _buildSurface() {
    if (_youtubeController != null) {
      return YoutubePlayer(
        controller: _youtubeController!,
        showVideoProgressIndicator: false,
      );
    }
    final androidController = _androidController;
    if (androidController != null && androidController.value.isInitialized) {
      return native_video.VideoPlayer(androidController);
    }
    if (_player != null && _videoController != null) {
      return Video(
        controller: _videoController!,
        fit: BoxFit.cover,
        controls: null,
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildSlider() {
    final durationMs = _totalDuration.inMilliseconds;
    final positionMs = _currentPosition.inMilliseconds;
    if (durationMs <= 0) {
      return const LinearProgressIndicator(
        value: 0,
        color: Colors.redAccent,
        backgroundColor: Colors.white24,
      );
    }

    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 3,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 4),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 8),
        activeTrackColor: Theme.of(context).primaryColor,
        inactiveTrackColor: Colors.white24,
        thumbColor: Theme.of(context).primaryColor,
      ),
      // Android TV: a focused Slider swallows all arrow keys, trapping the
      // remote. Seeking is done with the rewind/forward controls instead.
      child: ExcludeFocus(
        excluding: ResponsiveWidget.isAndroidTv(context),
        child: Slider(
        min: 0,
        max: durationMs.toDouble(),
        value: positionMs.clamp(0, durationMs).toDouble(),
        onChanged: (value) {
          final target = Duration(milliseconds: value.round());
          if (_player != null) {
            _player!.seek(target);
          } else if (_androidController != null) {
            _androidController!.seekTo(target);
          } else if (_youtubeController != null) {
            _youtubeController!.seekTo(target);
          }
          setState(() {});
        },
      ),
      ),
    );
  }
}

class TrailerPreviewController {
  VoidCallback? pause;
  VoidCallback? play;
  VoidCallback? mute;
  VoidCallback? unmute;
  VoidCallback? stopAudio;
  Future<void> Function()? disposePlayer;
  bool Function()? isPlaying;
}

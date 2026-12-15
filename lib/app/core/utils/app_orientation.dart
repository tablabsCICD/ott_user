import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Native side: MainActivity (`releasePortraitWhenUpright`).
const MethodChannel _androidOrientationChannel =
    MethodChannel('com.filmytell.ott/orientation');

/// App-wide orientation policy.
///
/// iPhone (same rule as Android phones): every regular screen is
/// portrait-only. Only media player pages allow rotation ([enterPlayer]):
/// the full-screen players and the trailer open in landscape, the Mini
/// Series player opens in portrait and may be rotated. When the last open
/// player closes, portrait-only is restored ([exitPlayer]). Info.plist keeps
/// Portrait + Landscape Left/Right so the players can rotate; the runtime
/// preference narrows regular screens to portrait.
///
/// iPad keeps free rotation. iOS only rotates the interface when the current
/// orientation stops being allowed, so after a landscape-only lock
/// [restoreDefault] first requests portrait, waits until the view is
/// actually portrait, and only then unlocks.
///
/// Android phones: every regular screen is portrait-only, whatever the
/// device's auto-rotate setting (MainActivity locks portrait at launch).
/// Only media player pages allow rotation ([enterPlayer]); when the last
/// open player closes, portrait-only is restored ([exitPlayer]). Android TV
/// / tablets keep the system orientation. Other platforms: portrait lock
/// after the player, no change at startup.
class AppOrientation {
  AppOrientation._();

  static int _generation = 0;

  /// Open media player pages (owner → opened landscape-first). The last one
  /// to close restores the app default, so a closing (old) player can never
  /// override the orientation of the player that replaced it.
  static final Map<Object, bool> _players = {};

  static bool get _isIOS =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// iPhones use a portrait default; iPads keep free rotation.
  static bool get _isPhone {
    final views = ServicesBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return true;
    final view = views.first;
    final size = view.physicalSize / view.devicePixelRatio;
    if (size.isEmpty) return true;
    return math.min(size.width, size.height) < 600;
  }

  static bool get _viewIsPortrait {
    final views = ServicesBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return true;
    final size = views.first.physicalSize;
    return size.isEmpty || size.height >= size.width;
  }

  /// Call once at startup, before [runApp]. (Android's launch portrait is
  /// applied natively in MainActivity, so this is a no-op there.)
  ///
  /// Also clears a landscape lock that survived a Dart restart (e.g. a hot
  /// restart while the player was open) — that lock is native state.
  static Future<void> applyLaunchDefault() async {
    // Android phones: portrait-only is applied natively in
    // MainActivity.onCreate, before any Flutter UI is drawn.
    if (!_isIOS) return;
    if (_isPhone) {
      // iPhone: regular screens are portrait-only.
      await restoreDefault();
    } else {
      _generation++;
      await SystemChrome.setPreferredOrientations(const <DeviceOrientation>[]);
    }
  }

  static bool get _isAndroidPhone => _isAndroid && _isPhone;

  static bool get _isIosPhone => _isIOS && _isPhone;

  /// A media player page opened ([owner] = its State).
  ///
  /// [landscapeFirst]: the existing full-screen players (movie, series
  /// episode, short film, offline, trailer) keep opening in landscape; on
  /// Android phones they also follow the device back to portrait once it
  /// has been held sideways. Otherwise (Mini Series, vertical content) the
  /// player opens in portrait and may be rotated to landscape.
  ///
  /// Orientation only: it never touches the player, its session or URLs.
  static Future<void> enterPlayer(
    Object owner, {
    required bool landscapeFirst,
  }) async {
    _players[owner] = landscapeFirst;
    final generation = ++_generation;
    if (_isIosPhone) {
      // iPhone: the player page is the only place rotation is allowed.
      await SystemChrome.setPreferredOrientations(landscapeFirst
          ? const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]
          : const [
              DeviceOrientation.portraitUp,
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]);
      return;
    }
    if (!_isAndroidPhone) {
      // iOS / TV / tablets / web: unchanged behaviour.
      if (landscapeFirst) {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      }
      return;
    }
    if (landscapeFirst) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      if (generation != _generation) return;
      await _invokeAndroid('allowPlayerRotationWhenSideways');
    } else {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
  }

  /// The player page [owner] is closing (back, gesture, close, error, any
  /// navigation away, dispose). Restores portrait-only once no other player
  /// page is open. Safe to call more than once.
  static Future<void> exitPlayer(Object owner) async {
    final landscapeFirst = _players.remove(owner);
    if (_players.isNotEmpty) return; // another player owns the orientation
    if (!_isAndroidPhone && !_isIosPhone && landscapeFirst != true) {
      return; // unchanged
    }
    await restoreDefault();
  }

  /// Open player pages (tests / diagnostics).
  @visibleForTesting
  static int get activePlayers => _players.length;

  @visibleForTesting
  static void debugReset() => _players.clear();

  /// Full-screen playback: landscape only.
  static Future<void> lockLandscape() {
    _generation++;
    return SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  /// Back to the regular-screen policy: portrait. iPhone stays portrait-only;
  /// on iPad the device may then be rotated freely again (the unlock happens
  /// in the background once the rotation has landed, so callers such as a
  /// pop are not delayed).
  static Future<void> restoreDefault() async {
    final generation = ++_generation;
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
    ]);
    if (_isAndroid) {
      // Phones: stays portrait-only (native side cancels any pending player
      // rotation release). TV / tablets: back to the system orientation.
      await _invokeAndroid('releasePortraitWhenUpright');
      return;
    }
    if (!_isIOS) return; // Other platforms: unchanged portrait lock.
    // iPhone: stays portrait-only. iPad: free rotation once upright.
    if (_isPhone) return;
    unawaited(_unlockWhenPortrait(generation));
  }

  /// Best-effort: without the native handler (tests, older builds) Android
  /// simply keeps the orientation Flutter requested.
  static Future<void> _invokeAndroid(String method) async {
    try {
      await _androidOrientationChannel.invokeMethod<void>(method);
    } on MissingPluginException {
      // Keep portrait.
    } on PlatformException {
      // Keep portrait.
    }
  }

  static Future<void> _unlockWhenPortrait(int generation) async {
    // Wait (bounded) for iOS to finish rotating to portrait.
    for (var i = 0; i < 20 && !_viewIsPortrait; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (generation != _generation) return;
    }
    // One more beat so the rotation animation is committed.
    await Future<void>.delayed(const Duration(milliseconds: 150));
    if (generation != _generation) return; // player re-locked meanwhile
    await SystemChrome.setPreferredOrientations(const <DeviceOrientation>[]);
  }
}

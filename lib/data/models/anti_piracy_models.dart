import 'package:flutter/foundation.dart';

enum DeviceIntegrityState { verified, unknown }

class DeviceIntegrityStatus {
  const DeviceIntegrityStatus({
    required this.rooted,
    required this.jailbroken,
    required this.emulator,
    this.state = DeviceIntegrityState.verified,
  });

  const DeviceIntegrityStatus.unknown()
      : rooted = false,
        jailbroken = false,
        emulator = false,
        state = DeviceIntegrityState.unknown;

  final bool rooted;
  final bool jailbroken;
  final bool emulator;
  final DeviceIntegrityState state;

  Map<String, dynamic> toJson() => {
        'rooted': rooted,
        'jailbroken': jailbroken,
        'emulator': emulator,
      };
}

class DeviceIdentity {
  const DeviceIdentity({
    required this.deviceId,
    required this.deviceType,
    required this.deviceName,
    required this.osVersion,
  });

  final String deviceId;
  final String deviceType;
  final String deviceName;
  final String osVersion;

  Map<String, dynamic> toRegistrationJson() => {
        'deviceId': deviceId,
        'deviceType': deviceType,
        'deviceName': deviceName,
        'osVersion': osVersion,
      };
}

class DeviceBinding {
  const DeviceBinding({
    required this.deviceId,
    required this.deviceType,
    required this.deviceName,
    required this.osVersion,
    required this.authorized,
    required this.blocked,
    required this.current,
  });

  final String deviceId;
  final String deviceType;
  final String deviceName;
  final String osVersion;
  final bool authorized;
  final bool blocked;
  final bool current;

  factory DeviceBinding.fromJson(
    Map<String, dynamic> json, {
    String? currentDeviceId,
  }) {
    final id = (json['deviceId'] ?? json['id'] ?? '').toString();
    final rawStatus = (json['authorizationState'] ?? json['status'] ?? '')
        .toString()
        .toUpperCase();
    final blocked = json['blocked'] == true || rawStatus == 'BLOCKED';
    final authorized = json['authorized'] == true ||
        rawStatus == 'AUTHORIZED' ||
        rawStatus == 'ACTIVE';
    return DeviceBinding(
      deviceId: id,
      deviceType: (json['deviceType'] ?? 'UNKNOWN').toString(),
      deviceName: (json['deviceName'] ?? 'Unknown device').toString(),
      osVersion: (json['osVersion'] ?? '-').toString(),
      authorized: authorized && !blocked,
      blocked: blocked,
      current: id.isNotEmpty && id == currentDeviceId,
    );
  }
}

class SignedPlaybackRequest {
  const SignedPlaybackRequest({
    required this.contentId,
    required this.deviceId,
    required this.playbackUrl,
    this.type = 'MOVIE',
    required this.country,
    required this.platform,
    required this.deviceIntegrity,
  });

  final String contentId;
  final String deviceId;
  final String playbackUrl;
  final String type;
  final String country;
  final String platform;
  final DeviceIntegrityStatus deviceIntegrity;

  Map<String, dynamic> toJson() => {
        'contentId': contentId,
        'deviceId': deviceId,
        'playbackUrl': playbackUrl,
        'type': type,
        'country': country,
        'platform': platform,
        'deviceIntegrity': deviceIntegrity.toJson(),
      };

  /// Body for POST /anti-piracy/playback/completion/signed-url. The backend
  /// uses its stored playback source and media duration, so playbackUrl is
  /// omitted; every other field is identical to the legacy request.
  Map<String, dynamic> toCompletionJson() =>
      Map<String, dynamic>.of(toJson())..remove('playbackUrl');
}

/// Attempt counters returned by the completion-counting endpoints. The
/// backend is the source of truth; null limits mean the title is unlimited.
@immutable
class PlaybackAttemptInfo {
  const PlaybackAttemptInfo({
    required this.maxAttempts,
    required this.attemptsUsed,
    required this.attemptsRemaining,
  });

  final int? maxAttempts;
  final int? attemptsUsed;
  final int? attemptsRemaining;

  bool get isUnlimited => maxAttempts == null && attemptsRemaining == null;

  /// Returns null when the response carries none of the attempt fields.
  static PlaybackAttemptInfo? fromJson(Map<String, dynamic> json) {
    if (!json.containsKey('maxAttempts') &&
        !json.containsKey('attemptsUsed') &&
        !json.containsKey('attemptsRemaining')) {
      return null;
    }
    return PlaybackAttemptInfo(
      maxAttempts: _asInt(json['maxAttempts']),
      attemptsUsed: _asInt(json['attemptsUsed']),
      attemptsRemaining: _asInt(json['attemptsRemaining']),
    );
  }

  static int? _asInt(dynamic value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  @override
  String toString() => 'PlaybackAttemptInfo(max=$maxAttempts, '
      'used=$attemptsUsed, remaining=$attemptsRemaining)';
}

/// Response of POST /anti-piracy/playback/completion/{sessionId}/progress.
@immutable
class PlaybackCompletionProgressResponse {
  const PlaybackCompletionProgressResponse({
    required this.sessionId,
    required this.durationMs,
    required this.watchedMs,
    required this.completed,
    required this.attempts,
  });

  final String sessionId;
  final int? durationMs;
  final int? watchedMs;
  final bool completed;
  final PlaybackAttemptInfo? attempts;

  factory PlaybackCompletionProgressResponse.fromJson(
    Map<String, dynamic> json,
  ) =>
      PlaybackCompletionProgressResponse(
        sessionId: (json['sessionId'] ?? '').toString(),
        durationMs: PlaybackAttemptInfo._asInt(json['durationMs']),
        watchedMs: PlaybackAttemptInfo._asInt(json['watchedMs']),
        completed: json['completed'] == true,
        attempts: PlaybackAttemptInfo.fromJson(json),
      );
}

class PlaybackTrackInfo {
  const PlaybackTrackInfo({
    required this.id,
    required this.label,
    required this.language,
    required this.url,
    required this.type,
    required this.format,
    this.isDefault = false,
  });

  final String id;
  final String label;
  final String language;
  final String url;
  final String type;
  final String format;
  final bool isDefault;

  bool get isSupportedHls =>
      url.isNotEmpty &&
      (type.toLowerCase() == 'hls' || format.toLowerCase() == 'm3u8');

  bool get isSupportedVtt =>
      url.isNotEmpty &&
      (format.toLowerCase() == 'vtt' ||
          Uri.tryParse(url)?.path.toLowerCase().endsWith('.vtt') == true);

  bool get isHls =>
      type.toLowerCase() == 'hls' || format.toLowerCase() == 'm3u8';

  bool get isVtt =>
      format.toLowerCase() == 'vtt' ||
      Uri.tryParse(url)?.path.toLowerCase().endsWith('.vtt') == true;

  factory PlaybackTrackInfo.fromJson(Map<String, dynamic> json) =>
      PlaybackTrackInfo(
        id: (json['id'] ?? '').toString().trim(),
        label: (json['label'] ?? '').toString().trim(),
        language: (json['language'] ?? '').toString().trim(),
        url: (json['url'] ?? '').toString().trim(),
        type: (json['type'] ?? '').toString().trim(),
        format: (json['format'] ?? '').toString().trim(),
        isDefault: json['default'] == true || json['isDefault'] == true,
      );
}

class SecureAudioTrack extends PlaybackTrackInfo {
  const SecureAudioTrack({
    required super.id,
    required super.label,
    required super.language,
    required super.url,
    required super.type,
    required super.format,
    super.isDefault = false,
  });

  factory SecureAudioTrack.fromJson(Map<String, dynamic> json) =>
      SecureAudioTrack(
        id: (json['id'] ?? '').toString().trim(),
        label: (json['label'] ?? '').toString().trim(),
        language: (json['language'] ?? '').toString().trim(),
        url: (json['url'] ?? '').toString().trim(),
        type: (json['type'] ?? '').toString().trim(),
        format: (json['format'] ?? '').toString().trim(),
        isDefault: json['default'] == true || json['isDefault'] == true,
      );
}

class SecureSubtitleTrack extends PlaybackTrackInfo {
  const SecureSubtitleTrack({
    required super.id,
    required super.label,
    required super.language,
    required super.url,
    required super.type,
    required super.format,
    super.isDefault = false,
  });

  factory SecureSubtitleTrack.fromJson(Map<String, dynamic> json) =>
      SecureSubtitleTrack(
        id: (json['id'] ?? '').toString().trim(),
        label: (json['label'] ?? '').toString().trim(),
        language: (json['language'] ?? '').toString().trim(),
        url: (json['url'] ?? '').toString().trim(),
        type: (json['type'] ?? '').toString().trim(),
        format: (json['format'] ?? '').toString().trim(),
        isDefault: json['default'] == true || json['isDefault'] == true,
      );
}

class SecurePlaybackConfig {
  const SecurePlaybackConfig({
    required this.playbackUrl,
    required this.httpHeaders,
    required this.authorizationType,
    required this.sessionId,
    required this.expiresAt,
    this.audioTracks = const [],
    this.subtitleTracks = const [],
  });

  final String playbackUrl;
  final Map<String, String> httpHeaders;
  final String authorizationType;
  final String sessionId;
  final DateTime expiresAt;
  final List<PlaybackTrackInfo> audioTracks;
  final List<PlaybackTrackInfo> subtitleTracks;

  bool get usesSignedCookies =>
      authorizationType == SignedPlaybackResponse.cloudFrontSignedCookies;

  bool get usesSignedUrl =>
      authorizationType == SignedPlaybackResponse.cloudFrontSignedUrl;
}

SecureAudioTrack? getAutomaticAudioTrack(List<SecureAudioTrack> tracks) {
  SecureAudioTrack? first;
  for (final track in tracks.where((track) => track.isSupportedHls)) {
    first ??= track;
    if (track.isDefault) return track;
  }
  return first;
}

SecureSubtitleTrack? getAutomaticSubtitleTrack(
  List<SecureSubtitleTrack> tracks,
) {
  SecureSubtitleTrack? first;
  for (final track in tracks.where((track) => track.isSupportedVtt)) {
    first ??= track;
    if (track.isDefault) return track;
  }
  return first;
}

class SignedPlaybackResponse {
  const SignedPlaybackResponse({
    required this.playbackUrl,
    required this.signedUrl,
    required this.authorizationType,
    required this.cookies,
    required this.sessionId,
    required this.expiresAt,
    required this.expiresAtEpochSeconds,
    this.audioTracks = const [],
    this.subtitleTracks = const [],
    String? cookieHeader,
    this.attempts,
  }) : _cookieHeader = cookieHeader;

  static const cloudFrontSignedCookies = 'CLOUDFRONT_SIGNED_COOKIES';
  static const cloudFrontSignedUrl = 'CLOUDFRONT_SIGNED_URL';
  static const requiredCookieNames = <String>{
    'CloudFront-Policy',
    'CloudFront-Signature',
    'CloudFront-Key-Pair-Id',
  };

  final String playbackUrl;
  final String signedUrl;
  final String authorizationType;
  final Map<String, String> cookies;
  final String sessionId;
  final DateTime expiresAt;
  final int expiresAtEpochSeconds;
  final List<SecureAudioTrack> audioTracks;
  final List<SecureSubtitleTrack> subtitleTracks;
  final String? _cookieHeader;

  /// Only populated by the completion-counting route; null on the legacy one.
  final PlaybackAttemptInfo? attempts;

  String get urlToPlay {
    final signed = signedUrl.trim();
    if (signed.isNotEmpty) {
      if (authorizationType == cloudFrontSignedUrl ||
          signed.contains('?') ||
          playbackUrl.trim().isEmpty) {
        return signed;
      }
    }
    return playbackUrl.trim().isNotEmpty ? playbackUrl.trim() : signed;
  }

  String get cookieHeader => _cookieHeader?.trim().isNotEmpty == true
      ? _cookieHeader!.trim()
      : requiredCookieNames
          .where((name) => cookies[name]?.isNotEmpty == true)
          .map((name) => '$name=${cookies[name]}')
          .join('; ');

  Map<String, String> get httpHeaders =>
      authorizationType == cloudFrontSignedCookies
          ? Map.unmodifiable({'Cookie': cookieHeader})
          : const {};

  bool get isValid => isValidAt(DateTime.now().toUtc());

  bool isValidAt(DateTime now) {
    final uri = Uri.tryParse(playbackUrl);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        (authorizationType == cloudFrontSignedUrl ||
            (authorizationType == cloudFrontSignedCookies &&
                cookieHeader.isNotEmpty &&
                !cookieHeader.contains(RegExp(r'[\r\n]')))) &&
        sessionId.isNotEmpty &&
        expiresAtEpochSeconds > now.toUtc().millisecondsSinceEpoch ~/ 1000 &&
        (authorizationType == cloudFrontSignedUrl ||
            requiredCookieNames.every((name) {
              final value = cookies[name];
              return value != null &&
                  value.isNotEmpty &&
                  !value.contains(RegExp(r'[;\r\n]'));
            }));
  }

  SecurePlaybackConfig toPlaybackConfig() {
    return SecurePlaybackConfig(
      playbackUrl: playbackUrl,
      httpHeaders: httpHeaders,
      authorizationType: authorizationType,
      sessionId: sessionId,
      expiresAt: expiresAt,
      audioTracks: audioTracks,
      subtitleTracks: subtitleTracks,
    );
  }

  factory SignedPlaybackResponse.fromJson(
    Map<String, dynamic> json, {
    DateTime? now,
    String? platform,
  }) {
    var playbackUrl = (json['playbackUrl'] ?? '').toString().trim();
    final signedUrl = (json['signedUrl'] ?? '').toString().trim();
    // Completion signed-url responses omit playbackUrl: derive it from the
    // signed URL (as final_ott does). HTTPS is still required.
    if (playbackUrl.isEmpty && signedUrl.isNotEmpty) {
      playbackUrl = signedUrl.split('?').first;
    }
    final uri = Uri.tryParse(playbackUrl);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      throw const FormatException('Invalid secure playback URL.');
    }

    var authorizationType =
        (json['authorizationType'] ?? '').toString().trim().toUpperCase();
    final rawCookieHeader = (json['cookieHeader'] ?? '').toString().trim();
    if (authorizationType.isEmpty) {
      authorizationType = platform == 'ANDROID' && rawCookieHeader.isNotEmpty
          ? cloudFrontSignedCookies
          : cloudFrontSignedUrl;
    }
    if (authorizationType != cloudFrontSignedCookies &&
        authorizationType != cloudFrontSignedUrl) {
      throw const FormatException('Unsupported playback authorization.');
    }

    final rawCookies = json['cookies'];
    final cookies = rawCookies is Map
        ? rawCookies.map(
            (key, value) => MapEntry(key.toString(), value.toString().trim()),
          )
        : <String, String>{};
    if (authorizationType == cloudFrontSignedCookies) {
      final headerIsValid = rawCookieHeader.isNotEmpty &&
          !rawCookieHeader.contains(RegExp(r'[\r\n]'));
      final cookiesAreValid = requiredCookieNames.every((name) {
        final value = cookies[name];
        return value != null &&
            value.isNotEmpty &&
            !value.contains(RegExp(r'[;\r\n]'));
      });
      if (!headerIsValid && !cookiesAreValid) {
        throw const FormatException('Missing CloudFront playback cookies.');
      }
    }

    final sessionId = (json['sessionId'] ?? '').toString().trim();
    if (sessionId.isEmpty) {
      throw const FormatException('Missing secure playback session.');
    }

    final rawEpoch = json['expiresAtEpochSeconds'];
    final epochNumber =
        rawEpoch is num ? rawEpoch : num.tryParse(rawEpoch?.toString() ?? '');
    final expiresAtEpochSeconds = epochNumber?.toInt() ?? 0;
    DateTime? expiresAt;
    if (expiresAtEpochSeconds > 0) {
      try {
        expiresAt = DateTime.fromMillisecondsSinceEpoch(
          expiresAtEpochSeconds * 1000,
          isUtc: true,
        );
      } on ArgumentError {
        expiresAt = null;
      }
    }
    if (expiresAt == null ||
        !expiresAt.isAfter((now ?? DateTime.now()).toUtc())) {
      throw const FormatException('Secure playback authorization has expired.');
    }

    return SignedPlaybackResponse(
      playbackUrl: playbackUrl,
      signedUrl: signedUrl,
      authorizationType: authorizationType,
      cookies: Map<String, String>.unmodifiable(cookies),
      sessionId: sessionId,
      expiresAt: expiresAt,
      expiresAtEpochSeconds: expiresAtEpochSeconds,
      cookieHeader: rawCookieHeader.isEmpty ? null : rawCookieHeader,
      audioTracks: _parseTrackList(
        json['audioTracks'],
        SecureAudioTrack.fromJson,
      ).where((track) => track.isSupportedHls).toList(growable: false),
      subtitleTracks: _parseTrackList(
        json['subtitleTracks'],
        SecureSubtitleTrack.fromJson,
      ).where((track) => track.isSupportedVtt).toList(growable: false),
      attempts: PlaybackAttemptInfo.fromJson(json),
    );
  }
}

List<T> _parseTrackList<T>(
  dynamic value,
  T Function(Map<String, dynamic>) parser,
) {
  if (value is! List) return const [];
  return value
      .whereType<Map>()
      .map((item) => parser(item.cast<String, dynamic>()))
      .toList(growable: false);
}

enum PlaybackAnalyticsEvent {
  start('PLAYBACK_START'),
  pause('PLAYBACK_PAUSE'),
  resume('PLAYBACK_RESUME'),
  stop('PLAYBACK_STOP');

  const PlaybackAnalyticsEvent(this.apiValue);
  final String apiValue;
}

class PlaybackAnalyticsRequest {
  const PlaybackAnalyticsRequest({
    required this.contentId,
    required this.deviceId,
    required this.sessionId,
    required this.country,
    required this.eventType,
  });

  final String contentId;
  final String deviceId;
  final String sessionId;
  final String country;
  final PlaybackAnalyticsEvent eventType;

  Map<String, dynamic> toJson() => {
        'contentId': contentId,
        'deviceId': deviceId,
        'sessionId': sessionId,
        'country': country,
        'eventType': eventType.apiValue,
      };
}

class WatermarkData {
  const WatermarkData({
    required this.userId,
    required this.userName,
    required this.email,
    required this.deviceId,
    required this.timestamp,
    required this.signature,
  });

  final String userId;
  final String userName;
  final String email;
  final String deviceId;
  final DateTime timestamp;
  final String signature;

  WatermarkData copyWith({
    String? userId,
    String? userName,
    String? email,
    String? deviceId,
    DateTime? timestamp,
    String? signature,
  }) {
    return WatermarkData(
      userId: userId ?? this.userId,
      userName: userName ?? this.userName,
      email: email ?? this.email,
      deviceId: deviceId ?? this.deviceId,
      timestamp: timestamp ?? this.timestamp,
      signature: signature ?? this.signature,
    );
  }

  factory WatermarkData.fromJson(Map<String, dynamic> json) {
    return WatermarkData(
      userId: (json['userId'] ?? '').toString(),
      userName: (json['userName'] ?? '').toString(),
      email: (json['email'] ?? '').toString(),
      deviceId: (json['deviceId'] ?? '').toString(),
      timestamp:
          DateTime.tryParse((json['timestamp'] ?? '').toString())?.toLocal() ??
              DateTime.now(),
      signature: (json['signature'] ?? '').toString(),
    );
  }

  String get displayText {
    final identity = maskEmail(email).isNotEmpty
        ? maskEmail(email)
        : (userId.isEmpty ? 'Viewer' : userId);
    final normalizedDevice = deviceId.replaceAll('-', '').toUpperCase();
    final shortDevice = normalizedDevice.length <= 6
        ? normalizedDevice
        : normalizedDevice.substring(normalizedDevice.length - 6);
    final local = timestamp.toLocal();
    final date = '${local.day.toString().padLeft(2, '0')}/'
        '${local.month.toString().padLeft(2, '0')}/'
        '${local.year} '
        '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
    return '$identity • $date';
  }

  static String maskEmail(String value) {
    final email = value.trim();
    final at = email.indexOf('@');
    if (at <= 0 || at == email.length - 1) return '';
    final local = email.substring(0, at);
    final visible =
        local.length <= 2 ? local.substring(0, 1) : local.substring(0, 2);
    return '$visible***${email.substring(at)}';
  }
}

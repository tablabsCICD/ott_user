import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/utils/security_debug_log.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/data/models/anti_piracy_models.dart';
import 'package:ott/app/core/utils/app_l10n.dart';

enum SecurePlaybackFailure {
  unauthenticated,
  accessDenied,
  notFound,
  rateLimited,
  server,
  network,
  invalidResponse,
  unsupportedPlatform,
  integrityUnavailable,
}

class SecurePlaybackException implements Exception {
  const SecurePlaybackException(
    this.failure,
    this.userMessage, {
    this.statusCode,
    this.code,
  });

  final SecurePlaybackFailure failure;
  final String userMessage;

  /// HTTP status of a rejected request (null for network/parse failures).
  final int? statusCode;

  /// Backend error code from the response body, upper-cased (for example
  /// PLAYBACK_COMPLETION_LIMIT_REACHED). Null when the body carries none.
  final String? code;

  bool get isTransient =>
      failure == SecurePlaybackFailure.network ||
      failure == SecurePlaybackFailure.server ||
      failure == SecurePlaybackFailure.rateLimited;

  @override
  String toString() => 'SecurePlaybackException($failure)';
}

typedef AccessTokenProvider = Future<String?> Function();

/// Backend error codes of the completion-based attempt-counting routes.
const playbackCompletionDisabledCode = 'PLAYBACK_COMPLETION_DISABLED';
const playbackCompletionSessionInactiveCode =
    'PLAYBACK_COMPLETION_SESSION_INACTIVE';
const playbackProgressTooEarlyCode = 'PLAYBACK_PROGRESS_TOO_EARLY';
const playbackCompletionLimitReachedCode = 'PLAYBACK_COMPLETION_LIMIT_REACHED';
const playbackDurationUnavailableCode = 'PLAYBACK_DURATION_UNAVAILABLE';

class AntiPiracyApiClient {
  AntiPiracyApiClient({
    http.Client? client,
    AccessTokenProvider? tokenProvider,
  })  : _client = client ?? http.Client(),
        _tokenProvider = tokenProvider ??
            (() => LocalSharePreferences.localSharePreferences.getAuthToken());

  final http.Client _client;
  final AccessTokenProvider _tokenProvider;

  Future<void> registerDevice(DeviceIdentity identity) async {
    await _request(
      'POST',
      Uri.parse(ApiConstant.antiPiracyDevices),
      body: identity.toRegistrationJson(),
    );
  }

  Future<List<DeviceBinding>> getDevices(
      {required String currentDeviceId}) async {
    final response = await _request(
      'GET',
      Uri.parse(ApiConstant.antiPiracyDevices),
      deviceManagement: true,
    );
    final decoded = _decode(response.body);
    dynamic raw;
    if (decoded is List) {
      raw = decoded;
    } else if (decoded is Map) {
      final data = decoded['data'];
      raw = data is Map ? data['devices'] : data ?? decoded['devices'];
    }
    if (raw is! List) {
      throw SecurePlaybackException(
        SecurePlaybackFailure.invalidResponse,
        appL10n().sysPlaybackDeviceListUnreadable,
      );
    }
    return raw
        .whereType<Map>()
        .map((item) => DeviceBinding.fromJson(
              item.cast<String, dynamic>(),
              currentDeviceId: currentDeviceId,
            ))
        .where((item) => item.deviceId.isNotEmpty)
        .toList();
  }

  Future<void> removeDevice(String deviceId) async {
    await _request(
      'DELETE',
      Uri.parse(ApiConstant.antiPiracyDevice(deviceId)),
      deviceManagement: true,
    );
  }

  Future<SignedPlaybackResponse> createSignedPlayback(
    SignedPlaybackRequest request,
  ) async {
    SecurityDebugLog.event(
      'API',
      'Requesting a signed playback URL from the security middleware.',
    );
    final response = await _request(
      'POST',
      Uri.parse(ApiConstant.signedPlaybackUrl),
      body: request.toJson(),
    );
    SecurityDebugLog.event(
      'API',
      'Signed playback response received; validating URL, session, and expiry.',
    );
    final decoded = _unwrapMap(_decode(response.body));
    try {
      final parsed = SignedPlaybackResponse.fromJson(
        decoded,
        serverNow: parseHttpDate(response.headers['date']),
        platform: request.platform,
      );
      SecurityDebugLog.event(
        'API',
        'Signed playback response parsed successfully; playback access authorized.',
      );
      return parsed;
    } on FormatException {
      SecurityDebugLog.event(
        'API',
        'Signed playback response parsing failed; invalid format.',
      );
      throw SecurePlaybackException(
        SecurePlaybackFailure.invalidResponse,
        appL10n().msgSecurePlaybackNotPrepared,
      );
    }
  }

  /// POST /anti-piracy/playback/completion/signed-url. Starts a new
  /// completion-counted watch, or (with [sessionId]) refreshes only the CDN
  /// credentials of that existing session without spending an attempt.
  Future<SignedPlaybackResponse> createCompletionSignedPlayback(
    SignedPlaybackRequest request, {
    String? sessionId,
  }) async {
    SecurityDebugLog.event(
      'API',
      sessionId == null
          ? 'Requesting a completion-counted playback session.'
          : 'Refreshing CDN credentials of the completion-counted session.',
    );
    final response = await _completionRequest(
      Uri.parse(ApiConstant.completionSignedPlaybackUrl(sessionId: sessionId)),
      request.toCompletionJson(),
    );
    final decoded = _unwrapMap(_decode(response.body));
    final returnedSessionId = (decoded['sessionId'] ?? '').toString().trim();
    if (returnedSessionId.isEmpty && sessionId == null) {
      // A completion session must be a real backend session; never synthesize.
      throw SecurePlaybackException(
        SecurePlaybackFailure.invalidResponse,
        appL10n().msgSecurePlaybackNotPrepared,
      );
    }
    try {
      return SignedPlaybackResponse.fromJson(
        {
          ...decoded,
          if (returnedSessionId.isEmpty && sessionId != null)
            'sessionId': sessionId,
        },
        serverNow: parseHttpDate(response.headers['date']),
        platform: request.platform,
      );
    } on FormatException {
      throw SecurePlaybackException(
        SecurePlaybackFailure.invalidResponse,
        appL10n().msgSecurePlaybackNotPrepared,
      );
    }
  }

  /// POST /anti-piracy/playback/completion/{sessionId}/progress. [body] is
  /// sent unchanged so that retries are byte-for-byte identical.
  Future<PlaybackCompletionProgressResponse> sendCompletionProgress(
    String sessionId,
    Map<String, dynamic> body,
  ) async {
    final response = await _completionRequest(
      Uri.parse(ApiConstant.completionPlaybackProgress(sessionId)),
      body,
    );
    final raw = response.body.trim();
    if (raw.isEmpty) {
      return PlaybackCompletionProgressResponse(
        sessionId: sessionId,
        durationMs: null,
        watchedMs: null,
        completed: body['completed'] == true,
        attempts: null,
      );
    }
    return PlaybackCompletionProgressResponse.fromJson(
      _unwrapMap(_decode(raw)),
    );
  }

  /// Completion requests reuse the shared transport, JWT, timeout and
  /// redacted logging. Rejections carry statusCode and backend code.
  Future<http.Response> _completionRequest(
    Uri uri,
    Map<String, dynamic> body,
  ) =>
      _request('POST', uri, body: body);

  Future<void> sendAnalytics(PlaybackAnalyticsRequest request) async {
    await _request(
      'POST',
      Uri.parse(ApiConstant.playbackAnalytics),
      body: request.toJson(),
      timeout: const Duration(seconds: 4),
    );
  }

  Future<WatermarkData> getWatermark({required String deviceId}) async {
    final response = await _request(
      'GET',
      Uri.parse(ApiConstant.currentWatermark),
      extraHeaders: {'X-Device-Id': deviceId},
    );
    return WatermarkData.fromJson(_unwrapMap(_decode(response.body)));
  }

  Future<http.Response> _request(
    String method,
    Uri uri, {
    Map<String, dynamic>? body,
    Map<String, String>? extraHeaders,
    Duration timeout = const Duration(seconds: 10),
    // Device list / remove (Device Management screen): failures carry the
    // backend's message or a general classified message, not playback text.
    bool deviceManagement = false,
  }) async {
    if (uri.scheme != 'https' && uri.scheme != 'http') {
      throw SecurePlaybackException(
        SecurePlaybackFailure.invalidResponse,
        appL10n().sysPlaybackSecureConnectionRequired,
      );
    }
    final token = (await _tokenProvider())?.trim();
    if (token == null || token.isEmpty) {
      SecurityDebugLog.event(
        'AUTH',
        'JWT is missing; secure API request was not sent.',
      );
      throw SecurePlaybackException(
        SecurePlaybackFailure.unauthenticated,
        appL10n().playerSessionExpired,
      );
    }

    try {
      SecurityDebugLog.event(
        'AUTH',
        'JWT is present and will be sent in the Authorization header.',
      );
      SecurityDebugLog.event(
        'API',
        '$method ${_safeEndpointName(uri)} started.',
      );
      final stopwatch = Stopwatch()..start();
      late http.Response response;
      final headers = {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
        ...?extraHeaders,
      };
      _logDiagnosticRequest(method, uri, body, extraHeaders);
      if (method == 'GET') {
        response = await _client.get(uri, headers: headers).timeout(timeout);
      } else if (method == 'POST') {
        response = await _client
            .post(uri, headers: headers, body: jsonEncode(body ?? const {}))
            .timeout(timeout);
      } else if (method == 'DELETE') {
        response = await _client.delete(uri, headers: headers).timeout(timeout);
      } else {
        throw UnsupportedError(method);
      }
      stopwatch.stop();
      _logDiagnosticResponse(method, uri, response);
      if (response.statusCode >= 200 && response.statusCode < 300) {
        SecurityDebugLog.event(
          'API',
          '$method ${_safeEndpointName(uri)} completed in ${stopwatch.elapsedMilliseconds}ms with HTTP ${response.statusCode}.',
        );
        return response;
      }
      SecurityDebugLog.event(
        'API',
        '$method ${_safeEndpointName(uri)} rejected in ${stopwatch.elapsedMilliseconds}ms with HTTP ${response.statusCode}.',
      );
      throw deviceManagement
          ? _mapDeviceStatus(response.statusCode, response.body)
          : _mapStatus(response.statusCode, response.body);
    } on SecurePlaybackException {
      rethrow;
    } on TimeoutException {
      SecurityDebugLog.event('API', 'Secure API request timed out.');
      throw SecurePlaybackException(
        SecurePlaybackFailure.network,
        deviceManagement
            ? appL10n().apiErrTimeout
            : appL10n().sysPlaybackServiceNoResponse,
      );
    } on http.ClientException catch (error) {
      SecurityDebugLog.event(
        'API',
        'Secure API request failed because of a network or CORS error.',
      );
      throw SecurePlaybackException(
        SecurePlaybackFailure.network,
        deviceManagement
            ? ApiErrors.fromException(error, source: 'devices')
                .message(appL10n())
            : appL10n().sysPlaybackCheckConnectionRetry,
      );
    } catch (error) {
      SecurityDebugLog.event(
        'API',
        'Secure API request failed before a valid response was available.',
      );
      throw SecurePlaybackException(
        SecurePlaybackFailure.network,
        deviceManagement
            ? ApiErrors.fromException(error, source: 'devices')
                .message(appL10n())
            : appL10n().sysPlaybackCheckConnectionRetry,
      );
    }
  }

  String _safeEndpointName(Uri uri) {
    final path = uri.path;
    if (path.endsWith('/anti-piracy/devices')) return 'device registration';
    if (path.contains('/anti-piracy/devices/')) return 'device removal';
    if (path.endsWith('/anti-piracy/playback/signed-url')) {
      return 'signed playback';
    }
    if (path.endsWith('/anti-piracy/playback/completion/signed-url')) {
      return 'completion signed playback';
    }
    if (path.contains('/anti-piracy/playback/completion/') &&
        path.endsWith('/progress')) {
      return 'completion progress';
    }
    if (path.endsWith('/anti-piracy/playback/analytics')) {
      return 'playback analytics';
    }
    if (path.endsWith('/watermark/current')) return 'watermark';
    return 'secure endpoint';
  }

  void _logDiagnosticRequest(
    String method,
    Uri uri,
    Map<String, dynamic>? body,
    Map<String, String>? extraHeaders,
  ) {
    final printableHeaders = <String, String>{
      'Authorization': 'Bearer <redacted>',
      'Content-Type': 'application/json',
      ...?extraHeaders,
    };
    final printableBody =
        body == null ? '<none>' : jsonEncode(_redactSensitiveFields(body));
    SecurityDebugLog.diagnostic(
      'REQUEST $method ${_diagnosticEndpoint(uri)} '
      'headers=${jsonEncode(printableHeaders)} body=$printableBody',
    );
  }

  void _logDiagnosticResponse(
    String method,
    Uri uri,
    http.Response response,
  ) {
    final rawBody = response.body.trim();
    var printableBody = rawBody.isEmpty ? '<empty>' : rawBody;
    if (rawBody.isNotEmpty) {
      try {
        printableBody = jsonEncode(
          _redactSensitiveFields(jsonDecode(rawBody)),
        );
      } catch (_) {
        // Non-JSON backend error text is useful for diagnosing 5xx responses.
      }
    }
    SecurityDebugLog.diagnostic(
      'RESPONSE $method ${_diagnosticEndpoint(uri)} '
      'status=${response.statusCode} body=$printableBody',
    );
  }

  String _diagnosticEndpoint(Uri uri) {
    var path = uri.path;
    // The completion progress path embeds the session ID; keep it redacted.
    final progress =
        RegExp(r'(/anti-piracy/playback/completion/)[^/]+(/progress)$');
    path = path.replaceFirstMapped(
      progress,
      (match) => '${match.group(1)}<redacted>${match.group(2)}',
    );
    return '${uri.scheme}://${uri.authority}$path';
  }

  dynamic _redactSensitiveFields(dynamic value) {
    if (value is List) {
      return value.map(_redactSensitiveFields).toList(growable: false);
    }
    if (value is Map) {
      return value.map((rawKey, rawValue) {
        final key = rawKey.toString();
        final normalizedKey = key.toLowerCase().replaceAll(RegExp(r'[-_]'), '');
        final sensitive = normalizedKey == 'authorization' ||
            normalizedKey.contains('token') ||
            normalizedKey == 'playbackurl' ||
            normalizedKey == 'signedurl' ||
            normalizedKey == 'signature' ||
            normalizedKey == 'sessionid' ||
            normalizedKey == 'cloudfrontpolicy' ||
            normalizedKey == 'cloudfrontsignature' ||
            normalizedKey == 'cloudfrontkeypairid' ||
            normalizedKey.contains('cookie') ||
            normalizedKey == 'email';
        return MapEntry(
          key,
          sensitive ? '<redacted>' : _redactSensitiveFields(rawValue),
        );
      });
    }
    return value;
  }

  /// Device list / remove rejection: same failure category and code as
  /// [_mapStatus], but the message is the backend's own (safe) message or a
  /// general one for the status — never secure-playback wording. 401 keeps
  /// the session-expired message.
  SecurePlaybackException _mapDeviceStatus(
      int statusCode, String responseBody) {
    final mapped = _mapStatus(statusCode, responseBody);
    if (statusCode == 401) return mapped;
    final failure = ApiFailure(
      kind: ApiErrors.kindForStatus(statusCode),
      statusCode: statusCode,
      backendMessage: ApiErrors.extractMessage(responseBody),
    );
    return SecurePlaybackException(
      mapped.failure,
      failure.message(appL10n()),
      statusCode: statusCode,
      code: mapped.code,
    );
  }

  SecurePlaybackException _mapStatus(int statusCode, String responseBody) {
    final code = _errorCode(responseBody);
    switch (statusCode) {
      case 401:
        return SecurePlaybackException(
          SecurePlaybackFailure.unauthenticated,
          appL10n().playerSessionExpired,
          statusCode: statusCode,
          code: code,
        );
      case 403:
      case 409:
        if (_isDeviceLimitResponse(responseBody)) {
          return SecurePlaybackException(
            SecurePlaybackFailure.accessDenied,
            appL10n().sysPlaybackDeviceLimitReached,
            statusCode: statusCode,
            code: code,
          );
        }
        if (code == playbackCompletionLimitReachedCode) {
          return SecurePlaybackException(
            SecurePlaybackFailure.accessDenied,
            _backendMessage(responseBody) ?? appL10n().sysPlaybackNotAllowed,
            statusCode: statusCode,
            code: code,
          );
        }
        return SecurePlaybackException(
          SecurePlaybackFailure.accessDenied,
          appL10n().sysPlaybackNotAllowed,
          statusCode: statusCode,
          code: code,
        );
      case 404:
        return SecurePlaybackException(
          SecurePlaybackFailure.notFound,
          appL10n().sysPlaybackContentOrSessionNotFound,
          statusCode: statusCode,
          code: code,
        );
      case 429:
        return SecurePlaybackException(
          SecurePlaybackFailure.rateLimited,
          appL10n().sysPlaybackTooManyRequests,
          statusCode: statusCode,
          code: code,
        );
      default:
        return SecurePlaybackException(
          SecurePlaybackFailure.server,
          appL10n().msgSecurePlaybackNotPrepared,
          statusCode: statusCode,
          code: code,
        );
    }
  }

  /// Backend error code from `code`, `errorCode` or `error`, upper-cased.
  String? _errorCode(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final nested = decoded['error'];
      final raw = decoded['code'] ??
          decoded['errorCode'] ??
          (nested is Map ? nested['code'] : nested);
      final value = raw?.toString().trim().toUpperCase() ?? '';
      return value.isEmpty ? null : value;
    } catch (_) {
      return null;
    }
  }

  String? _backendMessage(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final value = decoded['message']?.toString().trim() ?? '';
      return value.isEmpty ? null : value;
    } catch (_) {
      return null;
    }
  }

  bool _isDeviceLimitResponse(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return false;
      final code = (decoded['code'] ?? decoded['errorCode'] ?? '')
          .toString()
          .toUpperCase();
      final message = (decoded['message'] ?? '').toString().toLowerCase();
      return code.contains('DEVICE_LIMIT') ||
          message.contains('device limit') ||
          message.contains('maximum device');
    } catch (_) {
      return false;
    }
  }

  dynamic _decode(String body) {
    try {
      return jsonDecode(body);
    } catch (_) {
      throw SecurePlaybackException(
        SecurePlaybackFailure.invalidResponse,
        appL10n().msgSecurePlaybackNotPrepared,
      );
    }
  }

  Map<String, dynamic> _unwrapMap(dynamic decoded) {
    if (decoded is Map) {
      final map = decoded.cast<String, dynamic>();
      final data = map['data'];
      return data is Map ? data.cast<String, dynamic>() : map;
    }
    throw SecurePlaybackException(
      SecurePlaybackFailure.invalidResponse,
      appL10n().msgSecurePlaybackNotPrepared,
    );
  }
}

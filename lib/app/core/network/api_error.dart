import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:ott/l10n/app_localizations.dart';

/// Why a user-facing API request did not produce usable data.
///
/// Classification only: it never changes a request, a response contract or
/// any endpoint-specific business handling.
enum ApiErrorKind {
  /// HTTP 2xx whose body explicitly says `"success": false`.
  businessFailure,
  badRequest, // 400
  unauthorized, // 401
  forbidden, // 403
  notFound, // 404
  conflict, // 409
  validation, // 422
  tooManyRequests, // 429
  serverError, // 500 and other 5xx
  badGateway, // 502
  serviceUnavailable, // 503
  gatewayTimeout, // 504
  otherHttp, // any other non-2xx

  /// The device has no network route (offline, no DNS resolution).
  noInternet,

  /// No answer within the request timeout.
  timeout,

  /// The server could not be reached (refused, reset, TLS failure).
  serverUnreachable,

  /// Body could not be parsed or had an unexpected shape.
  invalidResponse,

  /// Anything else (programming error, plugin failure).
  unexpected,
}

/// A customer-safe description of one failed API request.
@immutable
class ApiFailure {
  const ApiFailure({
    required this.kind,
    this.statusCode,
    this.backendMessage,
    this.retryAfter,
  });

  final ApiErrorKind kind;
  final int? statusCode;

  /// The backend's own message when it is meaningful and safe to show.
  final String? backendMessage;

  /// From a `Retry-After` header (HTTP 429/503), when present.
  final Duration? retryAfter;

  /// Network-level failures (no HTTP response).
  bool get isConnectivity =>
      kind == ApiErrorKind.noInternet ||
      kind == ApiErrorKind.timeout ||
      kind == ApiErrorKind.serverUnreachable;

  /// The message to show: the backend's own safe message first, then a
  /// localized fallback for the error category.
  String message(AppLocalizations lang) =>
      backendMessage ?? ApiErrors.fallbackMessage(kind, lang);

  @override
  String toString() =>
      'ApiFailure(${kind.name}, http=${statusCode ?? '-'}, '
      'backendMessage=${backendMessage != null})';
}

/// Shared classification and message extraction for API failures.
abstract final class ApiErrors {
  /// Returns null when [response] is a usable success; otherwise the failure.
  ///
  /// A 2xx is a failure only when the body explicitly carries
  /// `"success": false` (endpoints without a `success` field are untouched).
  static ApiFailure? fromResponse(http.Response response, {String? source}) {
    final status = response.statusCode;
    final body = _decode(response.body);
    if (status >= 200 && status < 300) {
      if (body is Map && body['success'] == false) {
        final failure = ApiFailure(
          kind: ApiErrorKind.businessFailure,
          statusCode: status,
          backendMessage: extractMessage(body),
        );
        _log(source, failure, response.request);
        return failure;
      }
      return null;
    }
    final failure = ApiFailure(
      kind: kindForStatus(status),
      statusCode: status,
      backendMessage: extractMessage(body),
      retryAfter: _retryAfter(response.headers['retry-after']),
    );
    _log(source, failure, response.request);
    return failure;
  }

  /// Classifies an exception thrown while sending a request or parsing its
  /// answer. Works on mobile and web (no `dart:io` types are referenced).
  static ApiFailure fromException(Object error, {String? source}) {
    final failure = ApiFailure(kind: kindForException(error));
    _log(source, failure, null, error);
    return failure;
  }

  static ApiErrorKind kindForStatus(int status) {
    switch (status) {
      case 400:
        return ApiErrorKind.badRequest;
      case 401:
        return ApiErrorKind.unauthorized;
      case 403:
        return ApiErrorKind.forbidden;
      case 404:
        return ApiErrorKind.notFound;
      case 409:
        return ApiErrorKind.conflict;
      case 422:
        return ApiErrorKind.validation;
      case 429:
        return ApiErrorKind.tooManyRequests;
      case 502:
        return ApiErrorKind.badGateway;
      case 503:
        return ApiErrorKind.serviceUnavailable;
      case 504:
        return ApiErrorKind.gatewayTimeout;
    }
    return status >= 500 ? ApiErrorKind.serverError : ApiErrorKind.otherHttp;
  }

  static ApiErrorKind kindForException(Object error) {
    if (error is TimeoutException) return ApiErrorKind.timeout;
    if (error is FormatException ||
        error is TypeError ||
        error is RangeError ||
        error is NoSuchMethodError) {
      return ApiErrorKind.invalidResponse;
    }
    final type = error.runtimeType.toString();
    final text = error.toString().toLowerCase();
    final isNetwork = error is http.ClientException ||
        type.contains('SocketException') ||
        type.contains('HandshakeException') ||
        type.contains('TlsException') ||
        type.contains('HttpException');
    if (!isNetwork) return ApiErrorKind.unexpected;
    if (text.contains('timed out')) return ApiErrorKind.timeout;
    if (text.contains('failed host lookup') ||
        text.contains('no address associated') ||
        text.contains('network is unreachable') ||
        text.contains('no route to host') ||
        text.contains('not connected to the internet') ||
        text.contains('internet connection appears to be offline')) {
      return ApiErrorKind.noInternet;
    }
    return ApiErrorKind.serverUnreachable;
  }

  /// The backend's customer-safe message from a decoded body or raw text,
  /// using only fields the Filmytell APIs return (`message`, `error`,
  /// `errorMessage`, `error_description`, `detail`, `errors`). Raw HTML,
  /// stack traces, SQL and framework defaults are never returned.
  static String? extractMessage(Object? body) {
    final decoded = body is String ? _decode(body) : body;
    if (decoded is! Map) return null;
    for (final key in const [
      'message',
      'errorMessage',
      'error_description',
      'detail',
      'error',
    ]) {
      final value = decoded[key];
      final safe = value is String
          ? safeMessage(value)
          : value is Map
              ? extractMessage(value)
              : null;
      if (safe != null) return safe;
    }
    final errors = decoded['errors'];
    if (errors is List) {
      for (final e in errors) {
        final safe = e is String
            ? safeMessage(e)
            : e is Map
                ? extractMessage(e) ?? safeMessage(e['defaultMessage'])
                : null;
        if (safe != null) return safe;
      }
    } else if (errors is Map) {
      for (final e in errors.values) {
        final safe = e is String
            ? safeMessage(e)
            : e is List && e.isNotEmpty
                ? safeMessage(e.first)
                : null;
        if (safe != null) return safe;
      }
    }
    return null;
  }

  /// [raw] when it reads as a message for a customer; null for technical
  /// text (HTML, stack traces, SQL, exception names, framework defaults).
  static String? safeMessage(Object? raw) {
    if (raw is! String) return null;
    final text = raw.trim();
    if (text.isEmpty || text.length > 240) return null;
    final lower = text.toLowerCase();
    const generic = {
      'null',
      'undefined',
      'error',
      'failed',
      'failure',
      'no message available',
      'internal server error',
      'bad request',
      'bad gateway',
      'service unavailable',
      'gateway timeout',
      'not found',
      'forbidden',
      'unauthorized',
      'conflict',
      'too many requests',
      'unprocessable entity',
    };
    if (generic.contains(lower)) return null;
    const technical = [
      '<html',
      '<!doctype',
      '<body',
      'exception',
      'stacktrace',
      'stack trace',
      '\tat ',
      ' at java.',
      ' at org.',
      'java.',
      'javax.',
      'org.springframework',
      'org.hibernate',
      'sql',
      'jdbc',
      'select ',
      'insert into',
      'nullpointer',
      'traceback',
      '/var/',
      '/home/',
      'localhost',
      '127.0.0.1',
      'nginx',
      'could not execute',
      'constraint',
    ];
    for (final marker in technical) {
      if (lower.contains(marker)) return null;
    }
    return text;
  }

  /// Localized fallback for each category.
  static String fallbackMessage(ApiErrorKind kind, AppLocalizations lang) {
    switch (kind) {
      case ApiErrorKind.badRequest:
        return lang.apiErrBadRequest;
      case ApiErrorKind.unauthorized:
        return lang.apiErrUnauthorized;
      case ApiErrorKind.forbidden:
        return lang.apiErrForbidden;
      case ApiErrorKind.notFound:
        return lang.apiErrNotFound;
      case ApiErrorKind.conflict:
        return lang.apiErrConflict;
      case ApiErrorKind.validation:
        return lang.apiErrValidation;
      case ApiErrorKind.tooManyRequests:
        return lang.apiErrTooManyRequests;
      case ApiErrorKind.serverError:
        return lang.apiErrServer;
      case ApiErrorKind.badGateway:
        return lang.apiErrBadGateway;
      case ApiErrorKind.serviceUnavailable:
        return lang.apiErrServiceUnavailable;
      case ApiErrorKind.gatewayTimeout:
        return lang.apiErrGatewayTimeout;
      case ApiErrorKind.noInternet:
        return lang.apiErrNoInternet;
      case ApiErrorKind.timeout:
        return lang.apiErrTimeout;
      case ApiErrorKind.serverUnreachable:
        return lang.apiErrServerUnreachable;
      case ApiErrorKind.invalidResponse:
        return lang.apiErrInvalidResponse;
      case ApiErrorKind.businessFailure:
      case ApiErrorKind.otherHttp:
      case ApiErrorKind.unexpected:
        return lang.apiErrUnexpected;
    }
  }

  static Object? _decode(String body) {
    if (body.isEmpty) return null;
    try {
      return jsonDecode(body);
    } catch (_) {
      return null;
    }
  }

  static Duration? _retryAfter(String? header) {
    final seconds = int.tryParse(header?.trim() ?? '');
    if (seconds == null || seconds < 0) return null;
    return Duration(seconds: seconds.clamp(0, 3600));
  }

  /// Debug builds only. Logs the route without query string (no tokens,
  /// OTPs, signed URLs or personal data).
  static void _log(String? source, ApiFailure failure,
      [http.BaseRequest? request, Object? error]) {
    if (!kDebugMode) return;
    final route = request == null
        ? '-'
        : '${request.method} ${request.url.path}';
    debugPrint('[API_ERROR] source=${source ?? '-'} route=$route '
        'kind=${failure.kind.name} http=${failure.statusCode ?? '-'} '
        'backendMessage=${failure.backendMessage != null} '
        'exception=${error?.runtimeType ?? '-'}');
  }
}

/// Thrown by services so callers can show the classified, customer-safe
/// message. [toString] never contains a response body or URL.
class ApiException implements Exception {
  const ApiException(this.failure);

  final ApiFailure failure;

  /// [error] as an [ApiFailure]: the carried one, or a classification.
  static ApiFailure failureOf(Object error, {String? source}) =>
      error is ApiException
          ? error.failure
          : ApiErrors.fromException(error, source: source);

  @override
  String toString() => failure.backendMessage ?? failure.toString();
}

import 'dart:convert';

/// Diagnostics for wallet-recharge order creation
/// (`/api/razorpay/create-order`).
///
/// Captures each request and response so a failed order can be shared with
/// the backend team. The bearer token is never stored: only whether it was
/// present and its length.

/// Where a failed order request most likely went wrong, from evidence only.
enum WalletOrderFailureKind {
  /// The backend rejected the request (400, 404, 405, 409, 422, other 4xx).
  requestRejected,

  /// 401 / 403: missing, expired or replaced session.
  authentication,

  /// 500 or another 5xx (not 502/503/504) from the Filmytell backend.
  backendError,

  /// 502 / 503 / 504: an upstream the backend depends on, or a gateway.
  upstreamOrGateway,

  /// No HTTP response: timeout, no connection, TLS failure.
  network,

  /// HTTP 200 but no usable order (malformed body, no order ID, wrong amount).
  invalidOrder,
}

/// One HTTP attempt to create the order.
class WalletOrderAttempt {
  WalletOrderAttempt({
    required this.attempt,
    required this.method,
    required this.url,
    required this.requestedAt,
    required this.requestHeaders,
  });

  final int attempt;
  final String method;
  final String url;
  final DateTime requestedAt;

  /// Already sanitized (see [sanitizeHeaders]).
  final Map<String, String> requestHeaders;

  DateTime? respondedAt;
  Duration? duration;
  int? statusCode;
  Map<String, String> responseHeaders = const {};
  String? responseBody;
  String? exceptionType;
  String? exceptionMessage;

  bool get timedOut => exceptionType == 'TimeoutException';
}

/// Response headers that identify a request across servers and proxies.
const _correlationHeaders = [
  'x-request-id',
  'x-correlation-id',
  'x-amzn-requestid',
  'x-amzn-trace-id',
  'x-amz-cf-id',
  'cf-ray',
  'x-trace-id',
  'traceparent',
];

/// The first request/correlation ID found in (lower-cased) response headers.
String? correlationIdFromHeaders(Map<String, String> headers) {
  for (final name in _correlationHeaders) {
    final value = headers[name];
    if (value != null && value.isNotEmpty) return '$name: $value';
  }
  return null;
}

/// Response headers that reveal a proxy / gateway in front of the backend.
const _gatewayHeaders = ['server', 'via', 'x-cache', 'cf-ray', 'x-amz-cf-id'];

/// Keeps every header but replaces the bearer token with a redacted marker.
Map<String, String> sanitizeHeaders(Map<String, String> headers) {
  return {
    for (final entry in headers.entries)
      entry.key: _isSecretHeader(entry.key)
          ? _redact(entry.value)
          : entry.value,
  };
}

bool _isSecretHeader(String name) {
  final lower = name.toLowerCase();
  return lower == 'authorization' ||
      lower == 'cookie' ||
      lower == 'set-cookie' ||
      lower.contains('token') ||
      lower.contains('secret');
}

String _redact(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return '<empty>';
  final space = trimmed.indexOf(' ');
  final scheme = space > 0 ? '${trimmed.substring(0, space)} ' : '';
  final secretLength = trimmed.length - scheme.length;
  return '$scheme<redacted, $secretLength chars>';
}

/// The order-creation failure with every attempt, thrown by
/// `RazorpayPaymentService.createOrder`. Checkout is never opened.
class WalletOrderException implements Exception {
  WalletOrderException({
    required this.kind,
    required this.attempts,
    required this.amountRupees,
    required this.currency,
    required this.purpose,
    this.operatingSystem,
    this.detail,
  });

  final WalletOrderFailureKind kind;
  final List<WalletOrderAttempt> attempts;
  final num amountRupees;
  final String currency;
  final String purpose;
  final String? operatingSystem;

  /// Extra reason for [WalletOrderFailureKind.invalidOrder].
  final String? detail;

  WalletOrderAttempt? get last => attempts.isEmpty ? null : attempts.last;
  int? get httpStatus => last?.statusCode;

  Map<String, dynamic>? get _jsonBody {
    final body = last?.responseBody;
    if (body == null || body.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// `message` (or `error.description`) from the backend's JSON body.
  String? get backendMessage {
    final json = _jsonBody;
    if (json == null) return null;
    final error = json['error'];
    final value = json['message'] ??
        (error is Map ? error['description'] ?? error['message'] : error);
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  /// `data.errorCode`, `errorCode` or `error.code` from the backend's body.
  String? get backendErrorCode {
    final json = _jsonBody;
    if (json == null) return null;
    final data = json['data'];
    final error = json['error'];
    final value = (data is Map ? data['errorCode'] : null) ??
        json['errorCode'] ??
        (error is Map ? error['code'] : null);
    return value?.toString();
  }

  String? get correlationId {
    final headers = last?.responseHeaders ?? const {};
    for (final name in _correlationHeaders) {
      final value = headers[name];
      if (value != null && value.isNotEmpty) return '$name: $value';
    }
    final json = _jsonBody;
    final data = json?['data'];
    final fromBody = json?['requestId'] ??
        json?['correlationId'] ??
        (data is Map ? data['requestId'] ?? data['correlationId'] : null);
    return fromBody?.toString();
  }

  /// True when the body is the Filmytell API envelope
  /// (`success` / `message` / `statusCode`), i.e. the backend application
  /// itself produced the response rather than a proxy in front of it.
  bool get isBackendEnvelope {
    final json = _jsonBody;
    return json != null &&
        json.containsKey('success') &&
        (json.containsKey('statusCode') || json.containsKey('message'));
  }

  /// Evidence-based explanation; never asserts a cause it cannot see.
  String get diagnosis {
    final a = last;
    final status = httpStatus;
    final lines = <String>[];
    switch (kind) {
      case WalletOrderFailureKind.network:
        lines.add('No HTTP response was received '
            '(${a?.exceptionType ?? 'unknown error'}). '
            'Android/network side: the request did not complete, so the '
            'backend may or may not have received it.');
        if (a?.timedOut == true) {
          lines.add('The request timed out after '
              '${a?.duration?.inSeconds ?? '?'} s.');
        }
        break;
      case WalletOrderFailureKind.authentication:
        lines.add('HTTP $status: the backend did not accept the session. '
            'The bearer token was '
            '${_tokenPresent ? 'present' : 'MISSING'} on the request. '
            'Signing in again should resolve it; if it persists, check '
            'token validation on the backend.');
        break;
      case WalletOrderFailureKind.requestRejected:
        lines.add('HTTP $status: the backend rejected the request. Compare '
            'the query parameters above with the create-order contract.');
        break;
      case WalletOrderFailureKind.backendError:
        lines.add('HTTP $status: unhandled error inside the backend while '
            'creating the order. Check the backend logs at the request time.');
        break;
      case WalletOrderFailureKind.upstreamOrGateway:
        lines.add('HTTP $status (Bad Gateway / Service Unavailable / '
            'Gateway Timeout): a server reported that something it depends '
            'on failed. This is not an Android request-format error: the '
            'request reached a server and was not rejected as invalid.');
        if (isBackendEnvelope) {
          lines.add('Evidence: the body is the Filmytell JSON envelope, so the '
              'Filmytell backend itself returned $status. On create-order '
              'this commonly means the backend\'s call to Razorpay\'s Orders '
              'API failed (for example a missing or invalid Razorpay key ID '
              'or secret in the server configuration, or Razorpay being '
              'unavailable). This is not confirmed from the app: the backend '
              'log at the request time shows the actual cause.');
        } else {
          final gateway = _gatewayEvidence;
          lines.add(gateway == null
              ? 'Evidence: the body is not the Filmytell JSON envelope, so it '
                  'was probably generated by a proxy/web server or by the '
                  'servlet container, not by the create-order handler. '
                  'Check whether the backend application is running and '
                  'reachable from that server.'
              : 'Evidence: response headers show a gateway/proxy ($gateway). '
                  'That gateway could not get a valid response from the '
                  'Filmytell backend application. Check the application '
                  'process and the gateway upstream configuration.');
        }
        break;
      case WalletOrderFailureKind.invalidOrder:
        lines.add('HTTP ${status ?? '-'}: the backend answered but did not '
            'return a usable order (${detail ?? 'unknown reason'}). '
            'Razorpay Checkout was not opened.');
        break;
    }
    final message = backendMessage;
    if (message != null) lines.add('Backend message: "$message".');
    final code = backendErrorCode;
    if (code != null) lines.add('Backend error code: $code.');
    lines.add('No payment was taken: Razorpay Checkout was never opened.');
    return lines.join('\n');
  }

  bool get _tokenPresent =>
      (last?.requestHeaders['Authorization'] ?? '').isNotEmpty;

  String? get _gatewayEvidence {
    final headers = last?.responseHeaders ?? const {};
    final found = [
      for (final name in _gatewayHeaders)
        if (headers[name] != null) '$name: ${headers[name]}',
    ];
    return found.isEmpty ? null : found.join(', ');
  }

  /// Readable report for the backend team, shared by the user.
  String buildReport({
    required String appVersion,
    required String platform,
    required String device,
    DateTime? generatedAt,
  }) {
    final b = StringBuffer()
      ..writeln('FILMYTELL – WALLET RECHARGE API ERROR')
      ..writeln()
      ..writeln('Error: Unable to create Razorpay order')
      ..writeln('Category: ${_kindLabel(kind)}')
      ..writeln('API: Create wallet recharge order (create-order)')
      ..writeln('Recharge amount: $amountRupees ($currency, rupees)')
      ..writeln('Purpose: $purpose')
      ..writeln('Operating system parameter: ${operatingSystem ?? '(not sent)'}')
      ..writeln('Attempts: ${attempts.length}')
      ..writeln();
    for (final a in attempts) {
      b
        ..writeln('--- Attempt ${a.attempt} ---')
        ..writeln('API URL:')
        ..writeln(a.url)
        ..writeln()
        ..writeln('HTTP Method: ${a.method}')
        ..writeln('Request Timestamp: ${a.requestedAt.toUtc().toIso8601String()}')
        ..writeln('Request Headers:');
      a.requestHeaders.forEach((k, v) => b.writeln('  $k: $v'));
      b
        ..writeln('Authorization: '
            '${(a.requestHeaders['Authorization'] ?? '').isNotEmpty ? 'token present' : 'token MISSING'}')
        ..writeln('Request Body: (none; parameters are in the URL query)')
        ..writeln()
        ..writeln('Response Status: ${a.statusCode ?? '(no response)'}')
        ..writeln('Response Timestamp: '
            '${a.respondedAt?.toUtc().toIso8601String() ?? '-'}')
        ..writeln('Duration: ${a.duration?.inMilliseconds ?? '-'} ms');
      if (a.responseHeaders.isNotEmpty) {
        b.writeln('Response Headers:');
        a.responseHeaders.forEach((k, v) => b.writeln('  $k: $v'));
      }
      b
        ..writeln('Response Body:')
        ..writeln(a.responseBody == null
            ? '(none)'
            : a.responseBody!.isEmpty
                ? '(empty)'
                : a.responseBody)
        ..writeln();
      if (a.exceptionType != null) {
        b.writeln('Exception: ${a.exceptionType}: ${a.exceptionMessage ?? ''}');
        b.writeln();
      }
    }
    b
      ..writeln('Request ID: ${correlationId ?? '(none provided by server)'}')
      ..writeln('Backend Message: ${backendMessage ?? '-'}')
      ..writeln('Backend Error Code: ${backendErrorCode ?? '-'}')
      ..writeln()
      ..writeln('Platform: $platform')
      ..writeln('App Version: $appVersion')
      ..writeln('Device: $device')
      ..writeln('Report generated: '
          '${(generatedAt ?? DateTime.now()).toUtc().toIso8601String()}')
      ..writeln()
      ..writeln('Diagnosis:')
      ..writeln(diagnosis);
    return b.toString();
  }

  static String _kindLabel(WalletOrderFailureKind kind) {
    switch (kind) {
      case WalletOrderFailureKind.requestRejected:
        return 'Backend rejected the request (4xx)';
      case WalletOrderFailureKind.authentication:
        return 'Authentication (401/403)';
      case WalletOrderFailureKind.backendError:
        return 'Backend API error (5xx)';
      case WalletOrderFailureKind.upstreamOrGateway:
        return 'Upstream / gateway error (502/503/504)';
      case WalletOrderFailureKind.network:
        return 'Network / no response';
      case WalletOrderFailureKind.invalidOrder:
        return 'Invalid order response';
    }
  }

  @override
  String toString() {
    final status = httpStatus;
    return status == null
        ? 'Unable to create Razorpay order (${kind.name})'
        : 'Unable to create Razorpay order (HTTP $status)';
  }

  static WalletOrderFailureKind kindForStatus(int status) {
    if (status == 401 || status == 403) {
      return WalletOrderFailureKind.authentication;
    }
    if (status == 502 || status == 503 || status == 504) {
      return WalletOrderFailureKind.upstreamOrGateway;
    }
    if (status >= 500) return WalletOrderFailureKind.backendError;
    return WalletOrderFailureKind.requestRejected;
  }
}

/// Caps a response body kept in memory / in the shared report.
String truncateBody(String body, {int max = 4000}) =>
    body.length <= max ? body : '${body.substring(0, max)}… (${body.length} chars)';

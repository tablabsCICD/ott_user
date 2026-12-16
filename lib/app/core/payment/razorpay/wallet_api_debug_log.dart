import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'package:ott/app/core/payment/razorpay/wallet_order_diagnostics.dart';

/// Debug-console diagnostics for every API in the wallet recharge flow.
///
/// Printed only when [kDebugMode] is true (never in profile or release
/// builds) and never shown in the UI. Values are the real request and
/// response, with secrets removed: the bearer token, cookies, payment
/// signatures, passwords, tokens/secrets and personal contact details.
abstract final class WalletApiDebugLog {
  static const _rule = '===============================================';

  /// JSON keys whose values are replaced with `[MASKED]` (case-insensitive,
  /// substring match).
  static const _sensitiveKeys = [
    'signature',
    'password',
    'token',
    'secret',
    'authorization',
    'cookie',
    'jwt',
    'otp',
    'email',
    'phone',
    'mobile',
    'contact',
  ];

  /// Lets tests capture the output; defaults to [debugPrint].
  @visibleForTesting
  static void Function(String line)? debugSink;

  static void _print(String text) {
    if (!kDebugMode) return;
    final sink = debugSink;
    for (final line in const LineSplitter().convert(text)) {
      if (sink != null) {
        sink(line);
      } else {
        debugPrint(line, wrapWidth: 1024);
      }
    }
  }

  static bool _isSensitive(String key) {
    final lower = key.toLowerCase();
    return _sensitiveKeys.any(lower.contains);
  }

  /// Recursively masks sensitive values in decoded JSON.
  static Object? sanitizeJson(Object? value) {
    if (value is Map) {
      return {
        for (final entry in value.entries)
          entry.key: _isSensitive(entry.key.toString()) && entry.value != null
              ? '[MASKED]'
              : sanitizeJson(entry.value),
      };
    }
    if (value is List) return value.map(sanitizeJson).toList();
    return value;
  }

  /// A request/response body as sanitized, pretty JSON. Non-JSON text (for
  /// example a proxy's HTML error page) is kept as is, truncated.
  static String sanitizeBody(Object? body) {
    if (body == null) return '<none>';
    Object? decoded = body;
    if (body is String) {
      if (body.trim().isEmpty) return '<empty>';
      try {
        decoded = jsonDecode(body);
      } catch (_) {
        return truncateBody(body);
      }
    }
    return truncateBody(
      const JsonEncoder.withIndent('  ').convert(sanitizeJson(decoded)),
    );
  }

  static String _headers(Map<String, String>? headers) {
    if (headers == null || headers.isEmpty) return '<none>';
    return sanitizeHeaders(headers)
        .entries
        .map((e) => '${e.key}: ${e.value}')
        .join('\n');
  }

  /// Prints one API exchange in the wallet recharge debug format.
  static void exchange({
    required String apiName,
    required String method,
    required String url,
    required DateTime requestedAt,
    Map<String, String>? requestHeaders,
    Object? requestBody,
    http.Response? response,
    Duration? elapsed,
    String? orderId,
    String? paymentId,
    String? walletCreditStatus,
    Object? exception,
  }) {
    if (!kDebugMode) return;
    final responseHeaders = response?.headers;
    _print([
      '========== WALLET RECHARGE API DEBUG ==========',
      '',
      'API Name: $apiName',
      'Request URL: $url',
      'HTTP Method: $method',
      'Request Timestamp: ${requestedAt.toUtc().toIso8601String()}',
      '',
      'Request Headers:',
      _headers(requestHeaders),
      '',
      'Request Body:',
      sanitizeBody(requestBody),
      '',
      'Response Status Code: ${response?.statusCode ?? '<no response>'}',
      'Response Headers:',
      _headers(responseHeaders),
      'Response Body:',
      response == null ? '<no response>' : sanitizeBody(response.body),
      '',
      'Response Time: ${elapsed == null ? '-' : '${elapsed.inMilliseconds} ms'}',
      'Request/Correlation ID: '
          '${responseHeaders == null ? '-' : correlationIdFromHeaders(responseHeaders) ?? '-'}',
      '',
      'Razorpay Order ID: ${orderId ?? '-'}',
      'Razorpay Payment ID: ${paymentId ?? '-'}',
      'Wallet Credit Status: ${walletCreditStatus ?? '-'}',
      '',
      'Exception: ${exception?.runtimeType ?? '-'}',
      'Error Message: ${exception ?? '-'}',
      '',
      _rule,
    ].join('\n'));
  }

  /// Prints the backend investigation report for a Razorpay payment that
  /// was captured (or verified) but not credited to the wallet.
  static void backendIssue({
    required String url,
    required String method,
    Map<String, String>? requestHeaders,
    Object? requestBody,
    int? statusCode,
    String? responseBody,
    required String orderId,
    String? paymentId,
    String? paymentStatus,
    String? walletCreditStatus,
    required String expected,
    required String observedFailure,
    required String requiredFix,
    required List<String> evidence,
  }) {
    if (!kDebugMode) return;
    _print([
      '========== BACKEND ISSUE REPORT ==========',
      '',
      'Issue:',
      'Razorpay payment successful but wallet not credited.',
      '',
      'API URL: $url',
      'HTTP Method: $method',
      'Request Headers:',
      _headers(requestHeaders),
      'Request Body:',
      sanitizeBody(requestBody),
      'Response Status Code: ${statusCode ?? '<no response>'}',
      'Response Body:',
      responseBody == null ? '<no response>' : sanitizeBody(responseBody),
      '',
      'Razorpay Order ID: $orderId',
      'Razorpay Payment ID: ${paymentId ?? '-'}',
      'Payment Status: ${paymentStatus ?? '-'}',
      'Wallet Credit Status: ${walletCreditStatus ?? '-'}',
      '',
      'Expected Backend Response:',
      expected,
      'Actual Backend Response:',
      statusCode == null
          ? 'No response received.'
          : 'HTTP $statusCode (body above)',
      '',
      'Root Cause / Observed Failure:',
      observedFailure,
      'Required Backend Fix:',
      requiredFix,
      'Supporting Evidence:',
      ...evidence.map((e) => '- $e'),
      '',
      '==========================================',
    ].join('\n'));
  }

  /// Prints a free-form block (for example the order-failure report).
  static void block(String text) => _print(text);
}

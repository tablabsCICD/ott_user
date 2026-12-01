import 'package:flutter/foundation.dart';

/// Structured diagnostics for the Apple IAP wallet recharge flow.
///
/// One line per event: `[APPLE_IAP][EVENT] key=value ...`. Lines are written
/// in every build mode so Sandbox and TestFlight (release) builds can be
/// diagnosed from the device console.
///
/// Only safe fields may be passed: transaction ID (the support reference),
/// product ID, environment, status, reasons and counts. Never pass receipts,
/// JWS values, tokens, user details or response bodies.
abstract final class AppleIapLog {
  static void event(String name, [Map<String, Object?> fields = const {}]) {
    final buffer = StringBuffer('[APPLE_IAP][$name]');
    fields.forEach((key, value) {
      if (value == null) return;
      buffer.write(' $key=$value');
    });
    debugPrint(buffer.toString(), wrapWidth: 1024);
  }
}

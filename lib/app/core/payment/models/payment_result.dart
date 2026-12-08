import 'dart:convert';

import 'package:ott/app/core/payment/models/payment_gateway_type.dart';

class PaymentResult {
  const PaymentResult({
    required this.success,
    required this.message,
    this.orderId,
    this.paymentId,
    this.signature,
    this.errorCode,
    this.gateway,
    this.cancelled = false,
    this.pendingVerification = false,
    this.underReview = false,
    this.creditedAmount,
    this.interrupted = false,
    this.notice,
    this.localId,
  });

  /// Message used for a cancelled payment when the gateway gives no reason.
  /// Screens replace it with the localized cancellation message.
  static const String defaultCancelledMessage = 'Payment cancelled.';

  final bool success;
  final String message;
  final String? orderId;
  final String? paymentId;
  final String? signature;
  final int? errorCode;
  final PaymentGatewayType? gateway;

  /// True when the user closed/cancelled checkout (not a failed or
  /// successful payment). A cancelled result is never verified.
  final bool cancelled;

  /// True when Razorpay reported the payment but the backend has not yet
  /// confirmed it (Android recoverable flow). Not a failure: the payment is
  /// kept and verified again automatically.
  final bool pendingVerification;

  /// The payment needs manual verification (rejected verification,
  /// LEGACY_REVIEW, mismatched callback). Never shown as a credit.
  final bool underReview;

  /// Rupees the backend credited to the wallet, from recharge-status. Set
  /// only for a backend-confirmed credit; never computed in the app.
  final double? creditedAmount;

  /// The flow was interrupted (connection or app); recoverable, not a
  /// failure.
  final bool interrupted;

  /// Why a status check could not give a result: `no_internet`,
  /// `timeout`, `cooldown`, `not_started` or `account_changed`.
  final String? notice;

  /// Local recharge attempt this result belongs to.
  final String? localId;

  Map<String, Object?> toMap() {
    return {
      'success': success,
      'message': message,
      if (orderId != null) 'orderId': orderId,
      if (paymentId != null) 'paymentId': paymentId,
      if (signature != null) 'signature': signature,
      if (errorCode != null) 'errorCode': errorCode,
      if (gateway != null) 'gateway': gateway!.name,
      'cancelled': cancelled,
      if (pendingVerification) 'pendingVerification': true,
      if (underReview) 'underReview': true,
      if (creditedAmount != null) 'creditedAmount': creditedAmount,
      if (interrupted) 'interrupted': true,
      if (notice != null) 'notice': notice,
      if (localId != null) 'localId': localId,
    };
  }

  /// Extracts a human-readable reason from a gateway error message.
  ///
  /// Razorpay reports errors either as plain text or as a JSON string such as
  /// `{"error":{"description":"undefined","reason":"payment_cancelled"}}`.
  /// Returns null when there is no usable text (empty, "undefined", "null").
  static String? readableGatewayMessage(String? raw) {
    final text = raw?.trim();
    if (text == null || text.isEmpty) return null;

    if (text.startsWith('{')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) {
          final error =
              decoded['error'] is Map ? decoded['error'] as Map : decoded;
          return readableGatewayMessage(
            (error['description'] ?? error['message'])?.toString(),
          );
        }
      } catch (_) {
        // Not JSON; fall through and treat as plain text.
      }
    }

    final lower = text.toLowerCase();
    if (lower == 'undefined' || lower == 'null' || lower == 'none') return null;
    return text;
  }

  /// True when a raw gateway error payload says the user cancelled.
  static bool looksCancelled(String? raw) {
    final lower = raw?.toLowerCase() ?? '';
    return lower.contains('cancel') || lower.contains('dismiss');
  }
}

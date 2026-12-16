import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/payment/models/payment_order.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_payment_service.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';

export 'package:ott/app/core/payment/models/payment_gateway_type.dart';
export 'package:ott/app/core/payment/models/payment_order.dart';
export 'package:ott/app/core/payment/models/payment_result.dart';

/// Wallet payment facade. Razorpay is the only external gateway, for users
/// in every country: there is no country, currency or location based
/// gateway selection.
class PaymentService {
  PaymentService({
    ApiHelper? apiHelper,
    LocalSharePreferences? preferences,
    RazorpayPaymentService? razorpayService,
  }) : _razorpayService = razorpayService ??
            RazorpayPaymentService(
              apiHelper: apiHelper,
              preferences: preferences,
            );

  final RazorpayPaymentService _razorpayService;

  static bool get isSupportedPlatform =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  void init() {
    _razorpayService.init();
  }

  /// Creates a Razorpay wallet recharge order (authenticated backend call).
  Future<PaymentOrder> createOrder({
    required double amount,
    required int userId,
    String? idempotencyKey,
  }) {
    return _razorpayService.createOrder(
      amount: amount,
      userId: userId,
      idempotencyKey: idempotencyKey,
    );
  }

  /// Creates a content order for movie/content purchase with optional coupon and idempotency key
  Future<PaymentOrder> createContentOrder({
    required int contentId,
    required int userId,
    String? couponCode,
    String? idempotencyKey,
  }) {
    return _razorpayService.createContentOrder(
      contentId: contentId,
      userId: userId,
      couponCode: couponCode,
      idempotencyKey: idempotencyKey,
    );
  }

  /// Opens Razorpay Checkout for [order].
  Future<PaymentResult> openCheckout({
    required PaymentOrder order,
    required double amount,
    String description = 'Add Money to Wallet',
    int plan = 0,
    VoidCallback? onConfirming,
    String? localId,
  }) {
    return _razorpayService.openCheckout(
      order: order,
      amount: amount,
      onConfirming: onConfirming,
      localId: localId,
      description: description,
      plan: plan,
    );
  }

  /// Verifies a Razorpay payment with the backend.
  Future<PaymentResult> verifyPayment({
    required String razorPayOrderId,
    required String transactionId,
    required String signature,
    required double amount,
    required int userId,
    int plan = 0,
  }) {
    return _razorpayService.verifyPayment(
      razorPayOrderId: razorPayOrderId,
      transactionId: transactionId,
      signature: signature,
      amount: amount,
      userId: userId,
      plan: plan,
    );
  }

  void dispose() {
    _razorpayService.dispose();
  }
}

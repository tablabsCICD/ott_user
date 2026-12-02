import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/payment/models/payment_gateway_type.dart';
import 'package:ott/app/core/payment/models/payment_order.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_config.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/core/services/razorpay_web_checkout.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/data/models/user.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';
import 'package:ott/app/core/utils/app_l10n.dart';

class RazorpayPaymentService {
  RazorpayPaymentService({
    ApiHelper? apiHelper,
    LocalSharePreferences? preferences,
    RazorpayWalletVerificationService? walletVerification,
  })  : _apiHelper = apiHelper ?? ApiHelper(),
        _preferences =
            preferences ?? LocalSharePreferences.localSharePreferences,
        _walletVerification =
            walletVerification ?? RazorpayWalletVerificationService.instance;

  final ApiHelper _apiHelper;
  final LocalSharePreferences _preferences;

  /// Android only: persisted, retried and recoverable verification.
  final RazorpayWalletVerificationService _walletVerification;
  Razorpay? _razorpay;

  static bool get isSupportedPlatform =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  Completer<PaymentResult>? _paymentCompleter;
  PaymentOrder? _activeOrder;
  double? _activeAmount;
  int _activePlan = 0;

  /// Amount of the active Razorpay order in integer paise. Taken from the
  /// order returned by the backend (the amount actually charged), falling
  /// back to the requested amount only when the order carries none.
  int _activeAmountPaise = 0;

  Future<User?> _getUser() => _preferences.getUser();

  void init() {
    if (!isSupportedPlatform) {
      return;
    }
    _razorpay ??= Razorpay();
    _razorpay!.on(Razorpay.EVENT_PAYMENT_SUCCESS, _handleSuccess);
    _razorpay!.on(Razorpay.EVENT_PAYMENT_ERROR, _handleError);
    _razorpay!.on(Razorpay.EVENT_EXTERNAL_WALLET, _handleExternalWallet);
  }

  Future<PaymentOrder> createOrder({
    required double amount,
    required int userId,
  }) async {
    final normalizedAmount =
        amount == amount.truncateToDouble() ? amount.toInt() : amount;
    final paiseAmount = (amount * 100).round();

    final urls = <String>[
      ApiConstant.createWalletOrder(amount, userId),
      '${ApiConstant.baseUrl}api/razorpay/create-order?amount=$normalizedAmount&userId=$userId',
      '${ApiConstant.baseUrl}api/razorpay/create-order?amount=$paiseAmount&customerId=$userId',
      '${ApiConstant.baseUrl}api/razorpay/create-order?amount=$paiseAmount&userId=$userId',
    ];

    Object? lastError;
    int? lastStatusCode;

    for (final url in urls) {
      try {
        debugPrint('Attempting to create Razorpay order via: $url');
        final postResponse = await _apiHelper.postApiWithoutAuthToken(url);
        lastStatusCode = postResponse.statusCode;
        debugPrint(
          'POST response status: ${postResponse.statusCode}, body: ${postResponse.body}',
        );
        if (postResponse.statusCode == 200) {
          final order = _tryParseOrder(postResponse.body);
          if (order != null) return order;
        }

        final getResponse = await _apiHelper.getApi(url);
        lastStatusCode = getResponse.statusCode;
        if (getResponse.statusCode == 200) {
          final order = _tryParseOrder(getResponse.body);
          if (order != null) return order;
        }
      } catch (error) {
        lastError = error;
      }
    }

    if (lastError != null) {
      throw Exception('Unable to create Razorpay order: $lastError');
    }
    throw Exception(
      'Unable to create Razorpay order (status: ${lastStatusCode ?? 500}).',
    );
  }

  /// Creates a Razorpay order specifically for content/movie purchase with optional coupon and idempotency key.
  Future<PaymentOrder> createContentOrder({
    required int contentId,
    required int userId,
    String? couponCode,
    String? idempotencyKey,
  }) async {
    final url = ApiConstant.createContentOrder(
      customerId: userId,
      contentId: contentId,
      couponCode: couponCode,
      idempotencyKey: idempotencyKey,
    );

    debugPrint('Attempting to create Razorpay content order via: $url');
    try {
      final postResponse = await _apiHelper.postApi(url);
      debugPrint(
        'POST content order response status: ${postResponse.statusCode}, body: ${postResponse.body}',
      );
      if (postResponse.statusCode == 200) {
        final order = _tryParseOrder(postResponse.body);
        if (order != null) return order;
      }
    } catch (error) {
      debugPrint('POST content order failed: $error, trying with GET fallback');
    }

    try {
      final getResponse = await _apiHelper.getApi(url);
      debugPrint(
        'GET content order response status: ${getResponse.statusCode}, body: ${getResponse.body}',
      );
      if (getResponse.statusCode == 200) {
        final order = _tryParseOrder(getResponse.body);
        if (order != null) return order;
      }
      throw Exception(
        'Unable to create order (status: ${getResponse.statusCode}).',
      );
    } catch (e) {
      throw Exception('Unable to create Razorpay order for content: $e');
    }
  }

  PaymentOrder? _tryParseOrder(String bodyString) {
    try {
      final body = jsonDecode(bodyString);
      if (body is! Map<String, dynamic>) return null;

      if (body['success'] == true && body['data'] is Map<String, dynamic>) {
        final data = body['data'] as Map<String, dynamic>;
        return PaymentOrder.fromJson({
          'orderId': data['orderId'] ?? data['id'],
          'amount': data['amount'],
          'currency': data['currency'] ?? RazorpayConfig.defaultCurrency,
          'receipt': data['receipt'] ?? '',
        });
      }

      if (body.containsKey('id') || body.containsKey('orderId')) {
        return PaymentOrder.fromJson({
          'orderId': body['orderId'] ?? body['id'],
          'amount': body['amount'],
          'currency': body['currency'] ?? RazorpayConfig.defaultCurrency,
          'receipt': body['receipt'] ?? '',
        });
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<PaymentResult> openCheckout({
    required PaymentOrder order,
    required double amount,
    String description = 'Add Money to Wallet',
    int plan = 0,
  }) async {
    final activeCompleter = _paymentCompleter;
    if (activeCompleter != null && !activeCompleter.isCompleted) {
      return activeCompleter.future;
    }

    if (!isSupportedPlatform) {
      return PaymentResult(
        success: false,
        message: appL10n().payCheckoutUnsupportedPlatform,
        gateway: PaymentGatewayType.razorpay,
      );
    }
    final user = await _getUser();
    if (user?.id == null) {
      return PaymentResult(
        success: false,
        message: appL10n().msgUserNotFound,
        gateway: PaymentGatewayType.razorpay,
      );
    }

    final razorpayKey = RazorpayConfig.keyId;
    if (razorpayKey.isEmpty) {
      return PaymentResult(
        success: false,
        message: appL10n().sysPaymentConfigureRazorpayKey,
        gateway: PaymentGatewayType.razorpay,
      );
    }

    _activeOrder = order;
    _activeAmount = amount;
    _activePlan = plan;
    _paymentCompleter = Completer<PaymentResult>();

    final options = <String, Object?>{
      'key': razorpayKey,
      'order_id': order.orderId,
      'amount': order.amount,
      'currency': order.currency,
      'name': RazorpayConfig.merchantName,
      'description': description,
      'retry': {'enabled': true, 'max_count': 2},
      'timeout': 900,
      'prefill': {
        'name': '${user?.firstName ?? ''} ${user?.lastName ?? ''}'.trim(),
        'email': user?.emailId ?? '',
        'contact': user?.mobileNumber ?? '',
      },
      'notes': {
        'userId': user?.id?.toString() ?? '',
        'plan': plan.toString(),
        'receipt': order.receipt,
      },
      'theme': {'color': '#E50914'},
    };

    if (RazorpayConfig.logoUrl.isNotEmpty) {
      options['image'] = RazorpayConfig.logoUrl;
    }

    if (kIsWeb) {
      options['retry'] = {'enabled': true};
      options['modal'] = {
        'confirm_close': true,
        'ondismiss': true,
      };

      final webResult = await openRazorpayWebCheckout(options);
      if (webResult['success'] == true) {
        final orderId = webResult['orderId']?.toString() ?? order.orderId;
        final paymentId = webResult['paymentId']?.toString();
        final signature = webResult['signature']?.toString();

        if (paymentId == null || signature == null) {
          return PaymentResult(
            success: false,
            message: appL10n().sysPaymentVerificationDataIncomplete,
            gateway: PaymentGatewayType.razorpay,
          );
        }

        try {
          return await verifyPayment(
            razorPayOrderId: orderId,
            transactionId: paymentId,
            signature: signature,
            amount: amount,
            userId: user!.id!,
            plan: plan,
          );
        } catch (error) {
          debugPrint('Payment verification failed: $error');
          return PaymentResult(
            success: false,
            message: appL10n().sysPaymentVerificationFailed,
            orderId: orderId,
            paymentId: paymentId,
            signature: signature,
            gateway: PaymentGatewayType.razorpay,
          );
        }
      }

      final rawWebMessage = webResult['message']?.toString();
      final webCancelled = PaymentResult.looksCancelled(rawWebMessage);
      return PaymentResult(
        success: false,
        cancelled: webCancelled,
        message: PaymentResult.readableGatewayMessage(rawWebMessage) ??
            (webCancelled
                ? PaymentResult.defaultCancelledMessage
                : appL10n().sysPaymentCancelledOrFailed),
        orderId: webResult['orderId']?.toString(),
        paymentId: webResult['paymentId']?.toString(),
        errorCode: webResult['errorCode'] is int
            ? webResult['errorCode'] as int
            : int.tryParse(webResult['errorCode']?.toString() ?? ''),
        gateway: PaymentGatewayType.razorpay,
      );
    }

    init();
    if (RazorpayWalletVerificationService.isSupportedPlatform) {
      final requestedPaise = (amount * 100).round();
      _activeAmountPaise = order.amount > 0 ? order.amount : requestedPaise;
      if (order.amount > 0 && order.amount != requestedPaise) {
        if (kDebugMode) {
          debugPrint(
            '[WALLET_RECHARGE] ORDER_AMOUNT_MISMATCH order=${maskRazorpayId(order.orderId)} '
            'orderPaise=${order.amount} requestedPaise=$requestedPaise; '
            'the order amount (charged) is used for verification',
          );
        }
      }
      try {
        await _walletVerification.recordCheckoutOpened(
          orderId: order.orderId,
          amountPaise: _activeAmountPaise,
          userId: user!.id!,
          plan: plan,
        );
      } catch (error) {
        if (kDebugMode) {
          debugPrint('[WALLET_RECHARGE] CHECKOUT_RECORD_FAILED ${error.runtimeType}');
        }
      }
    }
    try {
      _razorpay!.open(options);
    } catch (error) {
      debugPrint('Unable to open Razorpay checkout: $error');
      return PaymentResult(
        success: false,
        message: appL10n().sysPaymentUnableOpenRazorpayCheckout,
        gateway: PaymentGatewayType.razorpay,
      );
    }

    return _paymentCompleter!.future;
  }

  Future<PaymentResult> verifyPayment({
    required String razorPayOrderId,
    required String transactionId,
    required String signature,
    required double amount,
    required int userId,
    int plan = 0,
  }) async {
    debugPrint(
      'Payment verification request : ${ApiConstant.verifyWalletPayment}, body: ${{
        'amount': amount,
        'plan': plan,
        'razorPayOrderId': razorPayOrderId,
        'signature': signature,
        'transactionId': transactionId,
        'userId': userId,
      }}',
    );
    final response = await _apiHelper.postApiWithBody(
      ApiConstant.verifyWalletPayment,
      {
        'amount': amount,
        'plan': plan,
        'razorPayOrderId': razorPayOrderId,
        'signature': signature,
        'transactionId': transactionId,
        'userId': userId,
      },
    );
    debugPrint(
      'Payment verification response status: ${response.statusCode}, body: ${response.body}',
    );

    final body = _decodeResponseBody(response.body);
    final success = response.statusCode == 200 && body['success'] == true;
    final message = body['message']?.toString();

    return PaymentResult(
      success: success,
      message: message ??
          (success
              ? appL10n().sysPaymentVerifiedSuccessfully
              : appL10n().sysPaymentVerificationFailedContactSupport),
      orderId: razorPayOrderId,
      paymentId: transactionId,
      signature: signature,
      gateway: PaymentGatewayType.razorpay,
    );
  }

  Map<String, dynamic> _decodeResponseBody(String bodyString) {
    try {
      final body = jsonDecode(bodyString);
      if (body is Map<String, dynamic>) {
        return body;
      }
    } catch (_) {}

    return {
      'success': false,
      'message': appL10n().sysPaymentVerificationInvalidResponse,
    };
  }

  Future<void> _handleSuccess(PaymentSuccessResponse response) async {
    final completer = _paymentCompleter;
    final order = _activeOrder;
    final amount = _activeAmount;
    final user = await _getUser();

    if (completer == null || completer.isCompleted) {
      return;
    }

    final androidRecoverable =
        RazorpayWalletVerificationService.isSupportedPlatform &&
            order != null &&
            user?.id != null;
    if (!androidRecoverable &&
        (order == null ||
            amount == null ||
            user?.id == null ||
            response.orderId == null ||
            response.paymentId == null ||
            response.signature == null)) {
      completer.complete(
        PaymentResult(
          success: false,
          message: appL10n().sysPaymentVerificationDataIncomplete,
          gateway: PaymentGatewayType.razorpay,
        ),
      );
      return;
    }

    if (RazorpayWalletVerificationService.isSupportedPlatform) {
      // Persist first, then verify with timeout and bounded retries. An
      // unresolved payment stays pending and is recovered later; it is
      // never reported as success without backend confirmation.
      try {
        completer.complete(await _walletVerification.verifyCheckoutSuccess(
          callbackOrderId: response.orderId,
          paymentId: response.paymentId,
          signature: response.signature,
          expectedOrderId: order.orderId,
          amountPaise: _activeAmountPaise,
          userId: user!.id!,
          plan: _activePlan,
        ));
      } catch (error) {
        if (kDebugMode) {
          debugPrint('[WALLET_RECHARGE] VERIFY_FLOW_ERROR ${error.runtimeType}');
        }
        if (!completer.isCompleted) {
          completer.complete(PaymentResult(
            success: false,
            pendingVerification: true,
            message: appL10n().walletPaymentVerificationPending,
            orderId: response.orderId,
            paymentId: response.paymentId,
            gateway: PaymentGatewayType.razorpay,
          ));
        }
      }
      return;
    }

    try {
      final result = await verifyPayment(
        razorPayOrderId: response.orderId!,
        transactionId: response.paymentId!,
        signature: response.signature!,
        amount: amount!,
        userId: user!.id!,
        plan: _activePlan,
      );
      completer.complete(result);
    } catch (error) {
      debugPrint('Payment verification failed: $error');
      completer.complete(
        PaymentResult(
          success: false,
          message: appL10n().sysPaymentVerificationFailedContactSupport,
          orderId: response.orderId,
          paymentId: response.paymentId,
          signature: response.signature,
          gateway: PaymentGatewayType.razorpay,
        ),
      );
    }
  }

  void _handleError(PaymentFailureResponse response) {
    final completer = _paymentCompleter;
    if (completer == null || completer.isCompleted) {
      return;
    }

    final cancelled = response.code == Razorpay.PAYMENT_CANCELLED ||
        PaymentResult.looksCancelled(response.message);
    unawaited(_walletVerification.recordCheckoutClosed(
      _activeOrder?.orderId,
      reason: cancelled ? 'cancelled' : 'failed',
    ));
    completer.complete(
      PaymentResult(
        success: false,
        cancelled: cancelled,
        // Razorpay often sends "undefined" or a raw JSON payload here.
        message: PaymentResult.readableGatewayMessage(response.message) ??
            (cancelled
                ? PaymentResult.defaultCancelledMessage
                : appL10n().sysPaymentCancelledOrFailed),
        errorCode: response.code,
        gateway: PaymentGatewayType.razorpay,
      ),
    );
  }

  void _handleExternalWallet(ExternalWalletResponse response) {
    final completer = _paymentCompleter;
    if (completer == null || completer.isCompleted) {
      return;
    }

    completer.complete(
      PaymentResult(
        success: false,
        message: appL10n().sysPaymentExternalWalletPending(
          response.walletName ?? appL10n().sysPaymentUnknownWallet,
        ),
        gateway: PaymentGatewayType.razorpay,
      ),
    );
  }

  void dispose() {
    if (!isSupportedPlatform || kIsWeb) {
      _paymentCompleter = null;
      _activeOrder = null;
      _activeAmount = null;
      _activePlan = 0;
      return;
    }
    _razorpay?.clear();
    _razorpay = null;
    _paymentCompleter = null;
    _activeOrder = null;
    _activeAmount = null;
    _activePlan = 0;
    _activeAmountPaise = 0;
  }
}

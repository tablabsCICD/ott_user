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
import 'package:ott/app/core/payment/razorpay/wallet_api_debug_log.dart';
import 'package:ott/app/core/payment/razorpay/wallet_order_diagnostics.dart';
import 'package:ott/app/core/services/razorpay_web_checkout.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/data/models/user.dart';
import 'package:http/http.dart' as http;
import 'package:razorpay_flutter/razorpay_flutter.dart';
import 'package:ott/app/core/utils/app_l10n.dart';

class RazorpayPaymentService {
  RazorpayPaymentService({
    ApiHelper? apiHelper,
    LocalSharePreferences? preferences,
    RazorpayWalletVerificationService? walletVerification,
    this.orderRequestTimeout = const Duration(seconds: 15),
    this.closedCheckoutCheckTimeout = const Duration(seconds: 35),
  })  : _apiHelper = apiHelper ?? ApiHelper(),
        _preferences =
            preferences ?? LocalSharePreferences.localSharePreferences,
        _walletVerification =
            walletVerification ?? RazorpayWalletVerificationService.instance;

  final ApiHelper _apiHelper;
  final LocalSharePreferences _preferences;

  /// Timeout for each wallet order-creation request.
  final Duration orderRequestTimeout;

  /// Longest wait for the backend after Checkout reports cancel/error
  /// (GET status plus, if Razorpay has the money, one reconciliation).
  final Duration closedCheckoutCheckTimeout;

  /// Android only: persisted, retried and recoverable verification.
  final RazorpayWalletVerificationService _walletVerification;
  Razorpay? _razorpay;

  static bool get isSupportedPlatform =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  Completer<PaymentResult>? _paymentCompleter;

  /// Called once Razorpay reports success, before backend confirmation.
  VoidCallback? _onConfirming;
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
    String? idempotencyKey,
  }) async {
    // One authenticated request, amount always in rupees. The backend owns
    // the order by the bearer token and returns the amount in paise. Never
    // retry with a paise amount: the backend would read it as rupees.
    final operatingSystem = kIsWeb
        ? 'WEB'
        : defaultTargetPlatform == TargetPlatform.android
            ? 'Android'
            : null;
    final url = ApiConstant.createWalletOrder(
      amount,
      userId,
      operatingSystem: operatingSystem,
      idempotencyKey: idempotencyKey,
    );
    final expectedPaise = (amount * 100).round();
    final attempts = <WalletOrderAttempt>[];

    WalletOrderException failure(WalletOrderFailureKind kind,
            {String? detail}) =>
        WalletOrderException(
          kind: kind,
          attempts: attempts,
          amountRupees:
              amount == amount.truncateToDouble() ? amount.toInt() : amount,
          currency: RazorpayConfig.defaultCurrency,
          purpose: 'WALLET_RECHARGE',
          operatingSystem: operatingSystem,
          detail: detail,
        );

    // Creating an order is not idempotent, so a request the server may have
    // processed (5xx, timeout) is never repeated automatically. GET is tried
    // only when the server refused POST itself (404/405) and so created
    // nothing.
    final methods = <String>['POST', 'GET'];
    for (var i = 0; i < methods.length; i++) {
      final method = methods[i];
      final attempt = WalletOrderAttempt(
        attempt: i + 1,
        method: method,
        url: url,
        requestedAt: DateTime.now(),
        requestHeaders: sanitizeHeaders(await _safeHeaders()),
      );
      attempts.add(attempt);
      _logOrder('ORDER_REQUEST attempt=${attempt.attempt} method=$method '
          'url=$url amount=$amount currency=${RazorpayConfig.defaultCurrency} '
          'purpose=WALLET_RECHARGE os=${operatingSystem ?? '-'} '
          'token=${(attempt.requestHeaders['Authorization'] ?? '').isNotEmpty ? 'present' : 'missing'}');

      final stopwatch = Stopwatch()..start();
      final http.Response response;
      try {
        final sent =
            method == 'POST' ? _apiHelper.postApi(url) : _apiHelper.getApi(url);
        response = await sent.timeout(orderRequestTimeout) as http.Response;
      } catch (error) {
        attempt
          ..respondedAt = DateTime.now()
          ..duration = stopwatch.elapsed
          ..exceptionType = error.runtimeType.toString()
          ..exceptionMessage = error.toString();
        _logOrder('ORDER_NO_RESPONSE attempt=${attempt.attempt} '
            '${attempt.exceptionType}: ${attempt.exceptionMessage} '
            'elapsedMs=${attempt.duration!.inMilliseconds}');
        WalletApiDebugLog.exchange(
          apiName: 'Create Razorpay order (attempt ${attempt.attempt})',
          method: method,
          url: url,
          requestedAt: attempt.requestedAt,
          requestHeaders: attempt.requestHeaders,
          elapsed: attempt.duration,
          exception: error,
        );
        throw failure(WalletOrderFailureKind.network);
      }
      attempt
        ..respondedAt = DateTime.now()
        ..duration = stopwatch.elapsed
        ..statusCode = response.statusCode
        ..responseHeaders = sanitizeHeaders(response.headers)
        ..responseBody = truncateBody(response.body);
      _logOrder('ORDER_RESPONSE attempt=${attempt.attempt} '
          'http=${response.statusCode} '
          'elapsedMs=${attempt.duration!.inMilliseconds} '
          'headers=${attempt.responseHeaders} body=${attempt.responseBody}');
      WalletApiDebugLog.exchange(
        apiName: 'Create Razorpay order (attempt ${attempt.attempt})',
        method: method,
        url: url,
        requestedAt: attempt.requestedAt,
        requestHeaders: attempt.requestHeaders,
        response: response,
        elapsed: attempt.duration,
        orderId: _tryParseOrder(response.body)?.orderId,
      );

      final status = response.statusCode;
      if (status < 200 || status >= 300) {
        final serverRefusedMethod = status == 404 || status == 405;
        if (serverRefusedMethod && i < methods.length - 1) continue;
        throw failure(WalletOrderException.kindForStatus(status));
      }

      final order = _tryParseOrder(response.body);
      if (order == null) {
        throw failure(WalletOrderFailureKind.invalidOrder,
            detail: 'malformed or unsuccessful order response');
      }
      if (order.orderId.trim().isEmpty) {
        throw failure(WalletOrderFailureKind.invalidOrder,
            detail: 'no Razorpay order ID in the response');
      }
      if (order.amount > 0 && order.amount != expectedPaise) {
        // Do not open Checkout for an amount the user did not choose.
        throw failure(WalletOrderFailureKind.invalidOrder,
            detail: 'order amount ${order.amount} paise does not match the '
                'requested $expectedPaise paise');
      }
      _logOrder('ORDER_CREATED order=${maskRazorpayId(order.orderId)} '
          'amountPaise=${order.amount}');
      return order;
    }
    // Only reached when every method was refused with 404/405.
    throw failure(WalletOrderFailureKind.requestRejected);
  }

  Future<Map<String, String>> _safeHeaders() async {
    try {
      return await _apiHelper.headersForDiagnostics();
    } catch (_) {
      return const {};
    }
  }

  /// Debug builds only; the token is never included (headers are sanitized).
  static void _logOrder(String message) {
    if (kDebugMode) debugPrint('[WALLET_RECHARGE] $message');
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
    VoidCallback? onConfirming,
    String? localId,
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
    _onConfirming = onConfirming;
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

      // Same recoverable flow as Android: the order is recorded before
      // checkout opens, and success is confirmed with recharge-status.
      final amountPaise =
          order.amount > 0 ? order.amount : (amount * 100).round();
      try {
        await _walletVerification.recordCheckoutOpened(
          localId: localId,
          currency: order.currency,
          orderId: order.orderId,
          amountPaise: amountPaise,
          userId: user!.id!,
          plan: plan,
        );
      } catch (error) {
        if (kDebugMode) {
          debugPrint(
              '[WALLET_RECHARGE] CHECKOUT_RECORD_FAILED ${error.runtimeType}');
        }
      }

      final webResult = await openRazorpayWebCheckout(options);
      if (webResult['success'] == true) {
        onConfirming?.call();
        try {
          return await _walletVerification.verifyCheckoutSuccess(
            callbackOrderId: webResult['orderId']?.toString(),
            paymentId: webResult['paymentId']?.toString(),
            signature: webResult['signature']?.toString(),
            expectedOrderId: order.orderId,
            amountPaise: amountPaise,
            userId: user!.id!,
            plan: plan,
          );
        } catch (error) {
          if (kDebugMode) {
            debugPrint(
                '[WALLET_RECHARGE] VERIFY_FLOW_ERROR ${error.runtimeType}');
          }
          return PaymentResult(
            success: false,
            pendingVerification: true,
            message: appL10n().walletPaymentVerificationPending,
            orderId: order.orderId,
            paymentId: webResult['paymentId']?.toString(),
            gateway: PaymentGatewayType.razorpay,
          );
        }
      }

      final rawWebMessage = webResult['message']?.toString();
      final webCancelled = PaymentResult.looksCancelled(rawWebMessage);
      if (RazorpayWalletVerificationService.isSupportedPlatform) {
        // Same rule as Android: a dismissed Checkout is decided from the
        // backend, never assumed cancelled.
        onConfirming?.call();
        final closed = Completer<PaymentResult>();
        await _resolveClosedCheckout(closed, order.orderId, webCancelled,
            reason: webCancelled ? 'cancelled' : 'failed');
        return closed.future;
      }
      unawaited(_walletVerification.recordCheckoutClosed(
        order.orderId,
        reason: webCancelled ? 'cancelled' : 'failed',
        cancelled: webCancelled,
      ));
      return PaymentResult(
        success: false,
        cancelled: webCancelled,
        message: PaymentResult.readableGatewayMessage(rawWebMessage) ??
            (webCancelled
                ? PaymentResult.defaultCancelledMessage
                : appL10n().sysPaymentCancelledOrFailed),
        orderId: webResult['orderId']?.toString() ?? order.orderId,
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
          localId: localId,
          currency: order.currency,
          orderId: order.orderId,
          amountPaise: _activeAmountPaise,
          userId: user!.id!,
          plan: plan,
        );
      } catch (error) {
        if (kDebugMode) {
          debugPrint(
              '[WALLET_RECHARGE] CHECKOUT_RECORD_FAILED ${error.runtimeType}');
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
    final requestedAt = DateTime.now();
    final stopwatch = Stopwatch()..start();
    final requestBody = <String, dynamic>{
      'amount': amount,
      'plan': plan,
      'razorPayOrderId': razorPayOrderId,
      'signature': signature,
      'transactionId': transactionId,
      'userId': userId,
    };
    final response = await _apiHelper.postApiWithBody(
      ApiConstant.verifyWalletPayment,
      requestBody,
    );
    // Debug builds only; the signature and token are masked.
    WalletApiDebugLog.exchange(
      apiName: 'Verify payment (wallet credit)',
      method: 'POST',
      url: ApiConstant.verifyWalletPayment,
      requestedAt: requestedAt,
      requestHeaders: await _safeHeaders(),
      requestBody: requestBody,
      response: response as http.Response,
      elapsed: stopwatch.elapsed,
      orderId: razorPayOrderId,
      paymentId: transactionId,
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
      // A success callback after the screen already got an outcome (e.g. a
      // cancel callback first): the payment must still be persisted and
      // verified, never dropped.
      if (RazorpayWalletVerificationService.isSupportedPlatform &&
          order != null &&
          user?.id != null &&
          (response.paymentId?.isNotEmpty ?? false)) {
        unawaited(_walletVerification
            .verifyCheckoutSuccess(
              callbackOrderId: response.orderId,
              paymentId: response.paymentId,
              signature: response.signature,
              expectedOrderId: order.orderId,
              amountPaise: _activeAmountPaise,
              userId: user!.id!,
              plan: _activePlan,
            )
            .then((_) {}, onError: (_) {}));
      }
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
      _onConfirming?.call();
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
          debugPrint(
              '[WALLET_RECHARGE] VERIFY_FLOW_ERROR ${error.runtimeType}');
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
    final order = _activeOrder;
    if (RazorpayWalletVerificationService.isSupportedPlatform &&
        order != null) {
      // A cancel/error callback is not the financial outcome: the customer
      // may have paid and closed Checkout before verification. Keep the
      // attempt open (Processing) and decide it from the backend's answer
      // for this order. A success callback arriving meanwhile still wins
      // (it completes first; this result is then dropped).
      _onConfirming?.call();
      unawaited(_resolveClosedCheckout(completer, order.orderId, cancelled,
          reason: cancelled ? 'cancelled' : 'failed'));
      return;
    }
    unawaited(_walletVerification.recordCheckoutClosed(
      order?.orderId,
      reason: cancelled ? 'cancelled' : 'failed',
      cancelled: cancelled,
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
        orderId: _activeOrder?.orderId,
        gateway: PaymentGatewayType.razorpay,
      ),
    );
  }

  /// Records the closed Checkout (kept Processing), checks the backend once
  /// for the original order, and completes [completer] with that outcome.
  /// Bounded: without an answer in time the attempt stays Processing and
  /// recovery continues in the background.
  Future<void> _resolveClosedCheckout(
    Completer<PaymentResult> completer,
    String orderId,
    bool cancelled, {
    required String reason,
  }) async {
    PaymentResult result;
    try {
      await _walletVerification.recordCheckoutClosed(orderId,
          reason: reason, cancelled: cancelled);
      result = await _walletVerification
          .resolveClosedCheckout(orderId, cancelled: cancelled)
          .timeout(closedCheckoutCheckTimeout);
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[WALLET_RECHARGE] CLOSED_CHECKOUT_CHECK_UNRESOLVED '
            '${error.runtimeType}; kept processing');
      }
      result = PaymentResult(
        success: false,
        pendingVerification: true,
        message: appL10n().walletPaymentVerificationPending,
        orderId: orderId,
        gateway: PaymentGatewayType.razorpay,
      );
    }
    if (!completer.isCompleted) completer.complete(result);
  }

  /// Tests only: an open Checkout for [order] (what [openCheckout] sets up
  /// before handing over to the Razorpay SDK). Returns the screen's result.
  @visibleForTesting
  Future<PaymentResult> debugBeginCheckout(
    PaymentOrder order, {
    required double amount,
    int amountPaise = 0,
    VoidCallback? onConfirming,
  }) {
    _activeOrder = order;
    _activeAmount = amount;
    _activeAmountPaise = amountPaise > 0 ? amountPaise : order.amount;
    _activePlan = 0;
    _onConfirming = onConfirming;
    _paymentCompleter = Completer<PaymentResult>();
    return _paymentCompleter!.future;
  }

  /// Tests only: the Razorpay SDK callbacks.
  @visibleForTesting
  void debugCheckoutError(PaymentFailureResponse response) =>
      _handleError(response);

  @visibleForTesting
  Future<void> debugCheckoutSuccess(PaymentSuccessResponse response) =>
      _handleSuccess(response);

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
        orderId: _activeOrder?.orderId,
        // The wallet app may still complete the payment.
        pendingVerification: true,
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

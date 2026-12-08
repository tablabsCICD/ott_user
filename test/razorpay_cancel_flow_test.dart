import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:ott/app/core/payment/models/payment_order.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_payment_service.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Mocked backend for the Razorpay cancel/close flow (no network, no real
/// Razorpay, no chargeable payment). Drives the real SDK callback handlers
/// of [RazorpayPaymentService] and the real verification service.
const _user = 7;
const _order = 'order_CANCELFLOW0001';
const _payment = 'pay_CANCELFLOW0001';

http.Response _status(String payment, String credit, {double? amount}) =>
    http.Response(
        jsonEncode({
          'success': true,
          'data': {
            'orderId': _order,
            'paymentStatus': payment,
            'walletCreditStatus': credit,
            if (amount != null) 'creditedAmount': amount,
          }
        }),
        200);

class _Backend {
  _Backend(this.status);

  /// Answer for GET/POST recharge-status (a function so tests can delay).
  FutureOr<http.Response> Function() status;
  final List<String> statusCalls = [];
  final List<Map<String, dynamic>> verifyBodies = [];
  bool verifyCredits = true;

  RazorpayWalletVerificationService service() =>
      RazorpayWalletVerificationService(
        transport: (body) async {
          verifyBodies.add(body);
          return verifyCredits
              ? http.Response(
                  jsonEncode({'success': true, 'message': 'verified'}), 200)
              : http.Response('<html>502</html>', 502);
        },
        statusTransport: (orderId) async {
          statusCalls.add('GET');
          return status();
        },
        reconcileTransport: (orderId) async {
          statusCalls.add('POST');
          return status();
        },
        currentUserId: () async => _user,
        hasAuthToken: () async => true,
        diagnosticHeaders: () async => const {},
        requestTimeout: const Duration(seconds: 2),
        isOnline: () async => true,
        retryDelays: const [Duration.zero],
        followUpDelays: const [],
      );
}

Future<(RazorpayPaymentService, RazorpayWalletVerificationService,
    Future<PaymentResult>, List<String>)> _open(_Backend backend) async {
  final verification = backend.service();
  final payments = RazorpayPaymentService(walletVerification: verification);
  final events = <String>[];
  await verification.recordCheckoutOpened(
      orderId: _order, amountPaise: 100, userId: _user, plan: 0);
  final result = payments.debugBeginCheckout(
    PaymentOrder(orderId: _order, amount: 100, currency: 'INR', receipt: 'r'),
    amount: 1,
    onConfirming: () => events.add('confirming'),
  );
  return (payments, verification, result, events);
}

PaymentFailureResponse _cancel() =>
    PaymentFailureResponse(Razorpay.PAYMENT_CANCELLED, 'Payment cancelled',
        const {});

PaymentSuccessResponse _success() =>
    PaymentSuccessResponse(_payment, _order, 'sig_test', const {});

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'loggedUser': jsonEncode({'id': _user}),
    });
    RazorpayWalletVerificationService.debugPlatformOverride = true;
  });
  tearDown(
      () => RazorpayWalletVerificationService.debugPlatformOverride = null);

  test('customer paid, then closed Checkout before verification: never '
      'Cancelled; backend CREDITED -> Wallet Recharge Successful', () async {
    final backend = _Backend(() => _status('CAPTURED', 'CREDITED', amount: 1));
    final (payments, verification, result, events) = await _open(backend);
    payments.debugCheckoutError(_cancel());
    final r = await result;
    expect(events, ['confirming'], reason: 'checking, not cancelled');
    expect(r.cancelled, isFalse);
    expect(r.success, isTrue);
    expect(r.creditedAmount, 1);
    expect(paymentStatusKindForResult(r), PaymentStatusKind.success);
    expect((await verification.store.find(_order))!.state,
        PendingVerificationState.credited);
  });

  test('closed after paying, captured but not credited -> Payment '
      'Processing (reconciled), not Cancelled', () async {
    final backend = _Backend(() => _status('CAPTURED', 'PENDING'));
    final (payments, verification, result, _) = await _open(backend);
    payments.debugCheckoutError(_cancel());
    final r = await result;
    expect(r.cancelled, isFalse);
    expect(paymentStatusKindForResult(r), PaymentStatusKind.pending);
    expect(backend.statusCalls, ['GET', 'POST']);
    final record = (await verification.store.find(_order))!;
    expect(verification.uiStatusOf(record),
        RechargeUiStatus.confirmationPending);
  });

  test('cancelled before paying, backend still unpaid -> Processing '
      '(an unpaid snapshot right after closing is not proof)', () async {
    final backend = _Backend(() => _status('CREATED', 'PENDING'));
    final (payments, verification, result, _) = await _open(backend);
    payments.debugCheckoutError(_cancel());
    final r = await result;
    expect(r.cancelled, isFalse);
    expect(paymentStatusKindForResult(r), PaymentStatusKind.pending);
    expect(await verification.unresolvedPaymentFor(_user), isNull,
        reason: 'no payment evidence: a new recharge is not blocked');
  });

  test('backend confirms CANCELLED -> Payment Cancelled', () async {
    final backend = _Backend(() => _status('CANCELLED', 'NOT_CREDITED'));
    final (payments, verification, result, _) = await _open(backend);
    payments.debugCheckoutError(_cancel());
    final r = await result;
    expect(r.cancelled, isTrue);
    expect(paymentStatusKindForResult(r), PaymentStatusKind.cancelled);
  });

  for (final code in [502, 503, 504]) {
    test('status API HTTP $code after the cancel callback -> Processing',
        () async {
      final backend = _Backend(() => http.Response('<html/>', code));
      final (payments, verification, result, _) = await _open(backend);
      payments.debugCheckoutError(_cancel());
      final r = await result;
      expect(r.cancelled, isFalse);
      expect(paymentStatusKindForResult(r), PaymentStatusKind.pending);
      expect((await verification.store.find(_order))!.isClosed, isFalse);
    });
  }

  test('success callback arriving while the cancel check runs wins',
      () async {
    // The cancel check's status call is still in flight when the success
    // callback arrives; the backend then confirms the credit.
    final gate = Completer<http.Response>();
    var first = true;
    final backend = _Backend(() {
      if (first) {
        first = false;
        return gate.future;
      }
      return _status('CAPTURED', 'CREDITED', amount: 1);
    });
    final (payments, verification, result, _) = await _open(backend);
    payments.debugCheckoutError(_cancel());
    await payments.debugCheckoutSuccess(_success());
    final r = await result;
    expect(r.cancelled, isFalse);
    expect(r.success, isTrue,
        reason: 'verify-payment + CREDITED confirmation for this order');
    expect(backend.verifyBodies, hasLength(1));
    // The slow status answer of the cancel check arrives last.
    gate.complete(_status('CREATED', 'PENDING'));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect((await verification.store.find(_order))!.state,
        PendingVerificationState.credited,
        reason: 'a stale cancel-check answer never overwrites the credit');
  });

  test('success callback after the screen already has an outcome is still '
      'persisted and verified', () async {
    final backend = _Backend(() => _status('CREATED', 'PENDING'))
      ..verifyCredits = false;
    final (payments, verification, result, _) = await _open(backend);
    payments.debugCheckoutError(_cancel());
    final r = await result;
    expect(r.cancelled, isFalse);
    await payments.debugCheckoutSuccess(_success());
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final record = (await verification.store.find(_order))!;
    expect(record.paymentId, _payment, reason: 'payment evidence kept');
    expect(record.isClosed, isFalse);
    expect(await verification.unresolvedPaymentFor(_user), isNotNull,
        reason: 'money may be taken: no second payment');
  });

  test('duplicate cancel callbacks complete once', () async {
    final backend = _Backend(() => _status('CREATED', 'PENDING'));
    final (payments, _, result, _) = await _open(backend);
    payments.debugCheckoutError(_cancel());
    payments.debugCheckoutError(_cancel());
    final r = await result;
    expect(r.cancelled, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
}

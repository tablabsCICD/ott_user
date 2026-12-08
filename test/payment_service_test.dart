import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_payment_service.dart';
import 'package:ott/app/core/services/PaymentService.dart';

/// Records calls instead of contacting the backend or opening Checkout.
class _RecordingRazorpay extends RazorpayPaymentService {
  final List<String> calls = [];

  @override
  Future<PaymentOrder> createOrder({
    required double amount,
    required int userId,
    String? idempotencyKey,
  }) async {
    calls.add('createOrder:$amount:$userId');
    return PaymentOrder(
      orderId: 'order_$userId',
      amount: (amount * 100).round(),
      currency: 'INR',
      receipt: 'rcpt',
    );
  }

  @override
  Future<PaymentResult> openCheckout({
    required PaymentOrder order,
    required double amount,
    String description = 'Add Money to Wallet',
    int plan = 0,
    VoidCallback? onConfirming,
    String? localId,
  }) async {
    calls.add('openCheckout:${order.orderId}');
    return PaymentResult(
      success: true,
      message: 'ok',
      orderId: order.orderId,
      gateway: PaymentGatewayType.razorpay,
    );
  }

  @override
  void dispose() => calls.add('dispose');
}

void main() {
  group('Payment models', () {
    test('PaymentOrder parses a Razorpay order', () {
      final order = PaymentOrder.fromJson({
        'orderId': 'order_123',
        'amount': 50000,
        'currency': 'INR',
        'receipt': 'rcpt_1',
      });
      expect(order.orderId, 'order_123');
      expect(order.amount, 50000);
      expect(order.currency, 'INR');
      expect(order.receipt, 'rcpt_1');
      expect(order.toJson().keys,
          unorderedEquals(['orderId', 'amount', 'currency', 'receipt']));
    });

    test('PaymentOrder ignores checkout-session fields from other gateways', () {
      final order = PaymentOrder.fromJson({
        'id': 'order_9',
        'amount': 100,
        'sessionId': 'cs_x',
        'checkoutUrl': 'https://example.com/pay',
      });
      expect(order.orderId, 'order_9');
      expect(order.toJson().containsKey('checkoutUrl'), isFalse);
      expect(order.toJson().containsKey('sessionId'), isFalse);
    });

    test('PaymentResult.toMap keeps Razorpay metadata', () {
      const result = PaymentResult(
        success: true,
        message: 'Payment verified',
        orderId: 'order_123',
        paymentId: 'pay_123',
        signature: 'sig_123',
        gateway: PaymentGatewayType.razorpay,
      );
      final map = result.toMap();
      expect(map['success'], isTrue);
      expect(map['orderId'], 'order_123');
      expect(map['paymentId'], 'pay_123');
      expect(map['gateway'], 'razorpay');
      expect(map.containsKey('sessionId'), isFalse);
    });

    test('Razorpay is the only external gateway', () {
      expect(PaymentGatewayType.values, [PaymentGatewayType.razorpay]);
    });
  });

  group('PaymentService routes every wallet recharge to Razorpay', () {
    test('order creation and checkout go to Razorpay', () async {
      final razorpay = _RecordingRazorpay();
      final service = PaymentService(razorpayService: razorpay);

      final order = await service.createOrder(amount: 250, userId: 42);
      final result = await service.openCheckout(order: order, amount: 250);
      service.dispose();

      expect(razorpay.calls,
          ['createOrder:250.0:42', 'openCheckout:order_42', 'dispose']);
      expect(result.gateway, PaymentGatewayType.razorpay);
      expect(order.currency, 'INR');
    });
  });
}

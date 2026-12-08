import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/payment/models/payment_gateway_type.dart';
import 'package:ott/app/core/payment/models/payment_order.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';

void main() {
  group('Payment Models Test', () {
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

    test('PaymentOrder ignores checkout-session fields from other gateways',
        () {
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

    test('PaymentResult converts toMap and preserves gateway metadata', () {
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
      expect(map['message'], 'Payment verified');
      expect(map['orderId'], 'order_123');
      expect(map['paymentId'], 'pay_123');
      expect(map['gateway'], 'razorpay');
      expect(map.containsKey('sessionId'), isFalse);
    });

    test('Razorpay is the only external gateway', () {
      expect(PaymentGatewayType.values, [PaymentGatewayType.razorpay]);
    });
  });
}

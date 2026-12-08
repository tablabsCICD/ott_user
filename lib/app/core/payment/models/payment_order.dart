class PaymentOrder {
  const PaymentOrder({
    required this.orderId,
    required this.amount,
    required this.currency,
    required this.receipt,
  });

  final String orderId;
  final int amount;
  final String currency;
  final String receipt;

  factory PaymentOrder.fromJson(Map<String, dynamic> json) {
    return PaymentOrder(
      orderId: (json['orderId'] ?? json['id'] ?? '').toString(),
      amount: (json['amount'] as num?)?.toInt() ?? 0,
      currency: (json['currency'] ?? 'INR').toString(),
      receipt: (json['receipt'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'orderId': orderId,
      'amount': amount,
      'currency': currency,
      'receipt': receipt,
    };
  }
}

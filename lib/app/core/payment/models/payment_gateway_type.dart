/// External payment gateway that produced a [PaymentResult].
///
/// Razorpay is the only external gateway (Android and web). iOS wallet
/// recharge uses Apple In-App Purchase, which is not represented here.
enum PaymentGatewayType {
  razorpay,
}

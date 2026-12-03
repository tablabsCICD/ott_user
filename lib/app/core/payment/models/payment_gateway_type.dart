/// External payment gateway that produced a [PaymentResult].
///
/// Razorpay is the only external gateway for wallet recharge, for every
/// country. (Apple In-App Purchase lives on the iOS
/// branch and is not represented here.)
enum PaymentGatewayType {
  razorpay,
}

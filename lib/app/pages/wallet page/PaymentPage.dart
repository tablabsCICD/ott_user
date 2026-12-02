import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/core/payment/razorpay/wallet_api_debug_log.dart';
import 'package:ott/app/core/payment/razorpay/wallet_order_diagnostics.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:ott/app/core/services/PaymentService.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';

class PaymentPage extends StatefulWidget {
  const PaymentPage({
    super.key,
    required this.amount,
    this.description = 'Add Money to Wallet',
    this.plan = 0,
  });

  final double amount;
  final String description;
  final int plan;

  @override
  State<PaymentPage> createState() => _PaymentPageState();
}

class _PaymentPageState extends State<PaymentPage> {
  final PaymentService _paymentService = PaymentService();
  bool _isLoading = true;
  String? _status;
  bool _checkoutStarted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ResponsiveWidget.isMobile(context)) {
        _startPaymentFlow();
      } else {
        setState(() {
          _isLoading = false;
          _status =
              AppLocalizations.of(context)!.payReadyToOpenRazorpayCheckout;
        });
      }
    });
  }

  Future<void> _startPaymentFlow() async {
    if (_checkoutStarted) return;
    _checkoutStarted = true;
    final lang = AppLocalizations.of(context)!;

    try {
      if (mounted) {
        setState(() {
          _isLoading = true;
          _status = lang.payPreparingSecureCheckout;
        });
      }

      if (!PaymentService.isSupportedPlatform) {
        _finish(
          PaymentResult(
            success: false,
            message: lang.payCheckoutUnsupportedPlatform,
          ),
        );
        return;
      }

      final user = await LocalSharePreferences.localSharePreferences.getUser();
      if (user?.id == null) {
        _finish(
          PaymentResult(
            success: false,
            message: lang.payLoginAgainToContinue,
          ),
        );
        return;
      }

      final userCountry = (user?.location?.country ?? '').trim();
      final country = userCountry.isNotEmpty
          ? userCountry
          : WidgetsBinding.instance.platformDispatcher.locale.countryCode;

      final isRazorpay = PaymentGatewaySelector.isIndia(country);

      if (isRazorpay && RazorpayWalletVerificationService.isSupportedPlatform) {
        // Android: never ask for a second payment while an earlier one
        // that Razorpay already took is still being credited.
        final unresolved = await RazorpayWalletVerificationService.instance
            .unresolvedPaymentFor(user!.id!);
        if (!mounted) return;
        if (unresolved != null) {
          _finish(
            PaymentResult(
              success: false,
              pendingVerification: true,
              message: lang.walletPreviousPaymentPending,
              orderId: unresolved.orderId,
              paymentId: unresolved.paymentId,
            ),
          );
          return;
        }
      }

      setState(() {
        _status = isRazorpay
            ? lang.payCreatingRazorpayOrder
            : lang.payCreatingStripeCheckoutSession;
      });

      final order = await _paymentService.createOrder(
        amount: widget.amount,
        userId: user!.id!,
        country: country,
      );

      if (!mounted) {
        return;
      }

      setState(() {
        _status = isRazorpay
            ? lang.payOpeningRazorpayCheckout
            : lang.payOpeningStripeCheckout;
      });

      final result = await _paymentService.openCheckout(
        order: order,
        amount: widget.amount,
        description: widget.description,
        plan: widget.plan,
        country: country,
      );

      _finish(result);
    } on WalletOrderException catch (error) {
      // Order creation failed: checkout was never opened. Keep the HTTP
      // status; the full report goes to the debug console only.
      if (kDebugMode) {
        final report = await _buildDebugReport(error);
        if (report != null) WalletApiDebugLog.block(report);
      }
      _finish(
        PaymentResult(
          success: false,
          message: _orderFailureMessage(lang, error),
          errorCode: error.httpStatus,
        ),
      );
    } catch (error) {
      _finish(
        PaymentResult(
          success: false,
          message: error.toString(),
        ),
      );
    } finally {
      _checkoutStarted = false;
    }
  }

  String _orderFailureMessage(
    AppLocalizations lang,
    WalletOrderException error,
  ) {
    switch (error.kind) {
      case WalletOrderFailureKind.network:
        return lang.walletOrderFailedNetwork;
      case WalletOrderFailureKind.invalidOrder:
        return lang.walletOrderFailedInvalid;
      case WalletOrderFailureKind.authentication:
        return lang.walletOrderFailedSignIn;
      case WalletOrderFailureKind.requestRejected:
      case WalletOrderFailureKind.backendError:
      case WalletOrderFailureKind.upstreamOrGateway:
        return lang.walletOrderFailedHttp('${error.httpStatus ?? '-'}');
    }
  }

  Future<String?> _buildDebugReport(WalletOrderException error) async {
    try {
      var appVersion = 'unknown';
      try {
        final info = await PackageInfo.fromPlatform();
        appVersion = '${info.version} (build ${info.buildNumber})';
      } catch (_) {}
      final platform = kIsWeb ? 'Web' : Platform.operatingSystem;
      final device = kIsWeb
          ? 'Browser'
          : '${Platform.operatingSystem} ${Platform.operatingSystemVersion}';
      return error.buildReport(
        appVersion: appVersion,
        platform: platform,
        device: device,
      );
    } catch (_) {
      return null;
    }
  }

  void _finish(PaymentResult result) {
    if (!mounted) {
      return;
    }

    setState(() {
      _isLoading = false;
      _status = result.message;
    });

    Navigator.pop(context, result.toMap());
  }

  @override
  void dispose() {
    _paymentService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isTvLayout = ResponsiveWidget.isTabletOrTv(context);
    final theme = Theme.of(context);
    final lang = AppLocalizations.of(context)!;

    return Scaffold(
      backgroundColor: isTvLayout ? theme.scaffoldBackgroundColor : null,
      body: Center(
        child: Padding(
          padding: EdgeInsets.all(isTvLayout ? 48 : 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: isTvLayout ? 560 : 360),
            child: Card(
              color: isTvLayout ? theme.cardColor : null,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(isTvLayout ? 24 : 12),
              ),
              child: Padding(
                padding: EdgeInsets.all(isTvLayout ? 32 : 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.lock_rounded,
                      color: theme.primaryColor,
                      size: isTvLayout ? 52 : 36,
                    ),
                    const SizedBox(height: 16),
                    if (_isLoading)
                      CircularProgressIndicator(color: theme.primaryColor),
                    if (_isLoading) const SizedBox(height: 16),
                    Text(
                      _status ?? lang.payPreparingSecureCheckout,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: theme.canvasColor,
                        fontSize: isTvLayout ? 20 : null,
                        fontWeight: isTvLayout ? FontWeight.w600 : null,
                      ),
                    ),
                    if (isTvLayout && !_isLoading) ...[
                      const SizedBox(height: 24),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          OttTvFocus(
                            autofocus: true,
                            onTap: _startPaymentFlow,
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: theme.primaryColor,
                                foregroundColor: Colors.white,
                                minimumSize: const Size(220, 54),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              onPressed: _startPaymentFlow,
                              icon: const Icon(Icons.payment_rounded),
                              label: Text(lang.payOpenCheckout),
                            ),
                          ),
                          const SizedBox(width: 16),
                          OttTvFocus(
                            onTap: () => Navigator.pop(
                              context,
                              const PaymentResult(
                                success: false,
                                cancelled: true,
                                message: PaymentResult.defaultCancelledMessage,
                              ).toMap(),
                            ),
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(150, 54),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              onPressed: () => Navigator.pop(
                                context,
                                const PaymentResult(
                                  success: false,
                                  cancelled: true,
                                  message:
                                      PaymentResult.defaultCancelledMessage,
                                ).toMap(),
                              ),
                              child: Text(lang.cancel),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

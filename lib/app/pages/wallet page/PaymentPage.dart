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
import 'package:ott/app/widgets/tv/tv_design.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';

class PaymentPage extends StatefulWidget {
  const PaymentPage({
    super.key,
    required this.amount,
    this.description = 'Add Money to Wallet',
    this.plan = 0,
    this.paymentService,
  });

  final double amount;
  final String description;
  final int plan;

  /// Defaults to a new [PaymentService]; tests pass one that records calls.
  final PaymentService? paymentService;

  @override
  State<PaymentPage> createState() => _PaymentPageState();
}

class _PaymentPageState extends State<PaymentPage> {
  late final PaymentService _paymentService =
      widget.paymentService ?? PaymentService();
  bool _isLoading = true;
  String? _status;

  /// Razorpay reported success and the backend is confirming the credit.
  bool _confirming = false;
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

      // Razorpay is the wallet gateway for every country; the user's
      // country, locale or mobile code never changes the gateway.
      if (RazorpayWalletVerificationService.isSupportedPlatform) {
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
        _status = lang.payCreatingRazorpayOrder;
      });

      final order = await _paymentService.createOrder(
        amount: widget.amount,
        userId: user!.id!,
      );

      if (!mounted) {
        return;
      }

      setState(() {
        _status = lang.payOpeningRazorpayCheckout;
      });

      final result = await _paymentService.openCheckout(
        order: order,
        amount: widget.amount,
        description: widget.description,
        plan: widget.plan,
        onConfirming: () {
          if (!mounted) return;
          setState(() {
            _confirming = true;
            _status = lang.payStatusConfirmingMessage;
          });
        },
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
      _confirming = false;
      _status = result.message;
    });

    Navigator.pop(context, result.toMap());
  }

  @override
  void dispose() {
    _paymentService.dispose();
    super.dispose();
  }

  void _cancelPayment() {
    Navigator.pop(
      context,
      const PaymentResult(
        success: false,
        cancelled: true,
        message: PaymentResult.defaultCancelledMessage,
      ).toMap(),
    );
  }

  @override
  Widget build(BuildContext context) {
    // No leaving (and paying again) while the payment is being confirmed;
    // on TV this also blocks the remote's Back key.
    return PopScope(
      canPop: !_confirming,
      child: ResponsiveWidget.isAndroidTv(context)
          ? _buildTv(context)
          : _buildStandard(context),
    );
  }

  Widget _buildStandard(BuildContext context) {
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
                    if (_confirming) ...[
                      Text(
                        lang.payStatusConfirmingTitle,
                        key: const ValueKey('payment-confirming-title'),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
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
                            onTap: _cancelPayment,
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(150, 54),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              onPressed: _cancelPayment,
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

  // ---------------- Android TV ----------------

  String get _tvAmountLabel => widget.amount % 1 == 0
      ? widget.amount.toStringAsFixed(0)
      : widget.amount.toStringAsFixed(2);

  /// Android TV: compact, centred secure-checkout panel on the 540 px canvas.
  /// Same state and handlers as the other layouts ([_startPaymentFlow],
  /// [_cancelPayment]); only the presentation differs.
  Widget _buildTv(BuildContext context) {
    final theme = Theme.of(context);
    final lang = AppLocalizations.of(context)!;
    final muted = theme.canvasColor.withValues(alpha: 0.62);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(TvDesign.pageGutter),
          child: Container(
            width: 400,
            padding: const EdgeInsets.fromLTRB(24, 22, 24, 22),
            decoration: BoxDecoration(
              color: theme.cardColor,
              borderRadius: BorderRadius.circular(TvDesign.panelRadius),
              border: Border.all(
                color: theme.canvasColor.withValues(alpha: 0.06),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: theme.primaryColor.withValues(alpha: 0.16),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.lock_rounded,
                        color: theme.primaryColor,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Secure checkout',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TvDesign.sectionTitle(theme),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.description,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TvDesign.caption(theme),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: theme.scaffoldBackgroundColor,
                    borderRadius: BorderRadius.circular(TvDesign.cardRadius),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Amount',
                          style: TextStyle(
                            color: muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        '₹ $_tvAmountLabel',
                        style: TextStyle(
                          color: theme.canvasColor,
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                if (_confirming) ...[
                  Text(
                    lang.payStatusConfirmingTitle,
                    key: const ValueKey('payment-confirming-title'),
                    style: TvDesign.sectionTitle(theme),
                  ),
                  const SizedBox(height: 6),
                ],
                Row(
                  children: [
                    if (_isLoading) ...[
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: theme.primaryColor,
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: Text(
                        _status ?? lang.payPreparingSecureCheckout,
                        maxLines: _confirming ? 5 : 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: theme.canvasColor.withValues(alpha: 0.85),
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
                if (!_isLoading) ...[
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 36,
                          child: ElevatedButton.icon(
                            autofocus: true,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: theme.primaryColor,
                              foregroundColor: Colors.white,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            onPressed: _startPaymentFlow,
                            icon: const Icon(Icons.payment_rounded, size: 16),
                            label: Text(
                              lang.payOpenCheckout,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        height: 36,
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: theme.canvasColor,
                            padding: const EdgeInsets.symmetric(horizontal: 18),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          onPressed: _cancelPayment,
                          child: Text(
                            lang.cancel,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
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
    );
  }
}

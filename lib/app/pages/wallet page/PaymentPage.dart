import 'dart:async';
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
import 'package:ott/app/widgets/payment_status_dialog.dart' show PaymentNotice;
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

  /// The local recharge attempt for this screen (created on open, which is
  /// the moment the user pressed Proceed to Pay).
  Future<PendingRazorpayVerification?>? _attempt;
  bool _checkoutOpened = false;
  bool _finished = false;

  RazorpayWalletVerificationService get _verification =>
      RazorpayWalletVerificationService.instance;

  Future<PendingRazorpayVerification?> _ensureAttempt() =>
      _attempt ??= () async {
        if (!RazorpayWalletVerificationService.isSupportedPlatform) {
          return null;
        }
        final user =
            await LocalSharePreferences.localSharePreferences.getUser();
        if (user?.id == null) return null;
        return _verification.beginAttempt(
          userId: user!.id!,
          amountPaise: (widget.amount * 100).round(),
          plan: widget.plan,
        );
      }();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_ensureAttempt());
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

      final attempt = await _ensureAttempt();

      // Razorpay is the wallet gateway for every country; the user's
      // country, locale or mobile code never changes the gateway.
      if (RazorpayWalletVerificationService.isSupportedPlatform) {
        // Never ask for a second payment while an earlier one that
        // Razorpay already took is still being credited.
        final unresolved = await _verification.unresolvedPaymentFor(user!.id!);
        if (unresolved != null) {
          // This attempt never started: remove it and show the earlier one.
          if (attempt != null) {
            await _verification.discardUnstartedAttempt(attempt.localId);
          }
          if (!mounted) return;
          _finish(
            PaymentResult(
              success: false,
              pendingVerification: true,
              message: lang.walletPreviousPaymentPending,
              orderId: unresolved.orderId,
              paymentId: unresolved.paymentId,
              localId: unresolved.localId,
            ),
          );
          return;
        }
        if (!mounted) return;
      }

      setState(() {
        _status = lang.payCreatingRazorpayOrder;
      });

      final order = await _paymentService.createOrder(
        amount: widget.amount,
        userId: user!.id!,
        idempotencyKey: attempt?.attemptRef,
      );

      if (!mounted) {
        return;
      }

      setState(() {
        _status = lang.payOpeningRazorpayCheckout;
      });

      _checkoutOpened = true;
      final result = await _paymentService.openCheckout(
        localId: attempt?.localId,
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
      // Timeout / no connection / 5xx: the order may exist, so the local
      // attempt is kept unresolved. Checkout never opened, so nothing was
      // paid: this is never reported as an interrupted payment.
      final ambiguous = error.kind == WalletOrderFailureKind.network ||
          error.kind == WalletOrderFailureKind.backendError ||
          error.kind == WalletOrderFailureKind.upstreamOrGateway;
      final attempt = await _attemptOrNull();
      if (attempt != null) {
        await _verification.markOrderFailed(attempt.localId,
            ambiguous: ambiguous);
      }
      // Only a request that got no HTTP response can be a connectivity
      // problem, and only when the device itself reports no connection.
      final offline = error.kind == WalletOrderFailureKind.network &&
          !await _verification.isDeviceOnline();
      final notice = offline
          ? PaymentNotice.offlineBeforePayment
          : ambiguous
              ? PaymentNotice.serviceUnavailable
              : PaymentNotice.notStarted;
      _logDialogTrigger(
        notice: notice,
        localId: attempt?.localId,
        kind: error.kind.name,
        httpStatus: error.httpStatus,
        exceptionType: error.last?.exceptionType,
        online: !offline,
        elapsed: error.last?.duration,
      );
      _finish(
        PaymentResult(
          success: false,
          notice: notice,
          message: _orderFailureMessage(lang, error),
          errorCode: error.httpStatus,
          localId: attempt?.localId,
        ),
      );
    } catch (error) {
      final attempt = await _attemptOrNull();
      if (attempt != null && !_checkoutOpened) {
        await _verification.markOrderFailed(attempt.localId, ambiguous: true);
      }
      _logDialogTrigger(
        notice: _checkoutOpened ? 'unexpected_after_checkout' : 'not_started',
        localId: attempt?.localId,
        kind: 'unexpected',
        exceptionType: error.runtimeType.toString(),
      );
      _finish(
        PaymentResult(
          success: false,
          // An app error before checkout is not a connection problem.
          notice: _checkoutOpened ? null : PaymentNotice.notStarted,
          message: _checkoutOpened
              ? error.toString()
              : lang.payStatusNotStartedMessage,
          localId: attempt?.localId,
        ),
      );
    } finally {
      _checkoutStarted = false;
    }
  }

  /// The local attempt, or null when creating it failed.
  Future<PendingRazorpayVerification?> _attemptOrNull() async {
    try {
      return await _attempt;
    } catch (_) {
      return null;
    }
  }

  /// Debug builds only; never logs tokens, signatures or payment details.
  static void _logDialogTrigger({
    required String notice,
    required String? localId,
    required String kind,
    int? httpStatus,
    String? exceptionType,
    bool? online,
    Duration? elapsed,
  }) {
    if (!kDebugMode) return;
    debugPrint('[WALLET_RECHARGE] DIALOG_TRIGGER source=create_order '
        'stage=before_checkout local=${localId ?? '-'} result=$notice '
        'failure=$kind http=${httpStatus ?? '-'} '
        'exception=${exceptionType ?? '-'} online=${online ?? '-'} '
        'elapsedMs=${elapsed?.inMilliseconds ?? '-'} '
        'endpoint=POST api/razorpay/create-order');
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
    _finished = true;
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
    // Left before checkout opened (back button, Cancel): nothing was paid.
    // The attempt stays in history as Cancelled; no dialog is shown.
    if (!_finished && !_checkoutOpened) {
      final attempt = _attempt;
      if (attempt != null) {
        unawaited(attempt.then((a) {
          if (a != null) {
            return _verification.cancelAttempt(a.localId,
                reason: 'left_before_checkout');
          }
        }));
      }
    }
    _paymentService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isTvLayout = ResponsiveWidget.isTabletOrTv(context);
    final theme = Theme.of(context);
    final lang = AppLocalizations.of(context)!;

    // No leaving (and paying again) while the payment is being confirmed.
    return PopScope(
      canPop: !_confirming,
      child: Scaffold(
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
                              onTap: () => Navigator.pop(
                                context,
                                const PaymentResult(
                                  success: false,
                                  cancelled: true,
                                  message:
                                      PaymentResult.defaultCancelledMessage,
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
      ),
    );
  }
}

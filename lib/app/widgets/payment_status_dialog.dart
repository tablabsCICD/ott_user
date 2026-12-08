import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';
import 'package:ott/app/pages/help%20support%20page/HelpSupportPage.dart';
import 'package:ott/l10n/app_localizations.dart';

/// Customer-facing wallet recharge states.
enum PaymentStatusKind {
  /// Verifying with the backend (shown on the payment screen).
  confirming,

  /// Money may have been taken; the credit is not confirmed yet.
  pending,

  /// An active payment (checkout opened) was interrupted; recoverable.
  interrupted,

  /// The device was offline before any payment was started.
  noInternet,

  /// The payment service did not answer (5xx, timeout, unreachable server)
  /// before any payment was started. Never a connectivity claim.
  serviceUnavailable,

  /// The recharge never reached checkout (rejected request, expired
  /// session, invalid order, app error): nothing was paid.
  notStarted,

  /// Payment definitively failed.
  unsuccessful,
  cancelled,

  /// The backend confirmed the wallet credit for this transaction.
  success,

  /// Needs manual verification.
  underReview,
}

/// Maps a payment result ([PaymentResult.toMap]). Returns null when there is
/// nothing to report for the user's current action: no result (the payment
/// screen was left before anything happened) or a check that finished for
/// a previous account.
PaymentStatusKind? paymentStatusKindFor(Object? result) {
  if (result is! Map) return null;
  if (result['notice'] == 'account_changed') return null;
  if (result['success'] == true) return PaymentStatusKind.success;
  if (result['underReview'] == true) return PaymentStatusKind.underReview;
  if (result['interrupted'] == true) return PaymentStatusKind.interrupted;
  switch (result['notice']) {
    case PaymentNotice.offlineBeforePayment:
      return PaymentStatusKind.noInternet;
    case PaymentNotice.serviceUnavailable:
      return PaymentStatusKind.serviceUnavailable;
    case PaymentNotice.notStarted:
      return PaymentStatusKind.notStarted;
  }
  if (result['pendingVerification'] == true) return PaymentStatusKind.pending;
  if (result['cancelled'] == true) return PaymentStatusKind.cancelled;
  return PaymentStatusKind.unsuccessful;
}

/// [PaymentResult.notice] values for a recharge that never reached checkout.
abstract final class PaymentNotice {
  static const offlineBeforePayment = 'offline_before_payment';
  static const serviceUnavailable = 'service_unavailable';
  static const notStarted = 'not_started';
}

PaymentStatusKind? paymentStatusKindForResult(PaymentResult result) =>
    paymentStatusKindFor(result.toMap());

/// Ensures only one payment dialog is visible at a time and that the same
/// transaction event is never shown twice (duplicate callbacks, rebuilds).
class PaymentDialogManager {
  PaymentDialogManager._();

  static final PaymentDialogManager instance = PaymentDialogManager._();

  bool _open = false;
  final Set<String> _shown = {};

  bool get isOpen => _open;

  /// [eventKey] identifies one transaction event (for example
  /// `localId:result`); null for user-requested checks, which are always
  /// shown unless another payment dialog is already open.
  Future<void> show(
    BuildContext context,
    WidgetBuilder builder, {
    String? eventKey,
  }) async {
    if (_open || !context.mounted) return;
    if (eventKey != null && !_shown.add(eventKey)) return;
    _open = true;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: builder,
      );
    } finally {
      _open = false;
    }
  }

  @visibleForTesting
  void reset() {
    _open = false;
    _shown.clear();
  }
}

/// Shows the status dialog for a payment screen result, through
/// [PaymentDialogManager]. [checkStatus] re-checks the same transaction
/// (never creates a new one); [onCredited] runs when a check confirms the
/// credit (refresh wallet balance/history). Nothing is shown when there is
/// no result to report.
Future<void> showPaymentStatusDialog(
  BuildContext context, {
  required Object? result,
  Future<PaymentResult> Function(String id)? checkStatus,
  VoidCallback? onCredited,
  VoidCallback? onRechargeWallet,
  bool userInitiated = false,
}) async {
  final kind = paymentStatusKindFor(result);
  if (kind == null || result is! Map) return;
  final localId = result['localId']?.toString();
  final orderId = result['orderId']?.toString();
  final reference = localId ?? orderId;
  await PaymentDialogManager.instance.show(
    context,
    (_) => PaymentStatusDialog(
      kind: kind,
      creditedAmount: (result['creditedAmount'] as num?)?.toDouble(),
      orderId: orderId,
      localId: localId,
      paymentId: result['paymentId']?.toString(),
      notice: result['notice']?.toString(),
      message: kind == PaymentStatusKind.notStarted
          ? result['message']?.toString()
          : null,
      checkStatus: checkStatus,
      onCredited: onCredited,
      onRechargeWallet: onRechargeWallet,
    ),
    // A check the user asked for is always answered; automatic events for
    // the same transaction and state are shown once.
    eventKey: userInitiated || reference == null
        ? null
        : '$reference:${kind.name}:${result['notice'] ?? ''}',
  );
}

class PaymentStatusDialog extends StatefulWidget {
  const PaymentStatusDialog({
    super.key,
    required this.kind,
    this.creditedAmount,
    this.orderId,
    this.localId,
    this.paymentId,
    this.notice,
    this.message,
    this.checkStatus,
    this.onCredited,
    this.onRechargeWallet,
    this.cooldown = const Duration(seconds: 10),
  });

  final PaymentStatusKind kind;
  final double? creditedAmount;
  final String? orderId;

  /// Local recharge attempt; checked in preference to [orderId].
  final String? localId;
  final String? paymentId;

  /// `no_internet` / `timeout` note from the last check.
  final String? notice;

  /// Specific reason, shown only for [PaymentStatusKind.notStarted].
  final String? message;
  final Future<PaymentResult> Function(String id)? checkStatus;
  final VoidCallback? onCredited;

  /// Shown as "Recharge Wallet" on a confirmed cancellation only.
  final VoidCallback? onRechargeWallet;

  /// Check is disabled this long after a still-pending answer.
  final Duration cooldown;

  @override
  State<PaymentStatusDialog> createState() => _PaymentStatusDialogState();
}

class _PaymentStatusDialogState extends State<PaymentStatusDialog> {
  late PaymentStatusKind _kind = widget.kind;
  late double? _creditedAmount = widget.creditedAmount;
  late String? _paymentId = widget.paymentId;
  late String? _notice = widget.notice;
  bool _checking = false;
  Timer? _cooldownTimer;

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    super.dispose();
  }

  String? get _checkId {
    final local = widget.localId?.trim() ?? '';
    if (local.isNotEmpty && !local.startsWith('order:')) return local;
    final order = widget.orderId?.trim() ?? '';
    return order.isEmpty ? (local.isEmpty ? null : local) : order;
  }

  String? get _reference {
    final payment = _paymentId?.trim() ?? '';
    if (payment.isNotEmpty) return payment;
    final order = widget.orderId?.trim() ?? '';
    return order.isEmpty ? null : order;
  }

  bool get _hasOrderReference => (widget.orderId?.trim() ?? '').isNotEmpty;

  /// Check Payment Status is offered for unresolved states and, for an
  /// unsuccessful payment, only when a payment reference exists.
  bool get _canCheck {
    if (widget.checkStatus == null || _checkId == null) return false;
    switch (_kind) {
      case PaymentStatusKind.pending:
      case PaymentStatusKind.interrupted:
      case PaymentStatusKind.underReview:
        return true;
      case PaymentStatusKind.unsuccessful:
        return _hasOrderReference;
      case PaymentStatusKind.cancelled:
      case PaymentStatusKind.success:
      case PaymentStatusKind.confirming:
      // Nothing was paid: there is no payment status to check.
      case PaymentStatusKind.noInternet:
      case PaymentStatusKind.serviceUnavailable:
      case PaymentStatusKind.notStarted:
        return false;
    }
  }

  bool get _coolingDown => _cooldownTimer?.isActive ?? false;

  Future<void> _check() async {
    if (_checking || _coolingDown || !_canCheck) return;
    setState(() {
      _checking = true;
      _notice = null;
    });
    try {
      final result = await widget.checkStatus!(_checkId!);
      if (!mounted) return;
      final next = paymentStatusKindForResult(result);
      setState(() {
        // A manual check that is still unresolved says so explicitly.
        _notice = next == PaymentStatusKind.pending &&
                (result.notice == null || result.notice == 'cooldown')
            ? 'still_processing'
            : result.notice;
        if (next != null &&
            result.notice != 'timeout' &&
            result.notice != 'no_internet') {
          _kind = next;
        }
        _creditedAmount = result.creditedAmount ?? _creditedAmount;
        _paymentId = result.paymentId ?? _paymentId;
      });
      if (next == PaymentStatusKind.success) {
        widget.onCredited?.call();
      } else {
        _cooldownTimer?.cancel();
        _cooldownTimer = Timer(widget.cooldown, () {
          if (mounted) setState(() {});
        });
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  void _contactSupport() {
    final navigator = Navigator.of(context);
    navigator.pop();
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const HelpSupportPage()),
    );
  }

  static String _formatAmount(double value) => value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(2);

  @override
  Widget build(BuildContext context) {
    final lang = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final (IconData icon, Color color, String title, String message) =
        switch (_kind) {
      PaymentStatusKind.confirming => (
          Icons.hourglass_top_rounded,
          scheme.primary,
          lang.payStatusConfirmingTitle,
          lang.payStatusConfirmingMessage,
        ),
      PaymentStatusKind.pending => (
          Icons.schedule_rounded,
          Colors.orange.shade700,
          lang.payStatusPendingTitle,
          lang.payStatusPendingMessage,
        ),
      PaymentStatusKind.interrupted => (
          Icons.wifi_off_rounded,
          Colors.orange.shade700,
          lang.payStatusInterruptedTitle,
          lang.payStatusInterruptedMessage,
        ),
      PaymentStatusKind.noInternet => (
          Icons.wifi_off_rounded,
          Colors.orange.shade700,
          lang.payStatusNoInternetTitle,
          lang.payStatusNoInternetBeforePaymentMessage,
        ),
      PaymentStatusKind.serviceUnavailable => (
          Icons.cloud_off_rounded,
          Colors.orange.shade700,
          lang.payStatusServiceUnavailableTitle,
          lang.payStatusServiceUnavailableMessage,
        ),
      PaymentStatusKind.notStarted => (
          Icons.info_outline_rounded,
          scheme.onSurfaceVariant,
          lang.payStatusNotStartedTitle,
          widget.message ?? lang.payStatusNotStartedMessage,
        ),
      PaymentStatusKind.unsuccessful => (
          Icons.error_outline_rounded,
          scheme.error,
          lang.payStatusFailedTitle,
          lang.payStatusFailedMessage,
        ),
      PaymentStatusKind.cancelled => (
          Icons.cancel_outlined,
          scheme.onSurfaceVariant,
          lang.payStatusCancelledTitle,
          lang.payStatusCancelledMessage,
        ),
      PaymentStatusKind.success => (
          Icons.check_circle_rounded,
          Colors.green.shade600,
          lang.payStatusSuccessTitle,
          _creditedAmount == null
              ? lang.payStatusSuccessNoAmountMessage
              : lang.payStatusSuccessMessage(_formatAmount(_creditedAmount!)),
        ),
      PaymentStatusKind.underReview => (
          Icons.manage_search_rounded,
          Colors.orange.shade700,
          lang.payStatusReviewTitle,
          lang.payStatusReviewMessage,
        ),
    };

    final noticeText = switch (_notice) {
      'no_internet' => lang.payStatusNoInternetMessage,
      'timeout' => lang.payStatusTimeoutMessage,
      'still_processing' => lang.payStatusStillProcessing,
      _ => null,
    };
    final showReference = _reference != null &&
        (_kind == PaymentStatusKind.underReview ||
            _kind == PaymentStatusKind.pending ||
            _kind == PaymentStatusKind.interrupted);
    final isSuccess = _kind == PaymentStatusKind.success;
    final brandButton = FilledButton.styleFrom(
      backgroundColor: scheme.primary,
      foregroundColor: Colors.white,
    );

    final actions = <Widget>[
      if (_kind == PaymentStatusKind.underReview)
        TextButton(
          key: const ValueKey('payment-status-support'),
          onPressed: _checking ? null : _contactSupport,
          child: Text(lang.payStatusContactSupport),
        ),
      if (!isSuccess)
        TextButton(
          key: const ValueKey('payment-status-close'),
          autofocus: !_canCheck,
          onPressed: _checking ? null : () => Navigator.of(context).pop(),
          child: Text(lang.payStatusClose),
        ),
      if (_canCheck)
        FilledButton(
          key: const ValueKey('payment-status-check'),
          autofocus: true,
          style: brandButton,
          onPressed: _checking || _coolingDown ? null : _check,
          child: _checking
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(lang.payStatusCheckButton),
        ),
      if (_kind == PaymentStatusKind.cancelled && widget.onRechargeWallet != null)
        FilledButton(
          key: const ValueKey('payment-status-recharge'),
          autofocus: true,
          style: brandButton,
          // Closes this dialog, then lets the screen start a NEW recharge
          // (never reopens the old Checkout).
          onPressed: () {
            Navigator.of(context).pop();
            widget.onRechargeWallet!();
          },
          child: Text(lang.rechargeWallet),
        ),
      if (isSuccess)
        FilledButton(
          key: const ValueKey('payment-status-done'),
          autofocus: true,
          style: brandButton,
          onPressed: () => Navigator.of(context).pop(),
          child: Text(lang.payStatusDone),
        ),
    ];

    return PopScope(
      canPop: !_checking,
      child: AlertDialog(
        // The app's dark surface is pure black: lift the dialog off it.
        backgroundColor: theme.brightness == Brightness.dark
            ? const Color(0xFF1C1C1E)
            : null,
        icon: Icon(icon, color: color, size: 40),
        title: Text(title, textAlign: TextAlign.center),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(message, style: theme.textTheme.bodyMedium),
            if (showReference) ...[
              const SizedBox(height: 12),
              SelectableText(
                lang.payStatusReference(_reference!),
                key: const ValueKey('payment-status-reference'),
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            if (_checking) ...[
              const SizedBox(height: 12),
              Text(
                lang.payStatusChecking,
                key: const ValueKey('payment-status-checking'),
                style: theme.textTheme.bodySmall,
              ),
            ] else if (noticeText != null) ...[
              const SizedBox(height: 12),
              Text(
                noticeText,
                key: const ValueKey('payment-status-notice'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: Colors.orange.shade800,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
        actionsOverflowAlignment: OverflowBarAlignment.end,
        actionsOverflowButtonSpacing: 8,
        actions: actions,
      ),
    );
  }
}

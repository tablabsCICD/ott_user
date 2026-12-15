import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ott/app/pages/help%20support%20page/HelpSupportPage.dart';
import 'package:ott/l10n/app_localizations.dart';

/// Customer-facing wallet recharge states (same states and wording as the
/// Android/web wallet recharge).
enum PaymentStatusKind {
  /// Verifying with the backend.
  confirming,

  /// The payment was taken; the credit is not confirmed yet.
  pending,

  /// Paid, but the backend could not be asked right now (timeout / server
  /// error); checked again automatically.
  confirmationPending,

  /// Apple could not verify the Apple Account before the purchase (nothing
  /// was charged).
  appleAccountVerification,

  /// A payment may have been made but the connection dropped before it was
  /// confirmed; the transaction is saved and recoverable.
  interrupted,

  /// The device was offline before any payment was started.
  noInternet,

  /// The payment service did not answer (5xx, timeout, unreachable server)
  /// before any payment was started. Never a connectivity claim.
  serviceUnavailable,

  /// The recharge never reached the Apple purchase sheet (rejected request,
  /// expired session, app error): nothing was paid.
  notStarted,

  /// The payment did not complete.
  unsuccessful,
  cancelled,

  /// The backend confirmed the wallet credit.
  success,

  /// Needs manual verification (contact support).
  underReview,
}

/// The result of a "Check Payment Status" request.
class PaymentStatusUpdate {
  const PaymentStatusUpdate({
    required this.kind,
    this.creditedAmount,
    this.reference,
    this.alreadyProcessed = false,
    this.notice,
    this.message,
  });

  final PaymentStatusKind kind;

  /// The amount the backend credited; null when not reported.
  final double? creditedAmount;

  /// Transaction reference shown for pending / under review.
  final String? reference;

  /// The credit had already been added earlier (duplicate confirmation).
  final bool alreadyProcessed;

  /// `no_internet` / `timeout`: the last check could not reach the backend;
  /// the state shown is unchanged (never turned into a failure).
  /// `still_processing`: a manual check found the payment still unresolved.
  final String? notice;

  /// Specific reason, shown only for [PaymentStatusKind.notStarted].
  final String? message;
}

/// Ensures only one payment dialog is visible at a time and that the same
/// transaction event is never shown twice (duplicate callbacks, rebuilds).
class PaymentDialogManager {
  PaymentDialogManager._();

  static final PaymentDialogManager instance = PaymentDialogManager._();

  bool _open = false;
  final Set<String> _shown = {};

  bool get isOpen => _open;

  /// [eventKey] identifies one transaction event; null for user-requested
  /// checks, which are always shown unless another payment dialog is open.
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

/// Shows the status dialog through [PaymentDialogManager]. [checkStatus]
/// re-checks the same transaction (it never starts a new payment);
/// [onCredited] runs when a check confirms the credit (refresh wallet
/// balance/history). [eventKey] de-duplicates automatic events; leave it
/// null for a check the user asked for.
Future<void> showPaymentStatusDialog(
  BuildContext context, {
  required PaymentStatusUpdate status,
  Future<PaymentStatusUpdate> Function()? checkStatus,
  VoidCallback? onCredited,
  String? eventKey,
  VoidCallback? onRechargeWallet,
}) {
  return PaymentDialogManager.instance.show(
    context,
    (_) => PaymentStatusDialog(
      status: status,
      checkStatus: checkStatus,
      onCredited: onCredited,
      onRechargeWallet: onRechargeWallet,
    ),
    eventKey: eventKey,
  );
}

class PaymentStatusDialog extends StatefulWidget {
  const PaymentStatusDialog({
    super.key,
    required this.status,
    this.checkStatus,
    this.onCredited,
    this.onRechargeWallet,
    this.cooldown = const Duration(seconds: 10),
  });

  final PaymentStatusUpdate status;
  final Future<PaymentStatusUpdate> Function()? checkStatus;
  final VoidCallback? onCredited;

  /// Shown as "Recharge Wallet" on a confirmed cancellation only (opens the
  /// recharge screen; never reopens the old purchase).
  final VoidCallback? onRechargeWallet;

  /// Check is disabled this long after a still-unresolved answer.
  final Duration cooldown;

  @override
  State<PaymentStatusDialog> createState() => _PaymentStatusDialogState();
}

class _PaymentStatusDialogState extends State<PaymentStatusDialog> {
  late PaymentStatusUpdate _status = widget.status;
  bool _checking = false;
  Timer? _cooldownTimer;

  PaymentStatusKind get _kind => _status.kind;

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    super.dispose();
  }

  bool get _coolingDown => _cooldownTimer?.isActive ?? false;

  String? get _reference {
    final reference = _status.reference?.trim() ?? '';
    return reference.isEmpty ? null : reference;
  }

  /// Check Payment Status is offered for unresolved states (and for an
  /// unsuccessful payment with a reference), never for success/cancel.
  bool get _canCheck {
    if (widget.checkStatus == null || _reference == null) return false;
    switch (_kind) {
      case PaymentStatusKind.pending:
      case PaymentStatusKind.confirmationPending:
      case PaymentStatusKind.interrupted:
      case PaymentStatusKind.underReview:
      case PaymentStatusKind.unsuccessful:
        return true;
      case PaymentStatusKind.cancelled:
      case PaymentStatusKind.success:
      case PaymentStatusKind.confirming:
      // Nothing was paid: there is no payment status to check.
      case PaymentStatusKind.noInternet:
      case PaymentStatusKind.serviceUnavailable:
      case PaymentStatusKind.notStarted:
      case PaymentStatusKind.appleAccountVerification:
        return false;
    }
  }

  Future<void> _check() async {
    if (_checking || _coolingDown || !_canCheck) return;
    final reference = _reference;
    setState(() {
      _checking = true;
      _status = PaymentStatusUpdate(
        kind: _status.kind,
        creditedAmount: _status.creditedAmount,
        reference: _status.reference,
        alreadyProcessed: _status.alreadyProcessed,
      );
    });
    try {
      final next = await widget.checkStatus!();
      if (!mounted) return;
      final unreachable =
          next.notice == 'timeout' || next.notice == 'no_internet';
      setState(() {
        _status = PaymentStatusUpdate(
          // A check that could not reach the backend never changes the
          // state (an unresolved payment is not turned into a failure).
          kind: unreachable ? _status.kind : next.kind,
          creditedAmount: next.creditedAmount ?? _status.creditedAmount,
          reference: next.reference ?? reference,
          alreadyProcessed: next.alreadyProcessed,
          // A manual check that is still unresolved says so explicitly.
          notice: !unreachable &&
                  next.notice == null &&
                  (next.kind == PaymentStatusKind.pending ||
                      next.kind == PaymentStatusKind.confirmationPending ||
                      next.kind == PaymentStatusKind.interrupted)
              ? 'still_processing'
              : next.notice,
        );
      });
      if (!unreachable && next.kind == PaymentStatusKind.success) {
        widget.onCredited?.call();
      } else {
        _cooldownTimer?.cancel();
        _cooldownTimer = Timer(widget.cooldown, () {
          if (mounted) setState(() {});
        });
      }
    } catch (_) {
      // Keep the current state; the transaction stays pending.
      if (mounted) {
        setState(() => _status = PaymentStatusUpdate(
              kind: _status.kind,
              creditedAmount: _status.creditedAmount,
              reference: _status.reference,
              alreadyProcessed: _status.alreadyProcessed,
              notice: 'timeout',
            ));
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
    final creditedAmount = _status.creditedAmount;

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
      PaymentStatusKind.confirmationPending => (
          Icons.schedule_rounded,
          Colors.orange.shade700,
          lang.payStatusConfirmationPendingTitle,
          lang.payStatusConfirmationPendingMessage,
        ),
      PaymentStatusKind.appleAccountVerification => (
          Icons.person_off_outlined,
          Colors.orange.shade700,
          lang.payStatusAppleAccountTitle,
          lang.payStatusAppleAccountMessage,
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
          _status.message ?? lang.payStatusNotStartedMessage,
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
          _status.alreadyProcessed
              ? lang.payStatusAlreadyAddedMessage
              : creditedAmount == null
                  ? lang.payStatusSuccessNoAmountMessage
                  : lang.payStatusSuccessMessage(_formatAmount(creditedAmount)),
        ),
      PaymentStatusKind.underReview => (
          Icons.manage_search_rounded,
          Colors.orange.shade700,
          lang.payStatusReviewTitle,
          lang.payStatusReviewMessage,
        ),
    };

    final noticeText = switch (_status.notice) {
      'no_internet' => lang.payStatusNoInternetMessage,
      'timeout' => lang.payStatusTimeoutMessage,
      'no_payment_found' => lang.rechargeNoApplePaymentFound,
      'still_processing' => lang.payStatusStillProcessing,
      _ => null,
    };
    final showReference = _reference != null &&
        (_kind == PaymentStatusKind.underReview ||
            _kind == PaymentStatusKind.pending ||
            _kind == PaymentStatusKind.confirmationPending ||
            _kind == PaymentStatusKind.interrupted ||
            _kind == PaymentStatusKind.unsuccessful);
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
      if (_kind == PaymentStatusKind.cancelled &&
          widget.onRechargeWallet != null)
        FilledButton(
          key: const ValueKey('payment-status-recharge'),
          autofocus: true,
          style: brandButton,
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

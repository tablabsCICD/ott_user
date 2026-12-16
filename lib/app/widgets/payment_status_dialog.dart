import 'package:flutter/material.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';
import 'package:ott/app/pages/help%20support%20page/HelpSupportPage.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';

/// Customer-facing wallet recharge states.
enum PaymentStatusKind {
  /// Verifying with the backend (shown on the payment screen).
  confirming,

  /// Money may have been taken; the credit is not confirmed yet.
  pending,

  /// Payment failed, but a bank deduction cannot be ruled out.
  unsuccessful,
  cancelled,

  /// The backend confirmed the wallet credit for this order.
  success,

  /// Needs manual verification.
  underReview,
}

/// Maps the result a payment screen returns ([PaymentResult.toMap]).
PaymentStatusKind paymentStatusKindFor(Object? result) {
  if (result is! Map) return PaymentStatusKind.unsuccessful;
  if (result['success'] == true) return PaymentStatusKind.success;
  if (result['underReview'] == true) return PaymentStatusKind.underReview;
  if (result['pendingVerification'] == true) return PaymentStatusKind.pending;
  if (result['cancelled'] == true) return PaymentStatusKind.cancelled;
  return PaymentStatusKind.unsuccessful;
}

PaymentStatusKind paymentStatusKindForResult(PaymentResult result) =>
    paymentStatusKindFor(result.toMap());

/// Shows the status dialog for a payment screen result. [checkStatus]
/// re-checks the original order (never creates a new one); [onCredited]
/// runs when a check confirms the credit (refresh wallet balance/history).
Future<void> showPaymentStatusDialog(
  BuildContext context, {
  required Object? result,
  Future<PaymentResult> Function(String orderId)? checkStatus,
  VoidCallback? onCredited,
}) {
  final map = result is Map ? result : const {};
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PaymentStatusDialog(
      kind: paymentStatusKindFor(result),
      creditedAmount: (map['creditedAmount'] as num?)?.toDouble(),
      orderId: map['orderId']?.toString(),
      paymentId: map['paymentId']?.toString(),
      checkStatus: checkStatus,
      onCredited: onCredited,
    ),
  );
}

class PaymentStatusDialog extends StatefulWidget {
  const PaymentStatusDialog({
    super.key,
    required this.kind,
    this.creditedAmount,
    this.orderId,
    this.paymentId,
    this.checkStatus,
    this.onCredited,
  });

  final PaymentStatusKind kind;
  final double? creditedAmount;
  final String? orderId;
  final String? paymentId;
  final Future<PaymentResult> Function(String orderId)? checkStatus;
  final VoidCallback? onCredited;

  @override
  State<PaymentStatusDialog> createState() => _PaymentStatusDialogState();
}

class _PaymentStatusDialogState extends State<PaymentStatusDialog> {
  late PaymentStatusKind _kind = widget.kind;
  late double? _creditedAmount = widget.creditedAmount;
  late String? _paymentId = widget.paymentId;
  bool _checking = false;

  /// The highlighted action (Check Recharge Status, Done, or Close when it
  /// is the only one). On TV it keeps the remote's focus across a check.
  final FocusNode _primaryFocus =
      FocusNode(debugLabel: 'payment-status-primary');

  @override
  void dispose() {
    _primaryFocus.dispose();
    super.dispose();
  }

  String? get _reference {
    final payment = _paymentId?.trim() ?? '';
    if (payment.isNotEmpty) return payment;
    final order = widget.orderId?.trim() ?? '';
    return order.isEmpty ? null : order;
  }

  bool get _canCheck =>
      widget.checkStatus != null &&
      (widget.orderId?.isNotEmpty ?? false) &&
      _kind != PaymentStatusKind.success &&
      _kind != PaymentStatusKind.confirming;

  Future<void> _check() async {
    if (_checking || !_canCheck) return;
    setState(() => _checking = true);
    try {
      final result = await widget.checkStatus!(widget.orderId!);
      if (!mounted) return;
      final next = paymentStatusKindForResult(result);
      setState(() {
        // A cancelled/failed check keeps the screen's original wording
        // unless the backend now reports something more specific.
        if (next != PaymentStatusKind.unsuccessful ||
            _kind == PaymentStatusKind.pending) {
          _kind = next;
        }
        _creditedAmount = result.creditedAmount ?? _creditedAmount;
        _paymentId = result.paymentId ?? _paymentId;
      });
      if (next == PaymentStatusKind.success) widget.onCredited?.call();
    } finally {
      if (mounted) {
        setState(() => _checking = false);
        // The primary action may have changed (Check -> Done): give it the
        // focus so the remote's Select works without an arrow key first.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _primaryFocus.context != null) {
            _primaryFocus.requestFocus();
          }
        });
      }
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
    // Android TV / Jio STB: remote-only, landscape canvas.
    final isTv = ResponsiveWidget.isAndroidTv(context);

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

    final showReference = _reference != null &&
        (_kind == PaymentStatusKind.underReview ||
            _kind == PaymentStatusKind.pending);
    final isSuccess = _kind == PaymentStatusKind.success;
    final brandButton = FilledButton.styleFrom(
      backgroundColor: scheme.primary,
      foregroundColor: Colors.white,
    );

    // On TV a disabled button would drop the remote's focus, so buttons stay
    // enabled while a check runs and their handlers ignore presses instead.
    VoidCallback? whenIdle(VoidCallback action) => isTv
        ? () {
            if (!_checking) action();
          }
        : (_checking ? null : action);
    final closeIsPrimary = !isSuccess && !_canCheck;

    final actions = <Widget>[
      if (_kind == PaymentStatusKind.underReview)
        TextButton(
          key: const ValueKey('payment-status-support'),
          onPressed: whenIdle(_contactSupport),
          child: Text(lang.payStatusContactSupport),
        ),
      if (!isSuccess)
        TextButton(
          key: const ValueKey('payment-status-close'),
          focusNode: closeIsPrimary ? _primaryFocus : null,
          autofocus: closeIsPrimary,
          onPressed: whenIdle(() => Navigator.of(context).pop()),
          child: Text(lang.payStatusClose),
        ),
      if (_canCheck)
        FilledButton(
          key: const ValueKey('payment-status-check'),
          focusNode: _primaryFocus,
          autofocus: true,
          style: brandButton,
          onPressed: whenIdle(_check),
          child: _checking
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(lang.payStatusCheckButton),
        ),
      if (isSuccess)
        FilledButton(
          key: const ValueKey('payment-status-done'),
          focusNode: _primaryFocus,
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
        icon: Icon(icon, color: color, size: isTv ? 30 : 40),
        title: Text(
          title,
          textAlign: TextAlign.center,
          style: isTv
              ? theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                )
              : null,
        ),
        scrollable: true,
        content: ConstrainedBox(
          // TV: a wide landscape panel instead of a tall phone dialog.
          constraints: BoxConstraints(
            minWidth: isTv ? 460 : 0,
            maxWidth: isTv ? 520 : double.infinity,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(message, style: theme.textTheme.bodyMedium),
              if (showReference) ...[
                const SizedBox(height: 12),
                // SelectableText would take the remote's focus on TV.
                if (isTv)
                  Text(
                    lang.payStatusReference(_reference!),
                    key: const ValueKey('payment-status-reference'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  )
                else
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
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
        actionsOverflowAlignment: OverflowBarAlignment.end,
        actionsOverflowButtonSpacing: 8,
        actions: actions,
      ),
    );
  }
}

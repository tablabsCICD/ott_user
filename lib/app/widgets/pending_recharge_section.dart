import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/app/pages/help%20support%20page/HelpSupportPage.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'package:ott/l10n/app_localizations.dart';

/// Local wallet recharge attempts shown at the top of the wallet transaction
/// history: every attempt from Proceed to Pay until it is resolved. These
/// are never shown as credited money; the backend history stays the record
/// of credits, and a credited attempt is hidden once the backend history
/// shows it.
class PendingRechargeSection extends StatefulWidget {
  const PendingRechargeSection({
    super.key,
    this.service,
    this.currentUserId,
    this.onCredited,
    this.backendHistoryIds = const {},
    this.reconcileOnOpen = true,
  });

  /// Defaults to [RazorpayWalletVerificationService.instance].
  final RazorpayWalletVerificationService? service;

  /// Defaults to the signed-in user from local storage.
  final Future<int?> Function()? currentUserId;

  /// Refresh wallet balance and history after a confirmed credit.
  final VoidCallback? onCredited;

  /// IDs of the backend wallet history entries currently shown.
  final Set<String> backendHistoryIds;

  /// Run one reconciliation pass when the wallet opens.
  final bool reconcileOnOpen;

  @override
  State<PendingRechargeSection> createState() => _PendingRechargeSectionState();
}

class _PendingRechargeSectionState extends State<PendingRechargeSection> {
  late final RazorpayWalletVerificationService _service =
      widget.service ?? RazorpayWalletVerificationService.instance;
  List<RechargeHistoryItem> _items = const [];
  int? _userId;

  @override
  void initState() {
    super.initState();
    _service.changes.addListener(_reload);
    unawaited(_reload());
    if (widget.reconcileOnOpen) {
      unawaited(_service.recoverPending().then((_) {}, onError: (_) {}));
    }
  }

  @override
  void dispose() {
    _service.changes.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final userId = await (widget.currentUserId ??
        () async =>
            (await LocalSharePreferences.localSharePreferences.getUser())
                ?.id)();
    final items = userId == null
        ? const <RechargeHistoryItem>[]
        : await _service.historyFor(userId);
    if (mounted) {
      setState(() {
        _userId = userId;
        _items = items;
      });
    }
  }

  /// Credited attempts are hidden once the backend history has the entry
  /// (or when the backend gave no link: its history is the record).
  List<RechargeHistoryItem> get _visible => [
        for (final item in _items)
          if (item.status != RechargeUiStatus.successful ||
              (item.record.walletHistoryId != null &&
                  !widget.backendHistoryIds
                      .contains(item.record.walletHistoryId)))
            item,
      ];

  Future<void> _check(RechargeHistoryItem item) async {
    final userId = _userId;
    final PaymentResult result;
    try {
      result = await _service.checkRechargeStatus(item.localId);
    } finally {
      unawaited(_reload());
    }
    if (!mounted || userId != _userId) return;
    if (result.success) widget.onCredited?.call();
    await showPaymentStatusDialog(
      context,
      result: result.toMap(),
      checkStatus: _service.checkRechargeStatus,
      onCredited: widget.onCredited,
      userInitiated: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    if (visible.isEmpty) return const SizedBox.shrink();
    return Column(
      key: const ValueKey('pending-recharge-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in visible) ...[
          _RechargeTile(
            item: item,
            onCheck: () => _check(item),
            onDismiss: () => _service.cancelAttempt(item.localId,
                reason: 'dismissed_not_started'),
            onSupport: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const HelpSupportPage()),
            ),
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }
}

class _RechargeTile extends StatelessWidget {
  const _RechargeTile({
    required this.item,
    required this.onCheck,
    required this.onDismiss,
    required this.onSupport,
  });

  final RechargeHistoryItem item;
  final VoidCallback onCheck;
  final VoidCallback onDismiss;
  final VoidCallback onSupport;

  static String _amount(double value) => value == value.roundToDouble()
      ? value.toStringAsFixed(2)
      : value.toStringAsFixed(2);

  @override
  Widget build(BuildContext context) {
    final lang = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final amber = Colors.orange.shade700;
    final (String label, Color color) = switch (item.status) {
      RechargeUiStatus.pending => (lang.rechargeStatusPending, amber),
      RechargeUiStatus.processing => (lang.rechargeStatusProcessing, amber),
      RechargeUiStatus.interrupted => (lang.rechargeStatusInterrupted, amber),
      RechargeUiStatus.confirmationPending => (
          lang.rechargeStatusConfirmationPending,
          amber
        ),
      RechargeUiStatus.successful => (
          lang.rechargeStatusSuccessful,
          Colors.green.shade600
        ),
      RechargeUiStatus.unsuccessful => (
          lang.rechargeStatusUnsuccessful,
          scheme.error
        ),
      RechargeUiStatus.cancelled => (
          lang.rechargeStatusCancelled,
          Colors.grey.shade600
        ),
      RechargeUiStatus.underReview => (lang.rechargeStatusUnderReview, amber),
      RechargeUiStatus.refunded => (
          lang.rechargeStatusRefunded,
          Colors.blueGrey.shade500
        ),
    };
    final record = item.record;
    final description = !record.hasOrder && !record.isClosed
        ? lang.rechargeNotStarted
        : item.needsSupport
            ? lang.walletPendingNeedsSupport
            : (item.status == RechargeUiStatus.pending ||
                    item.status == RechargeUiStatus.processing ||
                    item.status == RechargeUiStatus.interrupted ||
                    item.status == RechargeUiStatus.confirmationPending)
                ? lang.rechargeAwaitingConfirmation
                : null;
    final format = DateFormat('dd MMM yyyy, hh:mm a');
    final when = format.format(record.createdAt.toLocal());
    final checked = record.lastCheckedAt == null
        ? null
        : lang.rechargeLastChecked(
            format.format(record.lastCheckedAt!.toLocal()));
    final muted = scheme.onSurface.withValues(alpha: 0.7);
    final showSupport =
        item.status == RechargeUiStatus.underReview || item.needsSupport;

    return Container(
      key: ValueKey('pending-recharge-${item.localId}'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.account_balance_wallet_outlined,
                  color: color, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  lang.rechargeHistoryTitle,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              Text(
                lang.walletPendingAmount(_amount(item.amountRupees)),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(when,
                    style: theme.textTheme.bodySmall?.copyWith(color: muted)),
              ),
              Container(
                key: ValueKey('pending-recharge-status-${item.localId}'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          if (description != null) ...[
            const SizedBox(height: 4),
            Text(description,
                style: theme.textTheme.bodySmall?.copyWith(color: muted)),
          ],
          SelectableText(
            lang.payStatusReference(item.reference),
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
          if (checked != null)
            Text(checked,
                style: theme.textTheme.bodySmall?.copyWith(color: muted)),
          if (item.canCheckStatus || showSupport || item.canDismiss) ...[
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 4,
                children: [
                  if (item.canDismiss)
                    TextButton(
                      key: ValueKey('pending-recharge-dismiss-${item.localId}'),
                      onPressed: item.busy ? null : onDismiss,
                      child: Text(lang.rechargeDismiss),
                    ),
                  if (showSupport)
                    TextButton(
                      onPressed: item.busy ? null : onSupport,
                      child: Text(lang.payStatusContactSupport),
                    ),
                  if (item.canCheckStatus)
                    FilledButton(
                      key: ValueKey('pending-recharge-check-${item.localId}'),
                      style: FilledButton.styleFrom(
                        backgroundColor: scheme.primary,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: item.busy ? null : onCheck,
                      child: item.busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(lang.payStatusCheckButton),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

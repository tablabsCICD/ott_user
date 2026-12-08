import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:ott/app/core/services/AppleIapService.dart';
import 'package:ott/app/core/services/apple_iap_pending_store.dart';
import 'package:ott/app/pages/help%20support%20page/HelpSupportPage.dart';
import 'package:ott/app/pages/wallet%20page/AppleWalletRechargeScreen.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';

/// iOS: local Apple wallet recharge attempts shown at the top of the wallet
/// transaction history, from Buy until resolved (same layout and states as
/// the Android/web pending recharge history). They are never shown as
/// credited money: a credited attempt is hidden once the backend wallet
/// history shows its entry.
class AppleRechargeHistorySection extends StatelessWidget {
  const AppleRechargeHistorySection({
    super.key,
    this.backendHistoryIds = const {},
  });

  /// IDs of the backend wallet history entries currently shown.
  final Set<String> backendHistoryIds;

  bool _visible(AppleRechargeHistoryItem item) {
    if (item.status != AppleRechargeUiStatus.successful) return true;
    final historyId = item.attempt.walletHistoryId;
    return historyId != null && !backendHistoryIds.contains('$historyId');
  }

  Future<void> _check(BuildContext context, AppleRechargeHistoryItem item) async {
    final service = context.read<AppleIapService>();
    final wallet = context.read<WalletProvider>();
    final message = await service.checkAttempt(item.localId);
    if (message == null || !context.mounted) return;
    final credited = message.type == AppleIapDialogType.success ||
        message.type == AppleIapDialogType.restored;
    if (credited) unawaited(wallet.onPaymentVerified());
    await showAppleIapMessage(
      context,
      service: service,
      message: message,
      onCredited: () => unawaited(wallet.onPaymentVerified()),
      userInitiated: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = context
        .watch<AppleIapService>()
        .rechargeHistory
        .where(_visible)
        .toList();
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      key: const ValueKey('apple-recharge-history'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in items) ...[
          AppleRechargeTile(
            item: item,
            onCheck: () => _check(context, item),
            onDismiss: () => context
                .read<AppleIapService>()
                .dismissAttempt(item.localId),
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

class AppleRechargeTile extends StatelessWidget {
  const AppleRechargeTile({
    super.key,
    required this.item,
    required this.onCheck,
    required this.onDismiss,
    required this.onSupport,
  });

  final AppleRechargeHistoryItem item;
  final VoidCallback onCheck;
  final VoidCallback onDismiss;
  final VoidCallback onSupport;

  @override
  Widget build(BuildContext context) {
    final lang = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final amber = Colors.orange.shade700;
    final attempt = item.attempt;
    final (String label, Color color) = switch (item.status) {
      AppleRechargeUiStatus.pending => (lang.rechargeStatusPending, amber),
      AppleRechargeUiStatus.processing => (
          lang.rechargeStatusProcessing,
          amber
        ),
      AppleRechargeUiStatus.interrupted => (
          lang.rechargeStatusInterrupted,
          amber
        ),
      AppleRechargeUiStatus.confirmationPending => (
          lang.rechargeStatusConfirmationPending,
          amber
        ),
      AppleRechargeUiStatus.successful => (
          lang.rechargeStatusSuccessful,
          Colors.green.shade600
        ),
      AppleRechargeUiStatus.unsuccessful => (
          lang.rechargeStatusUnsuccessful,
          scheme.error
        ),
      AppleRechargeUiStatus.cancelled => (
          lang.rechargeStatusCancelled,
          Colors.grey.shade600
        ),
      AppleRechargeUiStatus.underReview => (
          lang.rechargeStatusUnderReview,
          amber
        ),
      AppleRechargeUiStatus.refunded => (
          lang.rechargeStatusRefunded,
          Colors.blueGrey.shade500
        ),
    };
    final description = attempt.stage == AppleRechargeStage.notStarted
        ? lang.rechargeNotStarted
        : item.needsSupport
            ? lang.walletPendingNeedsSupport
            : (item.status == AppleRechargeUiStatus.pending ||
                    item.status == AppleRechargeUiStatus.processing ||
                    item.status == AppleRechargeUiStatus.interrupted ||
                    item.status == AppleRechargeUiStatus.confirmationPending)
                ? lang.rechargeAwaitingConfirmation
                : null;
    final format = DateFormat('dd MMM yyyy, hh:mm a');
    final when = format.format(attempt.createdAt.toLocal());
    final checked = attempt.lastCheckedAt == null
        ? null
        : lang.rechargeLastChecked(
            format.format(attempt.lastCheckedAt!.toLocal()));
    final muted = scheme.onSurface.withValues(alpha: 0.7);
    final showSupport =
        item.status == AppleRechargeUiStatus.underReview || item.needsSupport;

    return Container(
      key: ValueKey('apple-recharge-${item.localId}'),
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
                lang.walletPendingAmount(
                    attempt.walletAmount.toStringAsFixed(2)),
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
                key: ValueKey('apple-recharge-status-${item.localId}'),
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
          const SizedBox(height: 4),
          Text(lang.rechargeMethodApple,
              style: theme.textTheme.bodySmall?.copyWith(color: muted)),
          if (description != null)
            Text(description,
                style: theme.textTheme.bodySmall?.copyWith(color: muted)),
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
                      key: ValueKey('apple-recharge-dismiss-${item.localId}'),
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
                      key: ValueKey('apple-recharge-check-${item.localId}'),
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

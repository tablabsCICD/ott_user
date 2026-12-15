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

/// iOS wallet: local Apple IAP recharge attempts, with the same layout and
/// states as the Android/web wallet (Active Payments, Previous Attempts,
/// confirmed credits not yet in the backend history). They are never shown
/// as credited money: the backend wallet history is the record of credits.

/// Still being resolved (counted on the In Progress tab).
const activeAppleRechargeStatuses = {
  AppleRechargeUiStatus.pending,
  AppleRechargeUiStatus.processing,
  AppleRechargeUiStatus.interrupted,
  AppleRechargeUiStatus.confirmationPending,
  AppleRechargeUiStatus.underReview,
};

/// Final attempts without a wallet credit (Previous Attempts).
const previousAppleRechargeStatuses = {
  AppleRechargeUiStatus.cancelled,
  AppleRechargeUiStatus.unsuccessful,
  AppleRechargeUiStatus.refunded,
};

extension AppleRechargeHistoryLists on AppleIapService {
  List<AppleRechargeHistoryItem> get activeRecharges => [
        for (final item in rechargeHistory)
          if (activeAppleRechargeStatuses.contains(item.status)) item,
      ];

  List<AppleRechargeHistoryItem> get previousRecharges => [
        for (final item in rechargeHistory)
          if (previousAppleRechargeStatuses.contains(item.status)) item,
      ];

  /// Shown on the In Progress tab.
  int get activeRechargeCount => activeRecharges.length;

  /// Backend-confirmed credits that the loaded backend history does not
  /// show (yet). Linked only by the backend's wallet history ID, never by
  /// amount or date; without an ID, only while the history is not loaded.
  List<AppleRechargeHistoryItem> confirmedNotInHistory({
    required Set<String> backendHistoryIds,
    required bool historyLoaded,
  }) =>
      [
        for (final item in rechargeHistory)
          if (item.status == AppleRechargeUiStatus.successful &&
              (item.attempt.walletHistoryId != null
                  ? !backendHistoryIds
                      .contains('${item.attempt.walletHistoryId}')
                  : !historyLoaded))
            item,
      ];
}

/// "Check Payment Status" for one attempt: only that attempt is checked,
/// and a new purchase is never started.
Future<void> checkAppleRecharge(
  BuildContext context,
  AppleRechargeHistoryItem item,
) async {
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

Widget _appleTile(BuildContext context, AppleRechargeHistoryItem item) =>
    AppleRechargeTile(
      item: item,
      onCheck: () => checkAppleRecharge(context, item),
      onDismiss: () =>
          context.read<AppleIapService>().dismissAttempt(item.localId),
      onSupport: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const HelpSupportPage()),
      ),
    );

/// The wallet's In Progress tab: Active Payments (with Check Payment
/// Status) and Previous Attempts (cancelled / failed / refunded).
class AppleInProgressSection extends StatelessWidget {
  const AppleInProgressSection({super.key});

  @override
  Widget build(BuildContext context) {
    final lang = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final service = context.watch<AppleIapService>();
    final active = service.activeRecharges;
    final previous = service.previousRecharges;
    final heading = theme.textTheme.titleSmall?.copyWith(
      fontWeight: FontWeight.w700,
      color: theme.colorScheme.onSurface,
    );
    return Column(
      key: const ValueKey('apple-in-progress-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(lang.walletActivePayments, style: heading),
        ),
        const SizedBox(height: 10),
        if (active.isEmpty)
          Padding(
            key: const ValueKey('apple-in-progress-empty'),
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Center(
              child: Text(
                lang.walletNoPendingPayments,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                ),
              ),
            ),
          )
        else
          for (final item in active) ...[
            _appleTile(context, item),
            const SizedBox(height: 10),
          ],
        if (previous.isNotEmpty) ...[
          const SizedBox(height: 14),
          Semantics(
            header: true,
            child: Text(
              lang.walletPreviousAttempts,
              key: const ValueKey('apple-previous-attempts'),
              style: heading,
            ),
          ),
          const SizedBox(height: 10),
          for (final item in previous) ...[
            _appleTile(context, item),
            const SizedBox(height: 10),
          ],
        ],
      ],
    );
  }
}

/// Backend-confirmed Apple credits not (yet) in the loaded backend history:
/// shown at the top of Completed Transactions so a confirmed credit is
/// never lost when the history API fails.
class AppleConfirmedRechargeList extends StatelessWidget {
  const AppleConfirmedRechargeList({super.key, required this.items});

  final List<AppleRechargeHistoryItem> items;

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const ValueKey('apple-confirmed-recharges'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in items) ...[
          _appleTile(context, item),
          const SizedBox(height: 10),
        ],
      ],
    );
  }
}

/// The standalone Apple recharge screen (opened from a purchase page): this
/// account's payments still being resolved, so the customer does not pay
/// twice.
class AppleRechargeHistorySection extends StatelessWidget {
  const AppleRechargeHistorySection({super.key});

  @override
  Widget build(BuildContext context) {
    final items = context.watch<AppleIapService>().activeRecharges;
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      key: const ValueKey('apple-recharge-history'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in items) ...[
          _appleTile(context, item),
          const SizedBox(height: 10),
        ],
      ],
    );
  }
}

/// Customer-facing label and colour for a recharge status (same mapping as
/// the Android/web wallet).
(String, Color) appleRechargeStatusStyle(
  AppleRechargeUiStatus status,
  AppLocalizations lang,
  ColorScheme scheme,
) {
  final amber = Colors.amber.shade800;
  final orange = Colors.orange.shade800;
  return switch (status) {
    AppleRechargeUiStatus.pending => (lang.rechargeStatusPending, amber),
    AppleRechargeUiStatus.processing ||
    AppleRechargeUiStatus.confirmationPending =>
      (lang.rechargeStatusProcessing, amber),
    AppleRechargeUiStatus.interrupted => (
        lang.rechargeStatusInterrupted,
        orange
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
        Colors.blue.shade600
      ),
    AppleRechargeUiStatus.refunded => (
        lang.rechargeStatusRefunded,
        Colors.blueGrey.shade400
      ),
  };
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
    final attempt = item.attempt;
    final (label, color) = appleRechargeStatusStyle(item.status, lang, scheme);
    final isActive = activeAppleRechargeStatuses.contains(item.status);
    final description = attempt.stage == AppleRechargeStage.notStarted
        ? lang.rechargeNotStarted
        : attempt.reason == 'apple_account_verification'
            ? lang.rechargeDescAppleAccount
            : (attempt.stage == AppleRechargeStage.purchasing ||
                        attempt.stage == AppleRechargeStage.deferred) &&
                    item.status == AppleRechargeUiStatus.pending
                ? lang.rechargeAwaitingApple
                : item.needsSupport && isActive
            ? lang.walletPendingNeedsSupport
            : switch (item.status) {
                AppleRechargeUiStatus.pending ||
                AppleRechargeUiStatus.processing ||
                AppleRechargeUiStatus.interrupted ||
                AppleRechargeUiStatus.confirmationPending =>
                  lang.rechargeAwaitingConfirmation,
                AppleRechargeUiStatus.underReview =>
                  lang.rechargeDescUnderReview,
                AppleRechargeUiStatus.cancelled => lang.rechargeDescCancelled,
                AppleRechargeUiStatus.unsuccessful => lang.rechargeDescFailed,
                AppleRechargeUiStatus.refunded => lang.rechargeDescRefunded,
                AppleRechargeUiStatus.successful => null,
              };
    final format = DateFormat('dd MMM yyyy, hh:mm a');
    final when = format.format(attempt.createdAt.toLocal());
    final checked = attempt.lastCheckedAt == null
        ? null
        : lang.rechargeLastChecked(
            format.format(attempt.lastCheckedAt!.toLocal()));
    final muted = scheme.onSurface.withValues(alpha: 0.7);
    final small = theme.textTheme.bodySmall?.copyWith(color: muted);
    final showSupport = isActive &&
        (item.status == AppleRechargeUiStatus.underReview ||
            item.needsSupport);
    // Final attempts get no check, no dismiss and no busy indicator.
    final canCheck = isActive && item.canCheckStatus;
    final canDismiss = isActive && item.canDismiss;
    // Only what the backend credited; otherwise the pack bought.
    final amount = item.status == AppleRechargeUiStatus.successful &&
            attempt.creditedAmount != null
        ? attempt.creditedAmount!
        : attempt.walletAmount.toDouble();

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
                lang.walletPendingAmount(amount.toStringAsFixed(2)),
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
              Expanded(child: Text(when, style: small)),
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
          if (description != null) ...[
            const SizedBox(height: 4),
            Text(description, style: small),
          ],
          const SizedBox(height: 4),
          Text(lang.rechargeMethodApple, style: small),
          SelectableText(lang.payStatusReference(item.reference), style: small),
          if (checked != null) Text(checked, style: small),
          if (canCheck || showSupport || canDismiss) ...[
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 4,
                children: [
                  if (canDismiss)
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
                  if (canCheck)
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

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/app/pages/help%20support%20page/HelpSupportPage.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'package:ott/l10n/app_localizations.dart';

/// Statuses of a recharge that is still being resolved (Active Payments,
/// counted on the Pending tab).
const activeRechargeStatuses = {
  RechargeUiStatus.pending,
  RechargeUiStatus.processing,
  RechargeUiStatus.interrupted,
  RechargeUiStatus.confirmationPending,
  RechargeUiStatus.underReview,
};

/// Final attempt statuses without a wallet credit (Previous Attempts).
const previousAttemptStatuses = {
  RechargeUiStatus.cancelled,
  RechargeUiStatus.unsuccessful,
  RechargeUiStatus.refunded,
};

/// The signed-in user's local recharge attempts from the existing
/// persistent store ([RazorpayWalletVerificationService]); reloads whenever
/// the store changes (recovery, checks, callbacks). It never changes a
/// record and never touches the wallet balance.
class PendingRechargeController extends ChangeNotifier {
  PendingRechargeController({
    RazorpayWalletVerificationService? service,
    Future<int?> Function()? currentUserId,
  })  : service = service ?? RazorpayWalletVerificationService.instance,
        _currentUserId = currentUserId ??
            (() async =>
                (await LocalSharePreferences.localSharePreferences.getUser())
                    ?.id) {
    this.service.changes.addListener(_onChanged);
    unawaited(reload());
  }

  final RazorpayWalletVerificationService service;
  final Future<int?> Function() _currentUserId;

  List<RechargeHistoryItem> _items = const [];
  bool _loaded = false;
  bool _disposed = false;
  int? _userId;
  int _seq = 0;

  /// The local store has been read at least once.
  bool get loaded => _loaded;
  int? get userId => _userId;

  /// Newest first; only the signed-in user's attempts.
  List<RechargeHistoryItem> get items => _items;

  List<RechargeHistoryItem> get active => [
        for (final i in _items)
          if (activeRechargeStatuses.contains(i.status)) i,
      ];

  List<RechargeHistoryItem> get previous => [
        for (final i in _items)
          if (previousAttemptStatuses.contains(i.status)) i,
      ];

  /// Shown on the Pending tab: active unresolved attempts only.
  int get activeCount => active.length;

  /// Backend-confirmed credits that the backend wallet history does not
  /// show yet (it failed to load, or has not caught up). Linked only by the
  /// backend's wallet history ID, never by amount or date.
  List<RechargeHistoryItem> confirmedNotInHistory({
    required Set<String> backendHistoryIds,
    required bool historyLoaded,
  }) =>
      [
        for (final i in _items)
          if (i.status == RechargeUiStatus.successful &&
              (i.record.walletHistoryId != null
                  ? !backendHistoryIds.contains(i.record.walletHistoryId)
                  : !historyLoaded))
            i,
      ];

  void _onChanged() => unawaited(reload());

  Future<void> reload() async {
    final seq = ++_seq;
    final userId = await _currentUserId();
    final items = userId == null
        ? const <RechargeHistoryItem>[]
        : await service.historyFor(userId);
    if (_disposed || seq != _seq) return;
    _userId = userId;
    _items = items;
    _loaded = true;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    service.changes.removeListener(_onChanged);
    super.dispose();
  }
}

/// The Pending Transactions tab: Active Payments (still being resolved,
/// with Check Payment Status) and Previous Attempts (cancelled / failed /
/// refunded). Local attempts are never shown as credited money; credits
/// live in the backend history (Completed Transactions).
class PendingRechargeSection extends StatefulWidget {
  const PendingRechargeSection({
    super.key,
    this.controller,
    this.service,
    this.currentUserId,
    this.onCredited,
    this.backendHistoryIds = const {},
    this.reconcileOnOpen = true,
  });

  /// Shared with the wallet page (tab count); created here when null.
  final PendingRechargeController? controller;

  /// Used only when [controller] is null.
  final RazorpayWalletVerificationService? service;
  final Future<int?> Function()? currentUserId;

  /// Refresh wallet balance and history after a confirmed credit.
  final VoidCallback? onCredited;

  /// Kept for compatibility; credited attempts are never listed here.
  final Set<String> backendHistoryIds;

  /// Run one silent reconciliation pass when the wallet opens.
  final bool reconcileOnOpen;

  @override
  State<PendingRechargeSection> createState() => _PendingRechargeSectionState();
}

class _PendingRechargeSectionState extends State<PendingRechargeSection> {
  late final PendingRechargeController _controller = widget.controller ??
      PendingRechargeController(
        service: widget.service,
        currentUserId: widget.currentUserId,
      );

  @override
  void initState() {
    super.initState();
    _controller.addListener(_rebuild);
    if (widget.reconcileOnOpen) {
      unawaited(_controller.service
          .recoverPending()
          .then((_) {}, onError: (_) {}));
    }
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_rebuild);
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  Future<void> _check(RechargeHistoryItem item) async {
    final userId = _controller.userId;
    final service = _controller.service;
    final PaymentResult result;
    try {
      result = await service.checkRechargeStatus(item.localId);
    } finally {
      unawaited(_controller.reload());
    }
    if (!mounted || userId != _controller.userId) return;
    if (result.success) widget.onCredited?.call();
    await showPaymentStatusDialog(
      context,
      result: result.toMap(),
      checkStatus: service.checkRechargeStatus,
      onCredited: widget.onCredited,
      userInitiated: true,
    );
  }

  Widget _tile(RechargeHistoryItem item) => _RechargeTile(
        item: item,
        onCheck: () => _check(item),
        onDismiss: () => _controller.service
            .cancelAttempt(item.localId, reason: 'dismissed_not_started'),
        onSupport: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const HelpSupportPage()),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final lang = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    if (!_controller.loaded) {
      return const Padding(
        key: ValueKey('pending-recharge-loading'),
        padding: EdgeInsets.symmetric(vertical: 32),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final active = _controller.active;
    final previous = _controller.previous;
    final heading = theme.textTheme.titleSmall?.copyWith(
      fontWeight: FontWeight.w700,
      color: theme.colorScheme.onSurface,
    );
    return Column(
      key: const ValueKey('pending-recharge-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(lang.walletActivePayments, style: heading),
        ),
        const SizedBox(height: 10),
        if (active.isEmpty)
          Padding(
            key: const ValueKey('pending-recharge-empty'),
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
            _tile(item),
            const SizedBox(height: 10),
          ],
        if (previous.isNotEmpty) ...[
          const SizedBox(height: 14),
          Semantics(
            header: true,
            child: Text(
              lang.walletPreviousAttempts,
              key: const ValueKey('pending-recharge-previous'),
              style: heading,
            ),
          ),
          const SizedBox(height: 10),
          for (final item in previous) ...[
            _tile(item),
            const SizedBox(height: 10),
          ],
        ],
      ],
    );
  }
}

/// Backend-confirmed credits not (yet) in the loaded backend history; shown
/// at the top of Completed Transactions so a confirmed credit is never lost
/// when the history API fails.
class ConfirmedRechargeList extends StatelessWidget {
  const ConfirmedRechargeList({super.key, required this.items});

  final List<RechargeHistoryItem> items;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in items) ...[
          _RechargeTile(
            item: item,
            onCheck: () {},
            onDismiss: () {},
            onSupport: () {},
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }
}

/// Customer-facing label and colour for a recharge status (one mapping
/// for the whole wallet page).
(String, Color) rechargeStatusStyle(
  RechargeUiStatus status,
  AppLocalizations lang,
  ColorScheme scheme,
) {
  final amber = Colors.amber.shade800;
  final orange = Colors.orange.shade800;
  return switch (status) {
    RechargeUiStatus.pending => (lang.rechargeStatusPending, amber),
    RechargeUiStatus.processing ||
    RechargeUiStatus.confirmationPending =>
      (lang.rechargeStatusProcessing, amber),
    RechargeUiStatus.interrupted => (lang.rechargeStatusInterrupted, orange),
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
    RechargeUiStatus.underReview => (
        lang.rechargeStatusUnderReview,
        Colors.blue.shade600
      ),
    RechargeUiStatus.refunded => (
        lang.rechargeStatusRefunded,
        Colors.blueGrey.shade400
      ),
  };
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

  @override
  Widget build(BuildContext context) {
    final lang = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (label, color) = rechargeStatusStyle(item.status, lang, scheme);
    final record = item.record;
    final isActive = activeRechargeStatuses.contains(item.status);
    final description = !record.hasOrder && !record.isClosed
        ? lang.rechargeNotStarted
        : item.needsSupport
            ? lang.walletPendingNeedsSupport
            : switch (item.status) {
                RechargeUiStatus.pending ||
                RechargeUiStatus.processing ||
                RechargeUiStatus.interrupted ||
                RechargeUiStatus.confirmationPending =>
                  lang.rechargeAwaitingConfirmation,
                RechargeUiStatus.underReview => lang.rechargeDescUnderReview,
                RechargeUiStatus.cancelled => lang.rechargeDescCancelled,
                RechargeUiStatus.unsuccessful => lang.rechargeDescFailed,
                RechargeUiStatus.refunded => lang.rechargeDescRefunded,
                RechargeUiStatus.successful => null,
              };
    final format = DateFormat('dd MMM yyyy, hh:mm a');
    final when = format.format(record.createdAt.toLocal());
    final checked = record.lastCheckedAt == null
        ? null
        : lang.rechargeLastChecked(
            format.format(record.lastCheckedAt!.toLocal()));
    final muted = scheme.onSurface.withValues(alpha: 0.7);
    final small = theme.textTheme.bodySmall?.copyWith(color: muted);
    final showSupport = isActive &&
        (item.status == RechargeUiStatus.underReview || item.needsSupport);
    // Terminal attempts get no check and no busy indicator.
    final canCheck = isActive && item.canCheckStatus;
    final canDismiss = isActive && item.canDismiss;
    final amount = item.status == RechargeUiStatus.successful &&
            record.creditedAmount != null
        ? record.creditedAmount!
        : item.amountRupees;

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
            Text(description, style: small),
          ],
          const SizedBox(height: 4),
          Text(lang.rechargeGatewayRazorpay, style: small),
          SelectableText(lang.payStatusReference(record.localId), style: small),
          if (record.hasOrder)
            SelectableText(lang.rechargeOrderReference(record.orderId),
                style: small),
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
                      key: ValueKey('pending-recharge-dismiss-${item.localId}'),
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
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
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

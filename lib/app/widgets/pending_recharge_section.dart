import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/app/pages/help%20support%20page/HelpSupportPage.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'package:ott/l10n/app_localizations.dart';

/// Wallet page: the signed-in user's recharges that are paid (or possibly
/// paid) but not yet confirmed as credited. Never shown as completed
/// credits; an item disappears once the backend confirms it.
class PendingRechargeSection extends StatefulWidget {
  const PendingRechargeSection({
    super.key,
    this.service,
    this.currentUserId,
    this.onCredited,
  });

  /// Defaults to [RazorpayWalletVerificationService.instance].
  final RazorpayWalletVerificationService? service;

  /// Defaults to the signed-in user from local storage.
  final Future<int?> Function()? currentUserId;

  /// Refresh wallet balance and history after a confirmed credit.
  final VoidCallback? onCredited;

  @override
  State<PendingRechargeSection> createState() => _PendingRechargeSectionState();
}

class _PendingRechargeSectionState extends State<PendingRechargeSection> {
  late final RazorpayWalletVerificationService _service =
      widget.service ?? RazorpayWalletVerificationService.instance;
  List<PendingRechargeView> _items = const [];
  final Set<String> _checking = {};

  @override
  void initState() {
    super.initState();
    _service.changes.addListener(_reload);
    unawaited(_reload());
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
        ? const <PendingRechargeView>[]
        : await _service.pendingFor(userId);
    if (mounted) setState(() => _items = items);
  }

  Future<void> _check(PendingRechargeView item) async {
    if (_checking.contains(item.orderId)) return;
    setState(() => _checking.add(item.orderId));
    final PaymentResult result;
    try {
      result = await _service.checkRechargeStatus(item.orderId);
    } finally {
      if (mounted) setState(() => _checking.remove(item.orderId));
      unawaited(_reload());
    }
    if (!mounted) return;
    if (result.success) widget.onCredited?.call();
    await showPaymentStatusDialog(
      context,
      result: result.toMap(),
      checkStatus: _service.checkRechargeStatus,
      onCredited: widget.onCredited,
    );
    unawaited(_reload());
  }

  static String _amount(double value) => value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(2);

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty) return const SizedBox.shrink();
    final lang = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;

    return Column(
      key: const ValueKey('pending-recharge-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          lang.walletPendingSectionTitle,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.bold,
            color: onSurface,
          ),
        ),
        const SizedBox(height: 10),
        for (final item in _items) ...[
          _PendingRechargeCard(
            item: item,
            amount: lang.walletPendingAmount(_amount(item.amountRupees)),
            checking: _checking.contains(item.orderId),
            onCheck: () => _check(item),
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

class _PendingRechargeCard extends StatelessWidget {
  const _PendingRechargeCard({
    required this.item,
    required this.amount,
    required this.checking,
    required this.onCheck,
    required this.onSupport,
  });

  final PendingRechargeView item;
  final String amount;
  final bool checking;
  final VoidCallback onCheck;
  final VoidCallback onSupport;

  @override
  Widget build(BuildContext context) {
    final lang = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (String label, Color color) = switch (item.display) {
      PendingRechargeDisplay.confirming => (
          lang.walletPendingConfirming,
          Colors.orange.shade700,
        ),
      PendingRechargeDisplay.underReview => (
          lang.walletPendingUnderReview,
          Colors.orange.shade800,
        ),
      PendingRechargeDisplay.needsSupport => (
          lang.walletPendingNeedsSupport,
          scheme.error,
        ),
    };
    final when =
        DateFormat('dd MMM yyyy, hh:mm a').format(item.createdAt.toLocal());

    return Container(
      key: ValueKey('pending-recharge-${item.orderId}'),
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
              Icon(Icons.schedule_rounded, color: color, size: 20),
              const SizedBox(width: 8),
              Text(
                amount,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  textAlign: TextAlign.end,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            when,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurface.withValues(alpha: 0.7),
            ),
          ),
          SelectableText(
            lang.payStatusReference(item.reference),
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurface.withValues(alpha: 0.7),
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 4,
              children: [
                if (item.display != PendingRechargeDisplay.confirming)
                  TextButton(
                    onPressed: checking ? null : onSupport,
                    child: Text(lang.payStatusContactSupport),
                  ),
                FilledButton(
                  key: ValueKey('pending-recharge-check-${item.orderId}'),
                  style: FilledButton.styleFrom(
                    backgroundColor: scheme.primary,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: checking ? null : onCheck,
                  child: checking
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
      ),
    );
  }
}

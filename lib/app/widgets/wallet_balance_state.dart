import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/app/widgets/api_error_view.dart';
import 'package:ott/l10n/app_localizations.dart';

/// The wallet balance figure: a loader until the first balance answer, the
/// real error with Try Again if it failed, never ₹0 for an unknown balance.
/// Used on coloured header cards (white text).
class WalletBalanceAmount extends StatelessWidget {
  const WalletBalanceAmount({super.key, required this.provider});

  final WalletProvider provider;

  static const amountStyle = TextStyle(
    color: Colors.white,
    fontSize: 36,
    fontWeight: FontWeight.bold,
  );

  @override
  Widget build(BuildContext context) {
    final lang = AppLocalizations.of(context)!;
    if (provider.balanceLoaded) {
      return Text(
        "₹ ${provider.walletBalance.toStringAsFixed(2)}",
        style: amountStyle,
      );
    }
    final failure = provider.balanceError;
    if (failure == null) {
      return const SizedBox(
        height: 44,
        child: Center(
          child: SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              color: Colors.white,
            ),
          ),
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('₹ --', style: amountStyle),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            failure.message(lang),
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ),
        TextButton(
          key: const ValueKey('wallet-balance-retry'),
          style: TextButton.styleFrom(foregroundColor: Colors.white),
          onPressed: () => unawaited(provider.retryBalance()),
          child: Text(lang.apiErrTryAgain),
        ),
      ],
    );
  }
}

/// Shown instead of balance-dependent UI (wallet status, Proceed to Pay /
/// Recharge) until the balance is known: a loader, or the real error with
/// Try Again. Prevents "Insufficient balance" for a balance that failed to
/// load.
class WalletBalancePending extends StatelessWidget {
  const WalletBalancePending({super.key, required this.provider});

  final WalletProvider provider;

  @override
  Widget build(BuildContext context) {
    final failure = provider.balanceError;
    if (failure == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return Card(
      child: ApiErrorView(
        compact: true,
        failure: failure,
        onRetry: () => unawaited(provider.retryBalance()),
      ),
    );
  }
}

// ignore_for_file: file_names

import 'package:flutter/material.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:ott/app/core/services/AppleIapService.dart';
import 'package:ott/app/widgets/apple_recharge_history_section.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:provider/provider.dart';
import 'package:ott/app/widgets/filmytell_app_bar.dart';

/// The customer state for an Apple IAP message, or null for messages shown
/// as a plain dialog (Ask to Buy pending, products unavailable, purchase not
/// started, nothing to check).
PaymentStatusUpdate? appleIapStatusUpdate(AppleIapUserMessage message) {
  final kind = switch (message.type) {
    AppleIapDialogType.success ||
    AppleIapDialogType.restored =>
      PaymentStatusKind.success,
    AppleIapDialogType.verification => PaymentStatusKind.confirming,
    // Paid, but the backend could not be asked right now (timeout / 5xx):
    // its confirmation is pending; otherwise the payment is processing.
    AppleIapDialogType.verificationPending => message.notice == 'timeout'
        ? PaymentStatusKind.confirmationPending
        : PaymentStatusKind.pending,
    // Connection / technical interruption: saved and re-checked.
    AppleIapDialogType.network => PaymentStatusKind.interrupted,
    AppleIapDialogType.requiresSupport => PaymentStatusKind.underReview,
    AppleIapDialogType.cancelled => PaymentStatusKind.cancelled,
    AppleIapDialogType.failed => PaymentStatusKind.unsuccessful,
    // Nothing was charged: why the purchase could not start.
    AppleIapDialogType.notStarted => switch (message.notice) {
        'offline_before_payment' => PaymentStatusKind.noInternet,
        'service_unavailable' => PaymentStatusKind.serviceUnavailable,
        'apple_account_verification' =>
          PaymentStatusKind.appleAccountVerification,
        _ => PaymentStatusKind.notStarted,
      },
    AppleIapDialogType.pending || AppleIapDialogType.unavailable => null,
  };
  if (kind == null) return null;
  final beforePayment = message.type == AppleIapDialogType.notStarted;
  return PaymentStatusUpdate(
    kind: kind,
    creditedAmount: message.creditedAmount,
    reference: beforePayment ? null : message.reference,
    alreadyProcessed: message.alreadyProcessed,
    // The not-started reasons are mapped to the state, not shown as notes.
    notice: beforePayment ? null : message.notice,
    // Local StoreKit testing only (never in App Store builds): say why.
    message: message.notice == 'local_storekit' ? message.message : null,
  );
}

/// Shows an Apple IAP message once: the customer status dialog for payment
/// states ("Check Recharge Status" re-checks that Apple transaction with the
/// backend; closing never drops the pending record), otherwise a plain
/// dialog.
Future<void> showAppleIapMessage(
  BuildContext context, {
  required AppleIapService service,
  required AppleIapUserMessage message,
  VoidCallback? onCredited,
  bool userInitiated = false,
}) {
  final status = appleIapStatusUpdate(message);
  if (status == null) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(message.title),
        content: Text(message.message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }
  final reference = message.reference;
  final transactionReference =
      reference != null && !reference.startsWith('apl_') ? reference : null;
  return showPaymentStatusDialog(
    context,
    status: status,
    // Automatic events for the same transaction and state are shown once; a
    // check the user asked for is always answered.
    eventKey: userInitiated || reference == null
        ? null
        : '$reference:${status.kind.name}:${message.alreadyProcessed}',
    checkStatus: reference == null
        ? null
        : () async {
            // A local attempt reference is checked as that attempt; an Apple
            // transaction ID with the backend.
            final next = transactionReference == null
                ? await service.checkAttempt(reference)
                : await service.checkTransaction(transactionReference);
            return (next == null ? null : appleIapStatusUpdate(next)) ??
                PaymentStatusUpdate(
                  kind: PaymentStatusKind.pending,
                  reference: reference,
                );
          },
    onCredited: onCredited,
  );
}

class AppleWalletRechargeScreen extends StatefulWidget {
  const AppleWalletRechargeScreen({
    super.key,
    this.showAppBar = true,
    this.popOnSuccess = true,
  });

  final bool showAppBar;
  final bool popOnSuccess;

  @override
  State<AppleWalletRechargeScreen> createState() =>
      _AppleWalletRechargeScreenState();
}

class _AppleWalletRechargeScreenState extends State<AppleWalletRechargeScreen> {
  bool _initialized = false;
  bool _isRefreshingWallet = false;
  AppleIapService? _iapService;

  @override
  void initState() {
    super.initState();
    _iapService = context.read<AppleIapService>()..attachScreen(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _initialized) return;
      _initialized = true;
      context.read<AppleIapService>().initialize();
    });
  }

  @override
  void dispose() {
    _iapService?.detachScreen(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeProvider>().getTheme;

    return Consumer2<AppleIapService, WalletProvider>(
      builder: (context, iapService, walletProvider, _) {
        _handlePendingMessage(iapService, walletProvider);

        final content = RefreshIndicator(
          onRefresh: iapService.loadProducts,
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              ResponsiveWidget.isDesktop(context) ? 200 : 16,
              widget.showAppBar ? 24 : 8,
              ResponsiveWidget.isDesktop(context) ? 200 : 16,
              24,
            ),
            shrinkWrap: !widget.showAppBar,
            physics: widget.showAppBar
                ? const AlwaysScrollableScrollPhysics()
                : const NeverScrollableScrollPhysics(),
            children: [
              if (!widget.showAppBar) ...[
                const SizedBox(height: 8),
                Text(
                  'Apple Wallet Packages',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 12),
              ],
              _buildHeader(context, theme),
              // Standalone (opened from a purchase page): this account's
              // recharges still being resolved, so the customer does not pay
              // twice. The wallet page shows them in its history instead.
              if (widget.showAppBar) ...[
                const SizedBox(height: 14),
                const AppleRechargeHistorySection(),
              ],
              const SizedBox(height: 18),
              if (iapService.isLoadingProducts)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (!iapService.isAvailable || iapService.products.isEmpty)
                _buildUnavailableState(context, iapService)
              else
                _buildPackageGrid(context, iapService),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed:
                    iapService.isBusy ? null : iapService.restorePurchases,
                icon: iapService.isRestoring
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.restore),
                label: const Text('Restore Purchases'),
              ),
            ],
          ),
        );
        final body = Stack(
          children: [
            content,
            if (iapService.isVerifying || _isRefreshingWallet)
              Positioned.fill(
                child: ColoredBox(
                  color: Colors.black26,
                  child: Center(
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircularProgressIndicator(),
                            const SizedBox(height: 12),
                            Text(
                              iapService.isVerifying
                                  ? AppLocalizations.of(context)!
                                      .payStatusConfirmingTitle
                                  : 'Refreshing wallet...',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            if (iapService.isVerifying) ...[
                              const SizedBox(height: 6),
                              ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 280),
                                child: Text(
                                  AppLocalizations.of(context)!
                                      .payStatusConfirmingMessage,
                                  textAlign: TextAlign.center,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );

        if (!widget.showAppBar) return body;

        return Scaffold(
          backgroundColor: theme.scaffoldBackgroundColor,
          appBar: FilmytellAppBar(title: 'Recharge Wallet'),
          body: body,
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context, ThemeData theme) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: theme.primaryColor.withValues(alpha: 0.28)),
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: theme.primaryColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              Icons.account_balance_wallet,
              color: theme.primaryColor,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Buy wallet credits with Apple',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Credits are added to your Filmytell wallet after Apple confirms the purchase.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: theme.canvasColor.withValues(alpha: 0.68),
                      ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPackageGrid(
    BuildContext context,
    AppleIapService iapService,
  ) {
    final isWide = ResponsiveWidget.isDesktop(context) ||
        ResponsiveWidget.isTablet(context);
    final packageById = {
      for (final package in AppleIapService.packages)
        package.productId: package,
    };
    final cards = iapService.products.map((product) {
      final package = packageById[product.id]!;
      return _AppleWalletPackageCard(
        package: package,
        product: product,
        isBusy: iapService.isBusy,
        isActive: iapService.activeProductId == package.productId,
        onBuy: (product) => iapService.buyProduct(product),
      );
    }).toList();

    if (!isWide) {
      return Column(
        children: cards
            .map(
              (card) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: card,
              ),
            )
            .toList(),
      );
    }

    return GridView.count(
      crossAxisCount: 2,
      childAspectRatio: 2.4,
      mainAxisSpacing: 14,
      crossAxisSpacing: 14,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      children: cards,
    );
  }

  Widget _buildUnavailableState(
    BuildContext context,
    AppleIapService iapService,
  ) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        children: [
          Icon(
            Icons.error_outline,
            size: 42,
            color: theme.colorScheme.error,
          ),
          const SizedBox(height: 12),
          Text(
            'Wallet packages unavailable',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            iapService.errorMessage ??
                'Please try again after a moment or contact support.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 14),
          ElevatedButton.icon(
            onPressed: iapService.loadProducts,
            icon: const Icon(Icons.refresh),
            label: const Text('Retry'),
          ),
        ],
      ),
    );
  }

  void _handlePendingMessage(
    AppleIapService iapService,
    WalletProvider walletProvider,
  ) {
    // The wallet page embeds this screen and can also push it: only the most
    // recently opened copy shows messages, so each one is shown once.
    if (!iapService.isMessageOwner(this)) return;
    final message = iapService.pendingMessage;
    if (message == null || message.type == AppleIapDialogType.verification) {
      return;
    }

    iapService.consumeMessage();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;

      final credited = message.type == AppleIapDialogType.success ||
          message.type == AppleIapDialogType.restored;
      if (credited) {
        // Backend-confirmed credit: reload balance and history (retried if
        // the reload fails; the success is never withdrawn).
        setState(() => _isRefreshingWallet = true);
        await walletProvider.onPaymentVerified();
        if (mounted) setState(() => _isRefreshingWallet = false);
      }

      if (!mounted) return;
      await showAppleIapMessage(
        context,
        service: iapService,
        message: message,
        onCredited: () => walletProvider.onPaymentVerified(),
      );

      if (!mounted) return;
      if (credited && widget.popOnSuccess) {
        Navigator.of(context).pop(true);
      }
    });
  }
}

class _AppleWalletPackageCard extends StatelessWidget {
  const _AppleWalletPackageCard({
    required this.package,
    required this.product,
    required this.isBusy,
    required this.isActive,
    required this.onBuy,
  });

  final AppleWalletPackage package;
  final ProductDetails? product;
  final bool isBusy;
  final bool isActive;
  final ValueChanged<ProductDetails> onBuy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final unavailable = product == null;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: theme.primaryColor.withValues(alpha: 0.22),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '\u20B9${package.walletAmount}',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: theme.primaryColor,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  product?.title ?? package.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (product != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    product!.price,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.canvasColor.withValues(alpha: 0.65),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 116,
            child: ElevatedButton(
              onPressed: isBusy || unavailable ? null : () => onBuy(product!),
              child: isActive
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(unavailable ? 'Unavailable' : 'Buy'),
            ),
          ),
        ],
      ),
    );
  }
}


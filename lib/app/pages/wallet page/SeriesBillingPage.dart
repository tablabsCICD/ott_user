import 'package:ott/app/widgets/wallet_balance_state.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/core/services/coupon_service.dart';
import 'package:ott/app/pages/wallet%20page/PaymentPage.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'package:ott/app/provider/series_provider.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/app/widgets/coupon_section_widget.dart';
import 'package:ott/app/widgets/purchase_confirmation_dialog.dart';
import 'package:ott/app/widgets/tv/tv_design.dart';
import 'package:ott/data/models/coupon/coupon_models.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import '../../provider/themeProvider.dart';
import '../../widgets/show_toast.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:ott/app/widgets/filmytell_app_bar.dart';

class SeriesBillingPage extends StatefulWidget {
  final int seriesId;
  final int? seasonId;
  final int? episodeId;
  final double amount;
  final bool isSeason;
  final String? seriesTitle;
  final String? itemTitle;
  final String? rentalDuration;

  const SeriesBillingPage({
    super.key,
    required this.seriesId,
    required this.amount,
    required this.isSeason,
    this.seriesTitle,
    this.itemTitle,
    this.rentalDuration,
    this.seasonId,
    this.episodeId,
  });

  @override
  State<SeriesBillingPage> createState() => _SeriesBillingPageState();
}

class _SeriesBillingPageState extends State<SeriesBillingPage> {
  CouponValidationData? _appliedCoupon;
  String? _idempotencyKey;

  /// A wallet purchase is running. Repeated Select / Enter presses (TV
  /// remote key repeat) must never start a second purchase.
  bool _purchaseInFlight = false;

  static const double _minimumRechargeAmount = 100;
  static const double _maximumRechargeAmount = 100000;

  @override
  void initState() {
    super.initState();
    _idempotencyKey = CouponService.generateIdempotencyKey();
    Future.microtask(() async {
      final wallet = Provider.of<WalletProvider>(context, listen: false);
      await wallet.getBalance();
      await wallet.getTransactionHistory();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Provider.of<ThemeProvider>(context).getTheme;
    final lang = AppLocalizations.of(context)!;
    final horizontal = ResponsiveWidget.isDesktop(context)
        ? 200.0
        : ResponsiveWidget.isTablet(context)
            ? 80.0
            : 16.0;
    final originalAmount = widget.amount;
    final effectiveAmount = _appliedCoupon != null
        ? _appliedCoupon!.finalPayableAmount
        : originalAmount;
    final totalCoins = effectiveAmount;

    if (ResponsiveWidget.isAndroidTv(context)) {
      return _buildTv(context, totalCoins);
    }

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: CustomScrollView(
        slivers: [
          // -------- Wallet Header --------
          SliverAppBar(
            toolbarHeight: FilmytellAppBarMetrics.compact,
            automaticallyImplyLeading:
                !(kIsWeb || ResponsiveWidget.isTv(context)),
            pinned: true,
            expandedHeight: 230,
            elevation: 0,
            backgroundColor: theme.scaffoldBackgroundColor,
            flexibleSpace: FlexibleSpaceBar(
              background: Center(
                child: Container(
                  width: ResponsiveWidget.isMobile(context)
                      ? double.infinity
                      : 500,
                  padding: const EdgeInsets.all(20.0),
                  decoration: BoxDecoration(
                    color: theme.primaryColor,
                    borderRadius: ResponsiveWidget.isDesktop(context)
                        ? BorderRadius.circular(60)
                        : const BorderRadius.only(
                            bottomLeft: Radius.circular(70),
                            bottomRight: Radius.circular(70),
                          ),
                  ),
                  child: Consumer<WalletProvider>(
                    builder: (_, walletProvider, __) {
                      return Column(
                        children: [
                          const Spacer(),
                          const Icon(
                            Icons.account_balance_wallet,
                            size: 80,
                            color: Colors.white38,
                          ),
                          const SizedBox(height: 10),
                          WalletBalanceAmount(provider: walletProvider),
                          Text(
                            lang.availableBalance,
                            style: const TextStyle(color: Colors.white70),
                          ),
                          const SizedBox(height: 10),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),

          // -------- Payment Card --------
          SliverPadding(
            padding: EdgeInsets.fromLTRB(horizontal, 16, horizontal, 24),
            sliver: SliverToBoxAdapter(
              child: Consumer<WalletProvider>(
                builder: (_, provider, __) {
                  final hasBalance = provider.walletBalance >= totalCoins;

                  return Card(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16)),
                    elevation: 4,
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.isSeason
                                ? lang.billingSeasonPurchase
                                : lang.billingEpisodePurchase,
                            style: const TextStyle(
                                fontSize: 22, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            lang.billingAmountRupees(
                                totalCoins.toStringAsFixed(0)),
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                              color: theme.primaryColor,
                            ),
                          ),
                          const SizedBox(height: 16),

                          /// Coupon Section
                          CouponSectionWidget(
                            purchaseKind:
                                widget.isSeason ? 'SEASON' : 'EPISODE',
                            targetId: (widget.isSeason
                                    ? widget.seasonId
                                    : widget.episodeId) ??
                                0,
                            originalPrice: originalAmount,
                            appliedCoupon: _appliedCoupon,
                            onCouponApplied: (coupon) {
                              setState(() {
                                _appliedCoupon = coupon;
                              });
                            },
                            onCouponRemoved: () {
                              setState(() {
                                _appliedCoupon = null;
                                _idempotencyKey =
                                    CouponService.generateIdempotencyKey();
                              });
                            },
                          ),
                          const SizedBox(height: 16),

                          // Wallet Status (only once the balance is known)
                          if (!provider.balanceLoaded)
                            WalletBalancePending(provider: provider)
                          else ...[
                          Card(
                            color: hasBalance
                                ? Colors.green.shade50
                                : Colors.red.shade50,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      lang.billingWalletAmount(provider
                                          .walletBalance
                                          .toStringAsFixed(2)),
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                        color: hasBalance
                                            ? Colors.green
                                            : theme.primaryColor,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 20),

                          hasBalance
                              ? ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: theme.primaryColor,
                                    minimumSize:
                                        const Size(double.infinity, 50),
                                    shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(12)),
                                  ),
                                  icon: const Icon(Icons.check,
                                      color: Colors.white),
                                  label: Text(
                                    lang.billingProceedToPay,
                                    style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold),
                                  ),
                                  onPressed: () {
                                    _showConfirmationDialog(
                                      context,
                                    );
                                  },
                                )
                              : ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: theme.primaryColor,
                                    minimumSize:
                                        const Size(double.infinity, 50),
                                    shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(12)),
                                  ),
                                  icon: const Icon(Icons.add_circle,
                                      color: Colors.white),
                                  label: Text(
                                    lang.rechargeWallet,
                                    style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold),
                                  ),
                                  onPressed: () => _showRechargeDialog(context),
                                ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showConfirmationDialog(BuildContext context) {
    final pageContext = context;
    final theme = Theme.of(context);
    showDialog(
      context: context,
      builder: (dialogContext) {
        bool isProcessing = false;

        return StatefulBuilder(
          builder: (context, setState) {
            return Consumer<SeriesProvider>(
              builder: (_, provider, __) {
                final isBusy = isProcessing || provider.isPurchasing;
                final lang = AppLocalizations.of(context)!;

                return AlertDialog(
                  backgroundColor: theme.cardColor,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                  title: Text(lang.billingConfirmPurchase),
                  content: SizedBox(
                    width: ResponsiveWidget.isTabletOrTv(dialogContext)
                        ? 460
                        : null,
                    child: Text(lang.billingConfirmPurchaseQuestion),
                  ),
                  actions: [
                    TextButton(
                      // Android TV: start on Cancel so a held OK can't
                      // confirm a purchase by accident.
                      autofocus: ResponsiveWidget.isAndroidTv(dialogContext),
                      onPressed:
                          isBusy ? null : () => Navigator.pop(dialogContext),
                      child: Text(lang.cancel),
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                          backgroundColor: theme.primaryColor),
                      onPressed: isBusy
                          ? null
                          : () async {
                              // In-flight guard: ignore repeated presses.
                              if (isProcessing || _purchaseInFlight) return;
                              isProcessing = true;
                              _purchaseInFlight = true;
                              setState(() {});

                              SeriesPurchaseResult result;
                              try {
                                if (widget.isSeason) {
                                  result = await provider.purchaseSeason(
                                    widget.seasonId!,
                                    widget.seriesId,
                                    couponCode: _appliedCoupon?.couponCode,
                                    idempotencyKey: _idempotencyKey,
                                  );
                                } else {
                                  result = await provider.purchaseEpisode(
                                    widget.episodeId!,
                                    widget.seriesId,
                                    couponCode: _appliedCoupon?.couponCode,
                                    idempotencyKey: _idempotencyKey,
                                  );
                                }
                              } finally {
                                _purchaseInFlight = false;
                              }

                              if (!mounted) return;
                              Navigator.pop(dialogContext);

                              if (result.success) {
                                final finalPaid = result.coinsDeducted ??
                                    (_appliedCoupon != null
                                        ? _appliedCoupon!.finalPayableAmount
                                        : widget.amount);
                                final discount = result.discountAmount ??
                                    _appliedCoupon?.discountAmount;
                                final code = result.couponCode ??
                                    _appliedCoupon?.couponCode;

                                await PurchaseConfirmationDialog.show(
                                  pageContext,
                                  contentTitle: widget.itemTitle ??
                                      (widget.isSeason
                                          ? lang.billingSeasonPurchase
                                          : lang.billingEpisodePurchase),
                                  originalPrice: widget.amount,
                                  finalAmountPaid: finalPaid,
                                  discountAmount: discount,
                                  couponCode: code,
                                  paymentMethod: 'Wallet',
                                  orderReference: _idempotencyKey,
                                  invoiceUrl: result.invoiceUrl,
                                  onDone: () {
                                    Navigator.pop(pageContext, true);
                                  },
                                );
                              } else {
                                final msg = result.message.isNotEmpty
                                    ? result.message
                                    : (provider.error ??
                                        lang.billingPurchaseFailedTryAgain);
                                CustomToast.show(pageContext, msg,
                                    isSuccess: false);
                              }
                            },
                      child: Text(
                        isBusy ? lang.payProcessing : lang.billingConfirmAndPay,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  void _showRechargeDialog(BuildContext context) {
    final pageContext = context;
    final theme = Theme.of(context);
    showDialog(
      context: context,
      builder: (dialogContext) {
        bool isProcessing = false;

        return StatefulBuilder(
          builder: (context, setState) {
            return Consumer<WalletProvider>(
              builder: (_, walletProvider, __) {
                final isBusy = isProcessing || walletProvider.isAddingBalance;
                final lang = AppLocalizations.of(context)!;

                return AlertDialog(
                  backgroundColor: theme.cardColor,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                  title: Text(lang.rechargeWallet),
                  content: SizedBox(
                    width: ResponsiveWidget.isTabletOrTv(dialogContext)
                        ? 460
                        : null,
                    child: TextField(
                      controller: walletProvider.amountController,
                      autofocus: ResponsiveWidget.isTabletOrTv(dialogContext),
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) =>
                          FocusScope.of(dialogContext).nextFocus(),
                      decoration: InputDecoration(
                        labelText: lang.walletEnterAmount,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed:
                          isBusy ? null : () => Navigator.pop(dialogContext),
                      child: Text(lang.cancel),
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                          backgroundColor: theme.primaryColor),
                      onPressed: isBusy
                          ? null
                          : () async {
                              final amount = double.tryParse(
                                      walletProvider.amountController.text) ??
                                  0;

                              if (amount <= 0) {
                                CustomToast.show(
                                  pageContext,
                                  lang.walletEnterValidAmount,
                                  isSuccess: false,
                                );
                                return;
                              }
                              if (amount < _minimumRechargeAmount) {
                                CustomToast.show(
                                  pageContext,
                                  lang.walletMinimumRechargeAmountRs(
                                      _minimumRechargeAmount
                                          .toStringAsFixed(0)),
                                  isSuccess: false,
                                );
                                return;
                              }
                              if (amount > _maximumRechargeAmount) {
                                CustomToast.show(
                                  pageContext,
                                  lang.walletMaximumRechargeAmountRs(
                                      _maximumRechargeAmount
                                          .toStringAsFixed(0)),
                                  isSuccess: false,
                                );
                                return;
                              }

                              setState(() => isProcessing = true);
                              Navigator.pop(dialogContext);

                              final result = await Navigator.push(
                                pageContext,
                                MaterialPageRoute(
                                  builder: (_) => PaymentPage(amount: amount),
                                ),
                              );

                              if (!mounted) return;
                              // Back before checkout opened: nothing was paid.
                              if (result == null) return;
                              if (result is Map && result['success'] == true) {
                                // Credit confirmed by the backend: reload.
                                _showWalletReflectLoader(pageContext);
                                await walletProvider
                                    .onPaymentVerified()
                                    .whenComplete(() {
                                  if (mounted) {
                                    Navigator.of(pageContext,
                                            rootNavigator: true)
                                        .pop();
                                  }
                                });
                                if (!mounted) return;
                              } else if (result is Map &&
                                  result['pendingVerification'] == true) {
                                unawaited(walletProvider.refreshWalletData());
                              }
                              if (!pageContext.mounted) return;
                              await showPaymentStatusDialog(
                                pageContext,
                                result: result,
                                checkStatus: RazorpayWalletVerificationService
                                    .instance.checkRechargeStatus,
                                onCredited: () => unawaited(
                                    walletProvider.onPaymentVerified()),
                              );
                            },
                      child: Text(
                        isBusy ? lang.payProcessing : lang.billingProceedToPay,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  void _showWalletReflectLoader(BuildContext context) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        content: Row(
          children: [
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            const SizedBox(width: 16),
            Expanded(
                child: Text(
                    AppLocalizations.of(dialogContext)!.walletUpdatingBalance)),
          ],
        ),
      ),
    );
  }

  Future<void> _handlePostPurchaseInvoice(
    BuildContext pageContext,
    SeriesPurchaseResult result,
  ) async {
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: pageContext,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final lang = AppLocalizations.of(sheetContext)!;
        final invoiceUrl = result.invoiceUrl?.trim() ?? '';
        final hasInvoiceUrl = invoiceUrl.isNotEmpty;
        final purchasedItem = widget.itemTitle ??
            (widget.isSeason
                    ? lang.billingSeasonNumber('${result.seasonId ?? ''}')
                    : lang.billingEpisodeNumber('${result.episodeId ?? ''}'))
                .trim();

        return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              20,
              20,
              20 + MediaQuery.of(sheetContext).viewInsets.bottom,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 44,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.grey.shade300,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      CircleAvatar(
                        radius: 24,
                        backgroundColor: Colors.green.shade100,
                        child: Icon(
                          Icons.check_circle,
                          color: Colors.green.shade700,
                          size: 28,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              lang.billingPurchaseSuccessful,
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              result.message,
                              style: TextStyle(
                                color: Colors.grey.shade700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: theme.cardColor,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.grey.shade300),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildInvoiceRow(
                          lang.seriesLabel,
                          widget.seriesTitle ?? lang.seriesLabel,
                        ),
                        _buildInvoiceRow(
                          lang.billingItem,
                          purchasedItem.isEmpty
                              ? (widget.isSeason
                                  ? lang.billingSeasonPurchase
                                  : lang.billingEpisodePurchase)
                              : purchasedItem,
                        ),
                        _buildInvoiceRow(
                          lang.billingCoinsDeducted,
                          '${result.coinsDeducted ?? widget.amount.toInt()}',
                        ),
                        _buildInvoiceRow(
                          lang.billingNewBalance,
                          '${result.newBalance ?? lang.searchNotAvailable}',
                        ),
                        _buildInvoiceRow(
                          lang.billingInvoice,
                          hasInvoiceUrl
                              ? lang.billingAvailable
                              : lang.billingNotAvailable,
                          isLast: !hasInvoiceUrl,
                        ),
                        if (hasInvoiceUrl)
                          Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: ElevatedButton(
                              onPressed: () async {
                                final Uri url = Uri.parse(invoiceUrl);
                                if (await canLaunchUrl(url)) {
                                  await launchUrl(url,
                                      mode: LaunchMode.externalApplication);
                                }
                              },
                              child: Text(lang.viewInvoice),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  if (hasInvoiceUrl)
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: theme.primaryColor,
                          minimumSize: const Size(double.infinity, 50),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: () async {
                          await SharePlus.instance.share(
                            ShareParams(
                              title: lang.purchaseInvoice,
                              subject: lang.purchaseInvoice,
                              text:
                                  '${lang.invoiceShareText(widget.seriesTitle ?? lang.seriesLabel)}\n$invoiceUrl',
                            ),
                          );
                        },
                        icon: const Icon(
                          Icons.share_outlined,
                          color: Colors.white,
                        ),
                        label: Text(
                          lang.shareInvoice,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  if (hasInvoiceUrl) const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(double.infinity, 50),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () => Navigator.pop(sheetContext),
                      child: Text(lang.done),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildInvoiceRow(
    String label,
    String value, {
    bool isLast = false,
  }) {
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: TextStyle(
                color: Colors.grey.shade700,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------- Android TV ----------------

  /// Android TV checkout: what is being rented on the left, order summary,
  /// wallet status and the primary action on the right. Uses the same
  /// amount ([widget.amount]) and the same handlers as the other layouts
  /// ([_showConfirmationDialog], [_showRechargeDialog]).
  Widget _buildTv(BuildContext context, double totalCoins) {
    final theme = Theme.of(context);
    final lang = AppLocalizations.of(context)!;
    final purchaseLabel = widget.isSeason
        ? lang.billingSeasonPurchase
        : lang.billingEpisodePurchase;
    final hasCoupon = _appliedCoupon != null;
    final seriesTitle = (widget.seriesTitle ?? '').trim();
    final itemTitle = (widget.itemTitle ?? '').trim();
    final rentalDuration = (widget.rentalDuration ?? '').trim();

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            TvDesign.pageGutter,
            16,
            TvDesign.pageGutter,
            16,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Checkout', style: TvDesign.pageTitle(theme)),
              const SizedBox(height: 2),
              Text(purchaseLabel, style: TvDesign.caption(theme)),
              const SizedBox(height: 14),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // -------- What you're renting --------
                    Expanded(
                      flex: 4,
                      child: SingleChildScrollView(
                        child: _tvPanel(
                          theme,
                          padding: EdgeInsets.zero,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              AspectRatio(
                                aspectRatio: TvDesign.imageAspectRatio,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                      colors: [
                                        theme.primaryColor
                                            .withValues(alpha: 0.55),
                                        theme.cardColor,
                                      ],
                                    ),
                                  ),
                                  child: Center(
                                    child: Icon(
                                      widget.isSeason
                                          ? Icons.video_library_outlined
                                          : Icons.live_tv_outlined,
                                      size: 40,
                                      color: Colors.white
                                          .withValues(alpha: 0.75),
                                    ),
                                  ),
                                ),
                              ),
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(14, 12, 14, 14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      seriesTitle.isNotEmpty
                                          ? seriesTitle
                                          : purchaseLabel,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TvDesign.sectionTitle(theme),
                                    ),
                                    if (itemTitle.isNotEmpty) ...[
                                      const SizedBox(height: 3),
                                      Text(
                                        itemTitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: theme.canvasColor
                                              .withValues(alpha: 0.85),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 10),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        _tvTag(theme, purchaseLabel),
                                        if (rentalDuration.isNotEmpty)
                                          _tvTag(
                                            theme,
                                            "${lang.rentDuration}: $rentalDuration",
                                            icon: Icons.schedule,
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),

                    // -------- Order summary + pay --------
                    Expanded(
                      flex: 6,
                      child: SingleChildScrollView(
                        child: Consumer<WalletProvider>(
                          builder: (_, provider, __) {
                            final hasBalance =
                                provider.walletBalance >= totalCoins;
                            final statusColor =
                                hasBalance ? Colors.green : theme.primaryColor;

                            return _tvPanel(
                              theme,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    'Order summary',
                                    style: TvDesign.sectionTitle(theme),
                                  ),
                                  const SizedBox(height: 10),
                                  _tvSummaryRow(
                                      theme, lang.billingItem, purchaseLabel),
                                  if (hasCoupon) ...[
                                    const SizedBox(height: 8),
                                    _tvSummaryRow(
                                      theme,
                                      lang.price,
                                      "₹ ${widget.amount.toStringAsFixed(0)}",
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      "Discount (${_appliedCoupon!.couponCode}): -₹ ${_appliedCoupon!.discountAmount.toStringAsFixed(2)}",
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.green.shade600,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 8),
                                  _tvSummaryRow(
                                    theme,
                                    'Amount',
                                    "₹ ${totalCoins.toStringAsFixed(hasCoupon ? 2 : 0)}",
                                    emphasize: true,
                                  ),
                                  const SizedBox(height: 12),
                                  CouponSectionWidget(
                                    purchaseKind:
                                        widget.isSeason ? 'SEASON' : 'EPISODE',
                                    targetId: (widget.isSeason
                                            ? widget.seasonId
                                            : widget.episodeId) ??
                                        0,
                                    originalPrice: widget.amount,
                                    appliedCoupon: _appliedCoupon,
                                    onCouponApplied: (coupon) {
                                      setState(() {
                                        _appliedCoupon = coupon;
                                      });
                                    },
                                    onCouponRemoved: () {
                                      setState(() {
                                        _appliedCoupon = null;
                                        _idempotencyKey = CouponService
                                            .generateIdempotencyKey();
                                      });
                                    },
                                  ),
                                  const SizedBox(height: 12),
                                  // Wallet status and pay action only once
                                  // the balance is known.
                                  if (!provider.balanceLoaded)
                                    WalletBalancePending(provider: provider)
                                  else ...[
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 9,
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          statusColor.withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(
                                        TvDesign.cardRadius,
                                      ),
                                      border: Border.all(
                                        color: statusColor
                                            .withValues(alpha: 0.35),
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.account_balance_wallet,
                                          size: 16,
                                          color: statusColor,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            lang.billingWalletAmount(provider
                                                .walletBalance
                                                .toStringAsFixed(2)),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: statusColor,
                                              fontSize: 13,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  // One button whose action follows the
                                  // balance (as on mobile); kept as a single
                                  // widget so focus survives a balance refresh.
                                  SizedBox(
                                    height: 36,
                                    child: ElevatedButton.icon(
                                      autofocus: true,
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: theme.primaryColor,
                                        foregroundColor: Colors.white,
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                      ),
                                      icon: Icon(
                                        hasBalance
                                            ? Icons.check
                                            : Icons.add_circle,
                                        size: 16,
                                        color: Colors.white,
                                      ),
                                      label: Text(
                                        hasBalance
                                            ? lang.billingProceedToPay
                                            : lang.rechargeWallet,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      onPressed: hasBalance
                                          ? () => _showConfirmationDialog(
                                                context,
                                              )
                                          : () => _showRechargeDialog(context),
                                    ),
                                  ),
                                  ],
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tvPanel(
    ThemeData theme, {
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.all(16),
  }) {
    return Container(
      clipBehavior: Clip.antiAlias,
      padding: padding,
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(TvDesign.panelRadius),
        border: Border.all(color: theme.canvasColor.withValues(alpha: 0.06)),
      ),
      child: child,
    );
  }

  Widget _tvTag(ThemeData theme, String text, {IconData? icon}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: theme.primaryColor),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.canvasColor.withValues(alpha: 0.85),
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tvSummaryRow(
    ThemeData theme,
    String label,
    String value, {
    bool emphasize = false,
  }) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: theme.canvasColor.withValues(alpha: 0.62),
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Text(
          value,
          style: TextStyle(
            color: emphasize ? theme.primaryColor : theme.canvasColor,
            fontSize: emphasize ? 18 : 12.5,
            fontWeight: emphasize ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

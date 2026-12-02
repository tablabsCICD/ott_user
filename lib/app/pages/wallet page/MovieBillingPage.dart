// ignore: file_names
import 'package:ott/app/core/payment/payment_result_message.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:ott/app/core/services/PaymentService.dart';
import 'package:ott/app/core/services/coupon_service.dart';
import 'package:ott/app/core/services/invoice_service.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/app/pages/gifted%20movies%20page/GiftedMoviesPage.dart';
import 'package:ott/app/pages/wallet%20page/PaymentPage.dart';
import 'package:ott/app/provider/giftProvider.dart';
import 'package:ott/app/provider/purchaseContentProvider.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/app/widgets/coupon_section_widget.dart';
import 'package:ott/app/widgets/customtextfield.dart';
import 'package:ott/app/widgets/filmytell_poster_image.dart';
import 'package:ott/app/widgets/gift_claim_dialog.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/app/widgets/purchase_confirmation_dialog.dart';
import 'package:ott/app/widgets/tv/tv_design.dart';
import 'package:ott/data/models/content.dart';
import 'package:ott/data/models/coupon/coupon_models.dart';
import 'package:ott/data/models/response/walletHistory.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:provider/provider.dart';
import '../../provider/themeProvider.dart';
import '../../provider/dashboardProvider.dart';
import '../../widgets/show_toast.dart';
import 'package:ott/app/widgets/filmytell_app_bar.dart';
import 'package:ott/app/core/utils/movie_wallet_purchase_log.dart';

class MovieBillingPage extends StatefulWidget {
  final Content movie;
  final int giftCount;

  const MovieBillingPage({
    super.key,
    required this.movie,
    this.giftCount = 0,
  });

  @override
  State<MovieBillingPage> createState() => _MovieBillingPageState();
}

class _MovieBillingPageState extends State<MovieBillingPage> {
  double moviePrice = 0.0;
  bool _purchaseLoaderVisible = false;

  CouponValidationData? _appliedCoupon;
  String? _idempotencyKey;
  final PaymentService _paymentService = PaymentService();
  bool _isProcessingRazorpay = false;

  static const double _minimumRechargeAmount = 100;
  static const double _maximumRechargeAmount = 100000;

  String get _contentLabel {
    final type = (widget.movie.type ?? '').trim().toLowerCase();
    return type == 'series' ? 'series' : 'movie';
  }

  @override
  void initState() {
    super.initState();
    _idempotencyKey = CouponService.generateIdempotencyKey();
    Future.microtask(() async {
      final walletProvider =
          Provider.of<WalletProvider>(context, listen: false);
      await walletProvider.getBalance();
      await walletProvider.getTransactionHistory();
    });
  }

  @override
  void dispose() {
    _paymentService.dispose();
    super.dispose();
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

    moviePrice = double.tryParse(widget.movie.price.toString()) ?? 0.0;
    // Coupons apply only to individual purchases (giftCount == 0); gifts are
    // charged at full price per gift.
    final effectivePrice = _appliedCoupon != null && widget.giftCount == 0
        ? _appliedCoupon!.finalPayableAmount
        : moviePrice;
    final totalCoins =
        effectivePrice * (widget.giftCount == 0 ? 1 : widget.giftCount);
    // Split the localized sentence around the title so it can be highlighted.
    const titleMarker = '\u0001';
    final giftCardPromptParts =
        lang.billingHaveTitleGiftCard(titleMarker).split(titleMarker);

    if (ResponsiveWidget.isAndroidTv(context)) {
      return _buildTv(context, totalCoins);
    }

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: CustomScrollView(
        slivers: [
          /// -------- Extended Curved Header --------
          SliverAppBar(
            toolbarHeight: FilmytellAppBarMetrics.compact,
            automaticallyImplyLeading:
                !(kIsWeb || ResponsiveWidget.isTv(context)),
            pinned: true,
            expandedHeight: 230,
            elevation: 0,
            backgroundColor: theme.scaffoldBackgroundColor,
            flexibleSpace: FlexibleSpaceBar(
              stretchModes: const [
                StretchMode.zoomBackground,
                StretchMode.fadeTitle,
              ],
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
                          Icon(
                            Icons.account_balance_wallet,
                            size: 80,
                            color: Colors.white38,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            "₹ ${walletProvider.walletBalance.toStringAsFixed(2)}",
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 36,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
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

          /// -------- Payment Card --------
          SliverPadding(
            padding: EdgeInsets.fromLTRB(horizontal, 16, horizontal, 8),
            sliver: SliverToBoxAdapter(
              child: Consumer<WalletProvider>(
                builder: (_, provider, __) {
                  return Card(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16)),
                    elevation: 4,
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(widget.movie.title ?? "",
                              style: const TextStyle(
                                  fontSize: 22, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 12),
                          widget.giftCount == 0
                              ? Text(
                                  lang.billingPriceAmount(
                                      moviePrice.toStringAsFixed(0)),
                                  style: const TextStyle(fontSize: 16),
                                )
                              : Text(
                                  lang.billingPriceTimesGifts(
                                      moviePrice.toStringAsFixed(0),
                                      widget.giftCount),
                                  style: const TextStyle(
                                      fontSize: 14, color: Colors.grey),
                                ),
                          if (_appliedCoupon != null &&
                              widget.giftCount == 0) ...[
                            const SizedBox(height: 4),
                            Text(
                              "Discount (${_appliedCoupon!.couponCode}): -₹ ${_appliedCoupon!.discountAmount.toStringAsFixed(2)}",
                              style: TextStyle(
                                fontSize: 14,
                                color: Colors.green.shade700,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                          const SizedBox(height: 6),
                          Text(
                            lang.billingTotalAmount(
                                totalCoins.toStringAsFixed(2)),
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                              color: theme.primaryColor,
                            ),
                          ),
                          const SizedBox(height: 16),

                          /// Coupon Section (for individual movie / short film purchase)
                          if (widget.giftCount == 0) ...[
                            CouponSectionWidget(
                              purchaseKind: 'CONTENT',
                              targetId: widget.movie.id ?? 0,
                              originalPrice: moviePrice,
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
                          ],

                          /// Wallet Status
                          Card(
                            color: provider.walletBalance >= totalCoins
                                ? Colors.green.shade50
                                : Colors.red.shade50,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Row(
                                children: [
                                  // Image.asset(ImageConstant.coin, width: 22),
                                  //const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      lang.billingWalletAmount(provider
                                          .walletBalance
                                          .toStringAsFixed(2)),
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                        color:
                                            provider.walletBalance >= totalCoins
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

                          provider.walletBalance >= totalCoins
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
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  onPressed: () {
                                    _showConfirmationDialog(
                                      provider,
                                      totalCoins,
                                      widget.movie.id!,
                                      widget.giftCount,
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
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  onPressed: () => _showRechargeDialog(context),
                                ),

                          const SizedBox(height: 10),

                          /// Gift Card Link
                          Center(
                            child: InkWell(
                              onTap: _showGiftDialog,
                              child: Text.rich(
                                TextSpan(
                                  style: TextStyle(color: theme.canvasColor),
                                  children: [
                                    TextSpan(text: giftCardPromptParts.first),
                                    TextSpan(
                                      text: widget.movie.title ?? "",
                                      style:
                                          TextStyle(color: theme.primaryColor),
                                    ),
                                    TextSpan(
                                        text: giftCardPromptParts.length > 1
                                            ? giftCardPromptParts.last
                                            : '')
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),

          /// -------- History --------
          SliverPadding(
            padding: EdgeInsets.fromLTRB(horizontal, 0, horizontal, 24),
            sliver: SliverToBoxAdapter(child: _buildTransactionSection()),
          ),
        ],
      ),
    );
  }

  // ---------------- History ----------------
  Widget _buildTransactionSection() {
    return Consumer2<WalletProvider, ThemeProvider>(
      builder: (context, walletProvider, themeProvider, _) {
        final transactions = walletProvider.filteredTransactionHistory;
        final theme = themeProvider.getTheme;
        final lang = AppLocalizations.of(context)!;

        return Card(
          color: theme.cardColor,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          elevation: 4,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              height: 320,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(lang.transactionHistory,
                      style: const TextStyle(
                          fontSize: 20, fontWeight: FontWeight.bold)),
                  const Divider(),
                  Expanded(
                    child: transactions.isEmpty
                        ? Center(
                            child: Text(lang.walletNoTransactionsYet,
                                style: const TextStyle(color: Colors.grey)),
                          )
                        : ListView.separated(
                            itemCount: transactions.length,
                            separatorBuilder: (_, __) => Divider(
                                color: theme.cardColor.withOpacity(0.2)),
                            itemBuilder: (context, index) {
                              final tx = transactions[index];
                              final isCredit =
                                  tx.action?.toLowerCase() == "credit";
                              final date = DateTime.fromMillisecondsSinceEpoch(
                                  tx.date ?? 0);

                              return ListTile(
                                // leading:
                                //     Image.asset(ImageConstant.coin, width: 22),
                                title: Text(tx.status ?? lang.cardNotApplicable,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w600)),
                                subtitle: Text(
                                    "${tx.reason ?? ''}\n${DateFormat('dd MMM yyyy • hh:mm a').format(date)}"),
                                isThreeLine: true,
                                trailing: Text(
                                  "₹ ${isCredit ? "+" : "-"}${tx.amount?.toStringAsFixed(0) ?? "--"}",
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                    color: isCredit ? Colors.green : Colors.red,
                                  ),
                                ),
                              );
                            },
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

  // ---------------- Gift Dialog ----------------
  Future<void> _showGiftDialog() async {
    // Reuse the shared gift claim dialog: it disables the button and shows a
    // loader while the request runs, sends only one request, shows the
    // backend error, and closes only after a confirmed success.
    final claimed = await showGiftClaimDialog(context);
    if (claimed != true || !mounted) return;
    await Provider.of<WalletProvider>(context, listen: false)
        .refreshWalletData();
  }

  // ---------------- Confirmation ----------------
  void _showConfirmationDialog(
    WalletProvider provider,
    double coins,
    int movieID,
    int giftCount,
  ) {
    final pageContext = context;
    final theme = Theme.of(context);
    showDialog(
      context: context,
      builder: (dialogContext) {
        bool isProcessing = false;

        return StatefulBuilder(
          builder: (context, setState) {
            return Consumer3<WalletProvider, GiftProvider,
                PurchaseContentProvider>(
              builder: (_, walletProvider, giftProvider, purchaseProvider, __) {
                final isBusy = isProcessing ||
                    walletProvider.isDeductingBalance ||
                    giftProvider.isSavingGift ||
                    purchaseProvider.isSavingContent;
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
                              setState(() => isProcessing = true);
                              Navigator.pop(dialogContext);
                              _showPurchaseLoader(pageContext);

                              try {
                                await provider.getBalance();
                                MovieWalletPurchaseLog.context(
                                  movieId: widget.movie.id,
                                  originalAmount: moviePrice *
                                      (giftCount == 0 ? 1 : giftCount),
                                  couponCode: giftCount == 0
                                      ? _appliedCoupon?.couponCode
                                      : null,
                                  discountAmount: giftCount == 0
                                      ? _appliedCoupon?.discountAmount
                                      : null,
                                  finalAmount: coins,
                                  walletBalance: provider.walletBalance,
                                  giftCount: giftCount,
                                );
                                if (provider.walletBalance < coins) {
                                  throw Exception(
                                    lang.walletInsufficientBalanceRecharge,
                                  );
                                }

                                if (giftCount > 0) {
                                  final giftResult =
                                      await Provider.of<GiftProvider>(
                                    pageContext,
                                    listen: false,
                                  ).saveUserGift(widget.movie, giftCount);
                                  if (giftResult['success'] != true) {
                                    throw Exception(
                                      giftResult['message']?.toString() ??
                                          lang.giftPurchaseFailed,
                                    );
                                  }
                                } else {
                                  final purchaseResult = await Provider.of<
                                      PurchaseContentProvider>(
                                    pageContext,
                                    listen: false,
                                  ).saveUserContent(
                                    widget.movie,
                                    couponCode: _appliedCoupon?.couponCode,
                                  );
                                  if (purchaseResult['success'] != true) {
                                    throw Exception(
                                      purchaseResult['message']?.toString() ??
                                          lang.billingUnableToGrantAccess(
                                              _contentLabel),
                                    );
                                  }
                                }

                                final walletResult =
                                    await provider.deductBalance(
                                  coins,
                                  movieID,
                                );
                                if (walletResult['success'] != true) {
                                  throw Exception(
                                    walletResult['message']?.toString() ??
                                        lang.walletDeductionFailed,
                                  );
                                }

                                Provider.of<DashboardProvider>(
                                  pageContext,
                                  listen: false,
                                ).getContentById(widget.movie.id!).catchError((
                                      error,
                                    ) {});

                                if (!mounted) return;
                                _hidePurchaseLoader(pageContext);
                                CustomToast.show(
                                  pageContext,
                                  lang.paySuccessfulEnjoyContent,
                                  isSuccess: true,
                                );

                                if (giftCount > 0) {
                                  Navigator.pushReplacement(
                                    pageContext,
                                    MaterialPageRoute(
                                        builder: (context) =>
                                            GiftedMoviesPage()),
                                  );
                                } else {
                                  await PurchaseConfirmationDialog.show(
                                    pageContext,
                                    contentTitle:
                                        widget.movie.title ?? 'Movie Purchase',
                                    originalPrice: moviePrice,
                                    finalAmountPaid: coins,
                                    discountAmount:
                                        _appliedCoupon?.discountAmount,
                                    couponCode: _appliedCoupon?.couponCode,
                                    currency: _appliedCoupon?.currency ?? 'INR',
                                    paymentMethod: 'Wallet',
                                    orderReference: _idempotencyKey,
                                    onDone: () {
                                      Navigator.pop(pageContext, true);
                                    },
                                  );
                                }
                              } catch (error) {
                                if (!mounted) return;
                                _hidePurchaseLoader(pageContext);
                                CustomToast.show(
                                  pageContext,
                                  _cleanPurchaseScreenError(error, lang),
                                  isSuccess: false,
                                );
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

  void _showPurchaseLoader(BuildContext context) {
    if (_purchaseLoaderVisible) return;
    _purchaseLoaderVisible = true;
    showDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (_) {
        final theme = Theme.of(context);
        return PopScope(
          canPop: false,
          child: Center(
            child: Container(
              width: 190,
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
              decoration: BoxDecoration(
                color: theme.cardColor,
                borderRadius: BorderRadius.circular(14),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.18),
                    blurRadius: 18,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(color: theme.primaryColor),
                  const SizedBox(height: 14),
                  Text(
                    AppLocalizations.of(context)!.billingProcessingPurchase,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      decoration: TextDecoration.none,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ).whenComplete(() => _purchaseLoaderVisible = false);
  }

  void _hidePurchaseLoader(BuildContext context) {
    if (!_purchaseLoaderVisible) return;
    Navigator.of(context, rootNavigator: true).pop();
    _purchaseLoaderVisible = false;
  }

  String _cleanPurchaseScreenError(Object error, AppLocalizations lang) {
    final message = error.toString().replaceFirst('Exception: ', '').trim();
    final normalized = message.toLowerCase();
    if (normalized.contains('transactionrequiredexception') ||
        normalized.contains('no entitymanager with actual transaction') ||
        normalized.contains("cannot reliably process 'remove' call") ||
        normalized.contains('nested exception is javax.persistence')) {
      return lang.billingPurchaseNotCompletedTryLater;
    }
    return message.isEmpty ? lang.billingPurchaseFailedTryAgain : message;
  }

  // ---------------- Recharge ----------------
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
              builder: (_, provider, __) {
                final isBusy = isProcessing || provider.isAddingBalance;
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
                      controller: provider.amountController,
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
                                      provider.amountController.text) ??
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
                              if (result is Map && result['success'] == true) {
                                _showWalletReflectLoader(pageContext);
                                final addResult = await provider
                                    .onPaymentVerified(
                                  expectedAmount: amount,
                                )
                                    .whenComplete(() {
                                  if (mounted) {
                                    Navigator.of(pageContext,
                                            rootNavigator: true)
                                        .pop();
                                  }
                                });

                                if (!mounted) return;
                                final msg = addResult['message']?.toString() ??
                                    lang.rechargeFailedTryAgain;
                                CustomToast.show(
                                  pageContext,
                                  msg,
                                  isSuccess: addResult['success'] == true,
                                );
                              } else {
                                CustomToast.show(
                                  pageContext,
                                  paymentFailureMessage(
                                    pageContext,
                                    result,
                                    fallback: lang.paymentFailedTryAgain,
                                  ),
                                  isSuccess: false,
                                );
                              }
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
    BuildContext pageContext, {
    required int quantity,
  }) async {
    final user = await LocalSharePreferences.localSharePreferences.getUser();
    if (!mounted || user == null) return;

    try {
      final invoice = await InvoiceService.instance.generatePurchaseInvoice(
        PurchaseInvoiceData(
          user: user,
          contentTitle: widget.movie.title ?? 'Untitled Content',
          contentType: (widget.movie.type ?? 'Movie').toUpperCase(),
          amount: moviePrice,
          purchaseDate: DateTime.now(),
          itemTitle: widget.giftCount > 0 ? 'Gift Purchase' : null,
          itemSubtitle: widget.giftCount > 0
              ? '$quantity recipient${quantity == 1 ? '' : 's'}'
              : null,
          rentalDuration: widget.movie.rentlDuration,
          quantity: quantity,
        ),
      );

      if (!mounted) return;
      await InvoiceService.instance.showShareOptions(pageContext, invoice);
    } catch (error) {
      if (!mounted) return;
      CustomToast.show(
        pageContext,
        AppLocalizations.of(pageContext)!.billingInvoiceGenerationFailed,
        isSuccess: false,
      );
    }
  }

  // ---------------- Android TV ----------------

  /// Android TV checkout: the movie (16:9 art, title, rent duration, price)
  /// on the left; order summary, wallet status, the primary action, the gift
  /// card redeem link and wallet history on the right. [totalCoins] is the
  /// value computed in [build]; the actions are the existing handlers
  /// ([_showConfirmationDialog], [_showRechargeDialog], [_showGiftDialog]).
  Widget _buildTv(BuildContext context, double totalCoins) {
    final theme = Theme.of(context);
    final movie = widget.movie;
    final posterUrl = movie.posterUrlList?.isNotEmpty == true
        ? movie.posterUrlList!.first
        : null;
    final rentDuration = (movie.rentlDuration ?? '').trim();
    final typeLabel = (movie.type ?? '').trim();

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
              Text(
                widget.giftCount > 0
                    ? 'Gift ${widget.giftCount} e-ticket${widget.giftCount == 1 ? '' : 's'}'
                    : 'Rent this $_contentLabel',
                style: TvDesign.caption(theme),
              ),
              const SizedBox(height: 14),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // -------- The movie --------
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
                                child: FilmytellPosterImage(
                                  posterUrl: posterUrl,
                                  fit: BoxFit.cover,
                                  fallbackIcon: Icons.movie_outlined,
                                  fallbackIconSize: 36,
                                  backgroundColor:
                                      theme.scaffoldBackgroundColor,
                                ),
                              ),
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(14, 12, 14, 14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      movie.title ?? "",
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TvDesign.sectionTitle(theme),
                                    ),
                                    const SizedBox(height: 10),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        if (typeLabel.isNotEmpty)
                                          _tvTag(
                                            theme,
                                            typeLabel.toUpperCase(),
                                          ),
                                        if (rentDuration.isNotEmpty)
                                          _tvTag(
                                            theme,
                                            "Rent duration: $rentDuration",
                                            icon: Icons.schedule,
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      AppLocalizations.of(context)!
                                          .billingPriceAmount(
                                              moviePrice.toStringAsFixed(0)),
                                      style: TextStyle(
                                        color: theme.canvasColor,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                      ),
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

                    // -------- Order summary + pay + history --------
                    Expanded(
                      flex: 6,
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Consumer<WalletProvider>(
                              builder: (_, provider, __) =>
                                  _buildTvOrderPanel(
                                theme,
                                provider,
                                totalCoins,
                              ),
                            ),
                            const SizedBox(height: 12),
                            _buildTvTransactionPanel(theme),
                          ],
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

  Widget _buildTvOrderPanel(
    ThemeData theme,
    WalletProvider provider,
    double totalCoins,
  ) {
    final lang = AppLocalizations.of(context)!;
    final hasBalance = provider.walletBalance >= totalCoins;
    final statusColor = hasBalance ? Colors.green : theme.primaryColor;
    // Coupons apply only to individual purchases (as on mobile).
    final coupon = widget.giftCount == 0 ? _appliedCoupon : null;
    const titleMarker = '\u0001';
    final giftCardPromptParts =
        lang.billingHaveTitleGiftCard(titleMarker).split(titleMarker);

    return _tvPanel(
      theme,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Order summary', style: TvDesign.sectionTitle(theme)),
          const SizedBox(height: 10),
          widget.giftCount == 0
              ? _tvSummaryRow(
                  theme,
                  'Price',
                  "₹ ${moviePrice.toStringAsFixed(0)}",
                )
              : _tvSummaryRow(
                  theme,
                  'Gifts',
                  lang.billingPriceTimesGifts(
                      moviePrice.toStringAsFixed(0), widget.giftCount),
                ),
          if (coupon != null) ...[
            const SizedBox(height: 8),
            _tvSummaryRow(
              theme,
              "${lang.invoiceDiscountLabel} (${coupon.couponCode})",
              "-₹ ${coupon.discountAmount.toStringAsFixed(2)}",
            ),
          ],
          const SizedBox(height: 8),
          _tvSummaryRow(
            theme,
            'Total',
            "₹ ${coupon != null ? totalCoins.toStringAsFixed(2) : totalCoins.toStringAsFixed(0)}",
            emphasize: true,
          ),
          if (widget.giftCount == 0) ...[
            const SizedBox(height: 12),
            TvCouponEntry(
              purchaseKind: 'CONTENT',
              targetId: widget.movie.id ?? 0,
              appliedCoupon: _appliedCoupon,
              onCouponApplied: (applied) {
                setState(() => _appliedCoupon = applied);
              },
              onCouponRemoved: () {
                setState(() {
                  _appliedCoupon = null;
                  _idempotencyKey = CouponService.generateIdempotencyKey();
                });
              },
            ),
          ],
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(TvDesign.cardRadius),
              border: Border.all(color: statusColor.withValues(alpha: 0.35)),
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
                    lang.billingWalletAmount(
                        provider.walletBalance.toStringAsFixed(0)),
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
          // One button whose action follows the balance (as on mobile); kept
          // as a single widget so focus survives a balance refresh.
          SizedBox(
            height: 36,
            child: ElevatedButton.icon(
              autofocus: true,
              style: ElevatedButton.styleFrom(
                backgroundColor: theme.primaryColor,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              icon: Icon(
                hasBalance ? Icons.check : Icons.add_circle,
                size: 16,
                color: Colors.white,
              ),
              label: Text(
                hasBalance ? lang.billingProceedToPay : lang.rechargeWallet,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                ),
              ),
              onPressed: hasBalance
                  ? () => _showConfirmationDialog(
                        provider,
                        totalCoins,
                        widget.movie.id!,
                        widget.giftCount,
                      )
                  : () => _showRechargeDialog(context),
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: TextButton(
              onPressed: _showGiftDialog,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                minimumSize: const Size(0, 30),
              ),
              child: Text.rich(
                TextSpan(
                  style: TextStyle(color: theme.canvasColor, fontSize: 12),
                  children: [
                    TextSpan(text: giftCardPromptParts.first),
                    TextSpan(
                      text: widget.movie.title ?? "",
                      style: TextStyle(color: theme.primaryColor),
                    ),
                    TextSpan(
                      text: giftCardPromptParts.length > 1
                          ? giftCardPromptParts.last
                          : '',
                    ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTvTransactionPanel(ThemeData theme) {
    return Consumer<WalletProvider>(
      builder: (context, walletProvider, _) {
        final transactions = walletProvider.filteredTransactionHistory;
        final muted = theme.canvasColor.withValues(alpha: 0.62);

        return _tvPanel(
          theme,
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 4, bottom: 6),
                child: Text(
                  AppLocalizations.of(context)!.transactionHistory,
                  style: TvDesign.sectionTitle(theme),
                ),
              ),
              if (transactions.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Text(
                    AppLocalizations.of(context)!.walletNoTransactionsYet,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: muted, fontSize: 12),
                  ),
                )
              else
                for (final tx in transactions)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    // Focusable only so the remote can scroll the history.
                    child: OttTvFocus(
                      onTap: () {},
                      borderRadius: 8,
                      scale: 1.0,
                      child: _tvTransactionRow(theme, tx),
                    ),
                  ),
            ],
          ),
        );
      },
    );
  }

  Widget _tvTransactionRow(ThemeData theme, Transactions tx) {
    final isCredit = tx.action?.toLowerCase() == "credit";
    final date = DateTime.fromMillisecondsSinceEpoch(tx.date ?? 0);
    final reason = (tx.reason ?? '').toString().trim();
    final amountColor = isCredit ? Colors.green : Colors.red;

    return Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  tx.status ?? AppLocalizations.of(context)!.cardNotApplicable,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.canvasColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (reason.isNotEmpty) reason,
                    DateFormat('dd MMM yyyy • hh:mm a').format(date),
                  ].join('  ·  '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TvDesign.caption(theme),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(
            "₹ ${isCredit ? "+" : "-"}${tx.amount?.toStringAsFixed(0) ?? "--"}",
            style: TextStyle(
              color: amountColor,
              fontSize: 13,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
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

/// Android TV coupon entry used by the TV checkout panels (movie and series
/// billing). Same backend validation as [CouponSectionWidget]
/// ([CouponService.validateCoupon]) but laid out for the remote: the code
/// field (jio [CustomTextField]: OK opens the keyboard, up/down leave the
/// field) sits above the Apply button so D-pad down reaches it, and Apply /
/// Remove are [OttTvFocus] controls with a visible focus ring.
class TvCouponEntry extends StatefulWidget {
  const TvCouponEntry({
    super.key,
    required this.purchaseKind,
    required this.targetId,
    required this.appliedCoupon,
    required this.onCouponApplied,
    required this.onCouponRemoved,
    this.currencySymbol = '₹',
  });

  final String purchaseKind;
  final int targetId;
  final CouponValidationData? appliedCoupon;
  final ValueChanged<CouponValidationData> onCouponApplied;
  final VoidCallback onCouponRemoved;
  final String currencySymbol;

  @override
  State<TvCouponEntry> createState() => _TvCouponEntryState();
}

class _TvCouponEntryState extends State<TvCouponEntry> {
  final TextEditingController _controller = TextEditingController();
  final CouponService _couponService = CouponService();
  final FocusNode _fieldFocusNode = FocusNode(debugLabel: 'tv-coupon-field');
  final FocusNode _applyFocusNode = FocusNode(debugLabel: 'tv-coupon-apply');
  final FocusNode _removeFocusNode = FocusNode(debugLabel: 'tv-coupon-remove');

  bool _isValidating = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_clearErrorOnEdit);
  }

  void _clearErrorOnEdit() {
    if (_errorMessage != null && mounted) {
      setState(() => _errorMessage = null);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_clearErrorOnEdit);
    _controller.dispose();
    _fieldFocusNode.dispose();
    _applyFocusNode.dispose();
    _removeFocusNode.dispose();
    super.dispose();
  }

  Future<void> _applyCoupon() async {
    final code = _controller.text.trim().toUpperCase();
    if (_isValidating) return;
    if (code.isEmpty) {
      _fieldFocusNode.requestFocus();
      return;
    }

    final user = await LocalSharePreferences.localSharePreferences.getUser();
    if (!mounted) return;
    if (user?.id == null) {
      setState(() => _errorMessage = 'Please sign in to apply coupons.');
      return;
    }

    setState(() {
      _isValidating = true;
      _errorMessage = null;
    });

    try {
      final response = await _couponService.validateCoupon(
        couponCode: code,
        userId: user!.id!,
        purchaseKind: widget.purchaseKind,
        targetId: widget.targetId,
      );
      if (!mounted) return;
      if (response.success && response.data != null) {
        setState(() => _isValidating = false);
        widget.onCouponApplied(response.data!);
        // The field is replaced by the applied-coupon row: keep the remote's
        // focus on its Remove action instead of losing it.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _removeFocusNode.canRequestFocus) {
            _removeFocusNode.requestFocus();
          }
        });
      } else {
        setState(() {
          _errorMessage = response.userFriendlyMessage;
          _isValidating = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage =
            resolveCouponErrorMessage(fallbackMessage: e.toString());
        _isValidating = false;
      });
    }
  }

  void _removeCoupon() {
    setState(() {
      _errorMessage = null;
      _controller.clear();
    });
    widget.onCouponRemoved();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _fieldFocusNode.canRequestFocus) {
        _fieldFocusNode.requestFocus();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final applied = widget.appliedCoupon;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(TvDesign.cardRadius),
        border: Border.all(
          color: applied != null
              ? Colors.green.withValues(alpha: 0.5)
              : theme.canvasColor.withValues(alpha: 0.08),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.local_offer_outlined,
                size: 15,
                color: theme.primaryColor,
              ),
              const SizedBox(width: 6),
              Text(
                'Have a coupon code?',
                style: TextStyle(
                  color: theme.canvasColor,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          if (applied == null) ...[
            CustomTextField(
              controller: _controller,
              focusNode: _fieldFocusNode,
              hintText: 'Enter coupon code',
              textInputType: TextInputType.text,
              capitalization: TextCapitalization.characters,
              backgroundColor: theme.cardColor,
              isValidator: false,
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) {
                // Keyboard "done": move to Apply so OK applies the code.
                _applyFocusNode.requestFocus();
              },
            ),
            if (_errorMessage != null) ...[
              Text(
                _errorMessage!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.redAccent,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 6),
            ],
            Align(
              alignment: Alignment.centerLeft,
              child: OttTvFocus(
                focusNode: _applyFocusNode,
                borderRadius: 8,
                scale: 1.02,
                enabled: !_isValidating,
                onTap: _applyCoupon,
                child: SizedBox(
                  height: 32,
                  child: ElevatedButton(
                    onPressed: _isValidating ? null : _applyCoupon,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: theme.primaryColor,
                      foregroundColor: Colors.white,
                      disabledBackgroundColor:
                          theme.primaryColor.withValues(alpha: 0.4),
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    child: _isValidating
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text(
                            'Apply',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ] else ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.check_circle, size: 16, color: Colors.green),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${applied.couponCode} ✓ Applied',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.green,
                          fontSize: 12.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        'You save ${widget.currencySymbol}${applied.discountAmount.toStringAsFixed(2)}',
                        style: TvDesign.caption(theme),
                      ),
                    ],
                  ),
                ),
                OttTvFocus(
                  focusNode: _removeFocusNode,
                  borderRadius: 8,
                  scale: 1.02,
                  onTap: _removeCoupon,
                  child: TextButton.icon(
                    onPressed: _removeCoupon,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 30),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    icon: const Icon(
                      Icons.close,
                      size: 14,
                      color: Colors.redAccent,
                    ),
                    label: const Text(
                      'Remove',
                      style: TextStyle(
                        color: Colors.redAccent,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

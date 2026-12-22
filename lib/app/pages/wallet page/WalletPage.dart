import 'package:ott/app/widgets/pending_recharge_section.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/widgets/api_error_view.dart';
import 'package:ott/app/widgets/content_type_chip.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:ott/app/pages/wallet page/PaymentPage.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:provider/provider.dart';

import '../../widgets/show_toast.dart';

class WalletPage extends StatefulWidget {
  const WalletPage({super.key, this.verificationService});

  /// Defaults to [RazorpayWalletVerificationService.instance] (tests pass
  /// their own).
  final RazorpayWalletVerificationService? verificationService;

  @override
  State<WalletPage> createState() => _WalletPageState();
}

class _WalletPageState extends State<WalletPage> {
  DateTime? _startDate;
  DateTime? _endDate;

  /// 0 = Completed (backend history, default), 1 = In Progress (local
  /// recharge attempts). Switching only changes what is shown: no request,
  /// no reload, no payment dialog.
  int _tab = 0;

  /// The local recharge attempts (shared by the Pending tab and its count).
  late final RazorpayWalletVerificationService _verification =
      widget.verificationService ?? RazorpayWalletVerificationService.instance;

  late final PendingRechargeController _pending =
      PendingRechargeController(service: _verification)
        ..addListener(_onPendingChanged);

  void _onPendingChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _pending
      ..removeListener(_onPendingChanged)
      ..dispose();
    super.dispose();
  }

  static const double _minimumRechargeAmount = 100;
  static const double _maximumRechargeAmount = 100000;

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      final p = Provider.of<WalletProvider>(context, listen: false);
      // Silent recovery of local attempts on open; dialogs never shown.
      unawaited(
          _pending.service.recoverPending().then((_) {}, onError: (_) {}));
      await p.getBalance();
      await p.getTransactionHistory();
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

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: CustomScrollView(
        slivers: [
          /// -------- Extended AppBar with Wallet --------
          SliverAppBar(
            pinned: true,
            // Compact header: more room for the transaction history.
            expandedHeight: 190,
            backgroundColor: theme.primaryColor,
            foregroundColor: Colors.white,
            elevation: 0,
            // actions: [
            //   _buildFilterBar(context),
            // ],
            actionsPadding: EdgeInsets.symmetric(
              vertical: 4,
              horizontal: 8,
            ),
            flexibleSpace: FlexibleSpaceBar(
              stretchModes: const [
                StretchMode.zoomBackground,
                StretchMode.fadeTitle,
              ],
              background: Stack(
                children: [
                  Container(
                    color: theme.scaffoldBackgroundColor,
                  ),
                  Center(
                    child: Container(
                      width: ResponsiveWidget.isMobile(context)
                          ? double.infinity
                          : 500,
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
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
                          // Bottom-aligned, centred; scales down instead of
                          // overflowing (e.g. the balance error state).
                          return LayoutBuilder(
                            builder: (context, box) => Align(
                              alignment: Alignment.bottomCenter,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                // Fixed width: text still wraps normally; only
                                // a too-tall content is scaled down.
                                child: SizedBox(
                                  width: box.maxWidth,
                                  // Side room keeps text clear of the back button.
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 40),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        // Same slots in every API state (loading / success / error):
                                        // the header never changes height or shifts; errors are shown
                                        // below it.
                                        const Icon(
                                          Icons.account_balance_wallet,
                                          size: 44,
                                          color: Colors.white38,
                                        ),
                                        const SizedBox(height: 2),
                                        SizedBox(
                                          key: const ValueKey(
                                              'wallet-balance-slot'),
                                          height: 40,
                                          child: Center(
                                              child: _headerAmount(
                                                  walletProvider)),
                                        ),
                                        Text(
                                          // A kept balance after a failed refresh is labelled so.
                                          walletProvider.balanceLoaded &&
                                                  walletProvider.balanceError !=
                                                      null
                                              ? lang.walletLastUpdatedBalance
                                              : lang.availableBalance,
                                          key: const ValueKey(
                                              'wallet-balance-label'),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 13,
                                          ),
                                        ),
                                        const SizedBox(height: 8),

                                        /// CTA (compact, still a 44 px tap target)
                                        _tvFocus(
                                          ElevatedButton.icon(
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: Colors.white,
                                              foregroundColor:
                                                  theme.primaryColor,
                                              minimumSize:
                                                  ResponsiveWidget.isTabletOrTv(
                                                          context)
                                                      ? const Size(220, 52)
                                                      : const Size(0, 44),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 20),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                              ),
                                            ),
                                            onPressed: _showBuyDialog,
                                            icon:
                                                const Icon(Icons.add, size: 20),
                                            label: Text(
                                              lang.rechargeWallet,
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.bold),
                                            ),
                                          ),
                                          onTap: _showBuyDialog,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          /// -------- Wallet balance error (outside the red header) --------
          Consumer<WalletProvider>(
            builder: (_, p, __) => p.balanceError == null
                ? const SliverToBoxAdapter(child: SizedBox.shrink())
                : SliverPadding(
                    padding: EdgeInsets.fromLTRB(horizontal, 10, horizontal, 0),
                    sliver: SliverToBoxAdapter(
                      child: Card(
                        key: const ValueKey('wallet-balance-error'),
                        margin: EdgeInsets.zero,
                        child: ApiErrorView(
                          compact: true,
                          failure: p.balanceError!,
                          onRetry: () => unawaited(_retryWallet(p)),
                        ),
                      ),
                    ),
                  ),
          ),

          /// -------- Completed / In Progress tabs (Home page chip style) ---
          SliverPadding(
            padding: EdgeInsets.fromLTRB(horizontal, 12, horizontal, 10),
            sliver: SliverToBoxAdapter(
              child: Align(
                alignment: Alignment.center,
                child: Wrap(
                  key: const ValueKey('wallet-tabs'),
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    Semantics(
                      button: true,
                      selected: _tab == 0,
                      label: lang.walletCompletedTransactions,
                      excludeSemantics: true,
                      child: ContentTypeChip(
                        key: const ValueKey('wallet-tab-completed'),
                        label: lang.walletTabCompleted,
                        selected: _tab == 0,
                        onTap: () => setState(() => _tab = 0),
                      ),
                    ),
                    Semantics(
                      button: true,
                      selected: _tab == 1,
                      label: _pending.activeCount > 0
                          ? '${lang.walletInProgressTransactions}, '
                              '${lang.walletPendingCountLabel(_pending.activeCount)}'
                          : lang.walletInProgressTransactions,
                      excludeSemantics: true,
                      child: ContentTypeChip(
                        key: const ValueKey('wallet-tab-in-progress'),
                        label: _pending.activeCount > 0
                            ? lang
                                .walletTabInProgressCount(_pending.activeCount)
                            : lang.walletTabInProgress,
                        selected: _tab == 1,
                        onTap: () => setState(() => _tab = 1),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          /// -------- In Progress (local recharge attempts) --------
          if (_tab == 1)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(horizontal, 0, horizontal, 10),
              sliver: SliverToBoxAdapter(
                child: Consumer<WalletProvider>(
                  builder: (context, p, _) => PendingRechargeSection(
                    controller: _pending,
                    reconcileOnOpen: false,
                    onCredited: () => unawaited(p.onPaymentVerified()),
                  ),
                ),
              ),
            ),

          /// -------- Completed Transactions (backend wallet history) ----
          if (_tab == 0)
            Consumer<WalletProvider>(
              builder: (_, p, __) {
                final list = p.filteredTransactionHistory;
                final confirmed = _pending.confirmedNotInHistory(
                  backendHistoryIds: {
                    for (final tx in p.transactionHistory)
                      if (tx.id != null) tx.id.toString(),
                  },
                  historyLoaded: p.historyLoaded,
                );
                final confirmedSliver = SliverPadding(
                  padding: EdgeInsets.fromLTRB(horizontal, 0, horizontal, 10),
                  sliver: SliverToBoxAdapter(
                    child: ConfirmedRechargeList(items: confirmed),
                  ),
                );

                // Not loaded yet (or retrying): loader, never "No transactions".
                if (list.isEmpty &&
                    !p.historyLoaded &&
                    p.historyError == null) {
                  return const SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                // Failed with nothing to show: the real error and Try Again.
                if (list.isEmpty && p.historyError != null) {
                  return SliverMainAxisGroup(slivers: [
                    if (confirmed.isNotEmpty) confirmedSliver,
                    SliverFillRemaining(
                      hasScrollBody: false,
                      // Same reason as the balance banner: not repeated.
                      child: _sameFailure(p)
                          ? Center(
                              key: const ValueKey('wallet-history-unavailable'),
                              child: Text(
                                lang.apiErrTitle,
                                style: TextStyle(
                                  color:
                                      theme.canvasColor.withValues(alpha: 0.7),
                                ),
                              ),
                            )
                          : ApiErrorView(
                              failure: p.historyError!,
                              onRetry: () => unawaited(p.retryHistory()),
                            ),
                    ),
                  ]);
                }

                if (list.isEmpty) {
                  return SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Text(
                        lang.walletNoCompletedTransactions,
                        style: TextStyle(
                          color: theme.canvasColor.withOpacity(0.7),
                        ),
                      ),
                    ),
                  );
                }

                return SliverMainAxisGroup(slivers: [
                  if (confirmed.isNotEmpty) confirmedSliver,
                  if (p.historyError != null && !_sameFailure(p))
                    SliverPadding(
                      padding: EdgeInsets.symmetric(horizontal: horizontal),
                      sliver: SliverToBoxAdapter(
                        child: ApiErrorView(
                          compact: true,
                          failure: p.historyError!,
                          onRetry: () => unawaited(p.retryHistory()),
                        ),
                      ),
                    ),
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: horizontal),
                    sliver: SliverList.separated(
                      itemCount: list.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (_, i) {
                        final tx = list[i];
                        final isCredit = tx.action?.toLowerCase() == "credit";

                        return Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: theme.cardColor,
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withOpacity(0.05),
                                blurRadius: 6,
                                offset: const Offset(0, 3),
                              ),
                            ],
                          ),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 15,
                                backgroundColor: theme.scaffoldBackgroundColor,
                                foregroundColor:
                                    isCredit ? Colors.green : Colors.red,
                                child: Text(
                                  '₹',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      tx.status ?? "",
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: theme.canvasColor,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Row(
                                      children: [
                                        // Flexible: no overflow on small screens.
                                        Flexible(
                                          child: Text(
                                            DateFormat('dd MMM yyyy • hh:mm a')
                                                .format(
                                              DateTime
                                                  .fromMillisecondsSinceEpoch(
                                                      tx.date ?? 0),
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: theme.canvasColor
                                                  .withOpacity(0.6),
                                            ),
                                          ),
                                        ),
                                        // Text(
                                        //   ' • ',
                                        //   style: TextStyle(
                                        //     fontSize: 12,
                                        //     color:
                                        //         theme.canvasColor.withOpacity(0.6),
                                        //   ),
                                        // ),
                                        // Text(
                                        //   tx.action ?? '',
                                        //   style: TextStyle(
                                        //     fontSize: 12,
                                        //     color:
                                        //         theme.canvasColor.withOpacity(0.6),
                                        //   ),
                                        // )
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      tx.reason ?? "",
                                      style: TextStyle(
                                        fontSize: 12,
                                        color:
                                            theme.canvasColor.withOpacity(0.6),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Text(
                                "${isCredit ? "+" : "-"}₹ ${tx.amount?.toStringAsFixed(2) ?? "0.00"}",
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                  color: isCredit ? Colors.green : Colors.red,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ]);
              },
            ),

          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }

  // Widget _buildFilterBar(BuildContext context) {
  //   return OutlinedButton.icon(
  //     icon: const Icon(
  //       Icons.date_range,
  //       size: 18,
  //       color: Colors.white,
  //     ),
  //     label: Text(
  //       _startDate == null || _endDate == null
  //           ? "Select Date"
  //           : '${DateFormat('dd MMM').format(_startDate!)} - ${DateFormat('dd MMM').format(_endDate!)}',
  //       style: TextStyle(
  //         color: Colors.white,
  //       ),
  //     ),
  //     onPressed: () async {
  //       final picked = await showDateRangePicker(
  //         context: context,
  //         firstDate: DateTime(2020),
  //         lastDate: DateTime.now(),
  //       );
  //       if (picked != null) {
  //         setState(() {
  //           _startDate = picked.start;
  //           _endDate = picked.end;
  //         });
  //         Provider.of<WalletProvider>(context, listen: false)
  //             .filterDateWiseTransaction(_startDate, _endDate);
  //       }
  //     },
  //   );
  // }

  void _showBuyDialog() {
    final controller = TextEditingController();
    final pageContext = context;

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
                  backgroundColor: Theme.of(context).cardColor,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                  title: Text(lang.rechargeWallet),
                  content: SizedBox(
                    width: ResponsiveWidget.isTabletOrTv(dialogContext)
                        ? 460
                        : null,
                    child: TextField(
                      controller: controller,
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
                        child: Text(lang.cancel)),
                    ElevatedButton(
                      onPressed: isBusy
                          ? null
                          : () => _submitRecharge(
                                provider: provider,
                                controller: controller,
                                dialogContext: dialogContext,
                                pageContext: pageContext,
                                setProcessing: (value) {
                                  setState(() => isProcessing = value);
                                },
                              ),
                      child: Text(
                          isBusy ? lang.payProcessing : lang.payProceedToPay),
                    )
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _tvFocus(
    Widget child, {
    required VoidCallback onTap,
    bool autofocus = false,
  }) {
    if (ResponsiveWidget.isMobile(context)) return child;
    return OttTvFocus(
      autofocus: autofocus,
      onTap: onTap,
      child: child,
    );
  }

  Future<void> _submitRecharge({
    required WalletProvider provider,
    required TextEditingController controller,
    required BuildContext dialogContext,
    required BuildContext pageContext,
    required ValueChanged<bool> setProcessing,
  }) async {
    final lang = AppLocalizations.of(pageContext)!;
    final amt = double.tryParse(controller.text);
    if (amt == null) {
      CustomToast.show(
        pageContext,
        lang.walletEnterValidAmount,
        isSuccess: false,
      );
      return;
    }
    if (amt < _minimumRechargeAmount) {
      CustomToast.show(
        pageContext,
        lang.walletMinimumRechargeAmountRs(
            _minimumRechargeAmount.toStringAsFixed(0)),
        isSuccess: false,
      );
      return;
    }
    if (amt > _maximumRechargeAmount) {
      CustomToast.show(
        pageContext,
        lang.walletMaximumRechargeAmountRs(
            _maximumRechargeAmount.toStringAsFixed(0)),
        isSuccess: false,
      );
      return;
    }

    setProcessing(true);
    Navigator.pop(dialogContext);

    final paymentResult = await Navigator.push(
      pageContext,
      MaterialPageRoute(
        builder: (_) => PaymentPage(amount: amt),
      ),
    );

    if (!mounted) return;
    if (paymentResult is Map && paymentResult['success'] == true) {
      // The backend already confirmed this order's credit: reload only.
      _showWalletReflectLoader(pageContext);
      await provider.onPaymentVerified().whenComplete(() {
        if (mounted) {
          Navigator.of(pageContext, rootNavigator: true).pop();
        }
      });
      if (!mounted) return;
    } else if (paymentResult is Map &&
        paymentResult['pendingVerification'] == true) {
      // Paid but not confirmed yet: it is verified again automatically.
      // Refresh now in case the backend has already credited it.
      unawaited(provider.refreshWalletData());
    }
    if (!pageContext.mounted) return;
    if (paymentResult is Map &&
        (paymentResult['pendingVerification'] == true ||
            paymentResult['interrupted'] == true)) {
      // "Track your payment in Pending Transactions".
      setState(() => _tab = 1);
    }
    await showPaymentStatusDialog(
      pageContext,
      result: paymentResult,
      checkStatus: _verification.checkRechargeStatus,
      onCredited: () => unawaited(provider.onPaymentVerified()),
      // Confirmed cancellation only: starts a NEW recharge (amount dialog).
      onRechargeWallet: () {
        if (mounted) _showBuyDialog();
      },
    );
  }

  /// Balance slot content: small loader (first load), the backend balance,
  /// or "₹ --" when it is unknown. Never an error message (shown below the
  /// header instead).
  Widget _headerAmount(WalletProvider provider) {
    if (provider.balanceLoaded) {
      return FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          "₹ ${provider.walletBalance.toStringAsFixed(2)}",
          key: const ValueKey('wallet-balance-amount'),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 30,
            fontWeight: FontWeight.bold,
          ),
        ),
      );
    }
    if (provider.balanceError != null) {
      return const Text(
        '₹ --',
        key: ValueKey('wallet-balance-unknown'),
        style: TextStyle(
          color: Colors.white,
          fontSize: 30,
          fontWeight: FontWeight.bold,
        ),
      );
    }
    return const SizedBox(
      key: ValueKey('wallet-balance-loading'),
      width: 22,
      height: 22,
      child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
    );
  }

  /// Both wallet APIs failed for the same reason: shown once (the banner
  /// below the header), not repeated in the Completed tab.
  bool _sameFailure(WalletProvider p) {
    final lang = AppLocalizations.of(context)!;
    return p.balanceError != null &&
        p.historyError != null &&
        p.balanceError!.message(lang) == p.historyError!.message(lang);
  }

  /// Try Again on the banner: repeats only the wallet requests that failed.
  Future<void> _retryWallet(WalletProvider p) async {
    final retryHistory = p.historyError != null;
    await p.retryBalance();
    if (retryHistory) await p.retryHistory();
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
}

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/pages/wallet page/PaymentPage.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/app/widgets/api_error_view.dart';
import 'package:ott/app/widgets/content_type_chip.dart';
import 'package:ott/app/widgets/customtextfield.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'package:ott/app/widgets/pending_recharge_section.dart';
import 'package:ott/app/widgets/tv/tv_design.dart';
import 'package:ott/data/models/response/walletHistory.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';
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
  final FocusNode _rechargeButtonFocusNode =
      FocusNode(debugLabel: 'wallet-recharge');
  final ScrollController _scrollController = ScrollController();
  final List<FocusNode> _metricFocusNodes =
      List.generate(4, (i) => FocusNode(debugLabel: 'wallet-metric-$i'));

  /// Completed / In Progress tab chips (remote focus chain).
  final List<FocusNode> _tabFocusNodes =
      List.generate(2, (i) => FocusNode(debugLabel: 'wallet-tab-$i'));
  final Map<int, FocusNode> _transactionFocusNodes = {};
  final Map<int, FocusNode> _withdrawFocusNodes = {};

  /// 0 = Completed (backend history, default), 1 = In Progress (local
  /// recharge attempts). Switching only changes what is shown: no request,
  /// no reload, no payment dialog.
  int _tab = 0;

  /// A recharge checkout is being opened. Repeated Select / Enter presses
  /// (TV remote key repeat) must never open a second checkout.
  bool _rechargeInFlight = false;

  /// The local recharge attempts (shared by the Pending tab and its count).
  late final RazorpayWalletVerificationService _verification =
      widget.verificationService ?? RazorpayWalletVerificationService.instance;

  late final PendingRechargeController _pending =
      PendingRechargeController(service: _verification)
        ..addListener(_onPendingChanged);

  void _onPendingChanged() {
    if (mounted) setState(() {});
  }

  static const double _minimumRechargeAmount = 10;
  static const double _maximumRechargeAmount = 100000;

  FocusNode _getTransactionFocusNode(int index) {
    return _transactionFocusNodes.putIfAbsent(
      index,
      () => FocusNode(debugLabel: 'wallet-tx-$index'),
    );
  }

  FocusNode _getWithdrawFocusNode(int index) {
    return _withdrawFocusNodes.putIfAbsent(
      index,
      () => FocusNode(debugLabel: 'wallet-withdraw-$index'),
    );
  }

  @override
  void dispose() {
    _pending
      ..removeListener(_onPendingChanged)
      ..dispose();
    _rechargeButtonFocusNode.dispose();
    _scrollController.dispose();
    for (final node in _metricFocusNodes) {
      node.dispose();
    }
    for (final node in _tabFocusNodes) {
      node.dispose();
    }
    for (final node in _transactionFocusNodes.values) {
      node.dispose();
    }
    for (final node in _withdrawFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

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

  void _selectTab(int index) {
    if (_tab == index) return;
    setState(() => _tab = index);
  }

  @override
  Widget build(BuildContext context) {
    if (ResponsiveWidget.isAndroidTv(context)) return _buildTv(context);

    final theme = Provider.of<ThemeProvider>(context).getTheme;
    final lang = AppLocalizations.of(context)!;
    final isMobile = ResponsiveWidget.isMobile(context);
    final horizontal = ResponsiveWidget.isDesktop(context)
        ? 200.0
        : ResponsiveWidget.isTablet(context)
            ? 80.0
            : 16.0;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: CustomScrollView(
        controller: _scrollController,
        cacheExtent: 3500,
        slivers: [
          /// -------- Extended AppBar with Wallet --------
          SliverAppBar(
            automaticallyImplyLeading:
                !(kIsWeb || ResponsiveWidget.isTv(context)),
            pinned: true,
            // Compact header: more room for the transaction history.
            expandedHeight: 190,
            backgroundColor: theme.primaryColor,
            foregroundColor: Colors.white,
            elevation: 0,
            // actions: [
            //   _buildFilterBar(context),
            // ],
            actionsPadding: const EdgeInsets.symmetric(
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
                                          focusNode: _rechargeButtonFocusNode,
                                          onKeyEvent: (node, event) {
                                            if (event is! KeyDownEvent) {
                                              return KeyEventResult.ignored;
                                            }
                                            if (event.logicalKey ==
                                                LogicalKeyboardKey.arrowDown) {
                                              _metricFocusNodes[0]
                                                  .requestFocus();
                                              return KeyEventResult.handled;
                                            }
                                            if (event.logicalKey ==
                                                LogicalKeyboardKey.arrowLeft) {
                                              final moved =
                                                  node.focusInDirection(
                                                      TraversalDirection.left);
                                              if (moved) {
                                                return KeyEventResult.handled;
                                              }
                                            }
                                            return KeyEventResult.ignored;
                                          },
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

          /// -------- Summary figures (tablet / desktop / TV web) --------
          if (!isMobile)
            Consumer<WalletProvider>(
              builder: (_, p, __) => _buildWalletSummarySliver(theme, p),
            ),

          /// -------- Completed / In Progress tabs (Home page chip style) ---
          Consumer<WalletProvider>(
            builder: (_, p, __) => SliverPadding(
              padding: EdgeInsets.fromLTRB(
                  horizontal, isMobile ? 12 : 0, horizontal, 10),
              sliver: SliverToBoxAdapter(
                child: Align(
                  alignment: Alignment.center,
                  child: _buildTabChips(lang, p),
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
              builder: (_, p, __) =>
                  _buildCompletedHistorySliver(theme, lang, p, horizontal),
            ),

          /// -------- Withdraw history (tablet / desktop / TV web) --------
          if (_tab == 0 && !isMobile) ...[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(horizontal, 18, horizontal, 8),
              sliver: const SliverToBoxAdapter(
                child: Text(
                  "Withdraw History",
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
              ),
            ),
            Consumer<WalletProvider>(
              builder: (_, p, __) => _buildWithdrawHistorySliver(
                theme,
                p,
                horizontal,
              ),
            ),
          ],

          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }

  /// Completed / In Progress chips (Home page chip style). On TV-sized
  /// layouts each chip is a remote focus stop: Up returns to the summary
  /// cards, Down enters the transaction list.
  Widget _buildTabChips(AppLocalizations lang, WalletProvider provider) {
    KeyEventResult handleKey(FocusNode node, KeyEvent event) {
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
        _metricFocusNodes[0].requestFocus();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowDown && _tab == 0) {
        if (provider.filteredTransactionHistory.isNotEmpty) {
          _getTransactionFocusNode(0).requestFocus();
          return KeyEventResult.handled;
        }
      }
      return KeyEventResult.ignored;
    }

    return Wrap(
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
          child: _tvFocus(
            ContentTypeChip(
              key: const ValueKey('wallet-tab-completed'),
              label: lang.walletTabCompleted,
              selected: _tab == 0,
              onTap: () => _selectTab(0),
            ),
            onTap: () => _selectTab(0),
            focusNode: _tabFocusNodes[0],
            onKeyEvent: handleKey,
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
          child: _tvFocus(
            ContentTypeChip(
              key: const ValueKey('wallet-tab-in-progress'),
              label: _pending.activeCount > 0
                  ? lang.walletTabInProgressCount(_pending.activeCount)
                  : lang.walletTabInProgress,
              selected: _tab == 1,
              onTap: () => _selectTab(1),
            ),
            onTap: () => _selectTab(1),
            focusNode: _tabFocusNodes[1],
            onKeyEvent: handleKey,
          ),
        ),
      ],
    );
  }

  Widget _buildCompletedHistorySliver(
    ThemeData theme,
    AppLocalizations lang,
    WalletProvider p,
    double horizontal,
  ) {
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
    if (list.isEmpty && !p.historyLoaded && p.historyError == null) {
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
                      color: theme.canvasColor.withValues(alpha: 0.7),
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
              color: theme.canvasColor.withValues(alpha: 0.7),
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
            final txNode = _getTransactionFocusNode(i);

            // TV-sized layouts: each row is a focus stop chained Up / Down.
            return _tvTransactionFocus(
              tx,
              _plainTransactionTile(theme, tx),
              focusNode: txNode,
              alignment: 0.35,
              onMoveDown: () {
                if (i + 1 < list.length) {
                  _getTransactionFocusNode(i + 1).requestFocus();
                } else {
                  final withdrawList = p.filteredTransactionHistory
                      .where((tx) => tx.action?.toLowerCase() != "credit")
                      .toList();
                  if (withdrawList.isNotEmpty) {
                    _getWithdrawFocusNode(0).requestFocus();
                  }
                }
              },
              onMoveUp: () {
                if (i - 1 >= 0) {
                  _getTransactionFocusNode(i - 1).requestFocus();
                } else {
                  _tabFocusNodes[_tab].requestFocus();
                }
              },
            );
          },
        ),
      ),
    ]);
  }

  void _showBuyDialog() {
    final controller = TextEditingController(text: "100");
    final amountFocusNode = FocusNode(debugLabel: 'wallet-recharge-amount');
    final proceedFocusNode = FocusNode(debugLabel: 'wallet-proceed-btn');
    final cancelFocusNode = FocusNode(debugLabel: 'wallet-cancel-btn');
    final pageContext = context;

    showDialog(
      context: context,
      builder: (dialogContext) {
        bool isProcessing = false;
        final theme = Theme.of(dialogContext);

        return StatefulBuilder(
          builder: (context, setState) {
            return Consumer<WalletProvider>(
              builder: (_, provider, __) {
                final isBusy = isProcessing || provider.isAddingBalance;
                final lang = AppLocalizations.of(context)!;

                void submit() => _submitRecharge(
                      provider: provider,
                      controller: controller,
                      dialogContext: dialogContext,
                      pageContext: pageContext,
                      setProcessing: (value) {
                        setState(() => isProcessing = value);
                      },
                    );

                return Dialog(
                  backgroundColor: theme.cardColor,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Container(
                    width: ResponsiveWidget.isTabletOrTv(dialogContext)
                        ? 480
                        : 340,
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.account_balance_wallet_outlined,
                              color: theme.primaryColor,
                              size: 26,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                lang.rechargeWallet,
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                  color: theme.canvasColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        CustomTextField(
                          controller: controller,
                          focusNode: amountFocusNode,
                          autofocus: !ResponsiveWidget.isTv(dialogContext),
                          hintText: lang.walletEnterAmount,
                          textInputType: TextInputType.number,
                          isDigits: true,
                          textInputAction: TextInputAction.next,
                          onFieldSubmitted: (_) =>
                              proceedFocusNode.requestFocus(),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [100, 200, 500, 1000].map((val) {
                            final isSelected = controller.text == "$val";
                            return Expanded(
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 3),
                                child: OttTvFocus(
                                  borderRadius: 10,
                                  onTap: () {
                                    controller.text = "$val";
                                    setState(() {});
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 10),
                                    decoration: BoxDecoration(
                                      color: isSelected
                                          ? theme.primaryColor
                                              .withValues(alpha: 0.18)
                                          : theme.scaffoldBackgroundColor,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: isSelected
                                            ? theme.primaryColor
                                            : theme.canvasColor
                                                .withValues(alpha: 0.15),
                                        width: isSelected ? 1.5 : 1,
                                      ),
                                    ),
                                    alignment: Alignment.center,
                                    child: Text(
                                      "₹$val",
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13,
                                        color: isSelected
                                            ? theme.primaryColor
                                            : theme.canvasColor,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 24),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            OttTvFocus(
                              focusNode: cancelFocusNode,
                              borderRadius: 12,
                              onTap: isBusy
                                  ? null
                                  : () => Navigator.pop(dialogContext),
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                    vertical: 14,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                onPressed: isBusy
                                    ? null
                                    : () => Navigator.pop(dialogContext),
                                child: Text(lang.cancel),
                              ),
                            ),
                            const SizedBox(width: 14),
                            OttTvFocus(
                              focusNode: proceedFocusNode,
                              autofocus: ResponsiveWidget.isTv(dialogContext),
                              borderRadius: 12,
                              onTap: isBusy ? null : submit,
                              child: ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: theme.primaryColor,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 24,
                                    vertical: 14,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                onPressed: isBusy ? null : submit,
                                child: Text(
                                  isBusy
                                      ? lang.payProcessing
                                      : lang.payProceedToPay,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    ).whenComplete(() {
      amountFocusNode.dispose();
      proceedFocusNode.dispose();
      cancelFocusNode.dispose();
      controller.dispose();
    });
  }

  Widget _tvFocus(
    Widget child, {
    required VoidCallback onTap,
    bool autofocus = false,
    FocusNode? focusNode,
    FocusOnKeyEventCallback? onKeyEvent,
  }) {
    if (ResponsiveWidget.isMobile(context)) return child;
    return OttTvFocus(
      autofocus: autofocus,
      focusNode: focusNode,
      onTap: onTap,
      onKeyEvent: onKeyEvent,
      scale: 1.06,
      child: child,
    );
  }

  /// Summary figures shown on the wallet page (shared by every layout).
  List<_WalletMetric> _walletMetrics(WalletProvider provider) {
    final transactions = provider.filteredTransactionHistory;
    final totalRevenue = transactions
        .where((tx) => tx.action?.toLowerCase() == "credit")
        .fold<double>(0, (sum, tx) => sum + (tx.amount ?? 0));
    final pendingAmount = transactions
        .where((tx) => (tx.status ?? '').toLowerCase().contains('pending'))
        .fold<double>(0, (sum, tx) => sum + (tx.amount ?? 0));
    final withdrawAmount = transactions
        .where((tx) => tx.action?.toLowerCase() != "credit")
        .fold<double>(0, (sum, tx) => sum + (tx.amount ?? 0));

    return [
      _WalletMetric(
        label: 'Wallet Balance',
        // Unknown until the backend balance has loaded (never a fake 0).
        value: provider.balanceLoaded ? _money(provider.walletBalance) : '₹ --',
        icon: Icons.account_balance_wallet,
      ),
      _WalletMetric(
        label: 'Total Revenue',
        value: _money(totalRevenue),
        icon: Icons.trending_up,
      ),
      _WalletMetric(
        label: 'Pending Amount',
        value: _money(pendingAmount),
        icon: Icons.schedule,
      ),
      _WalletMetric(
        label: 'Withdraw History',
        value: _money(withdrawAmount),
        icon: Icons.history,
      ),
    ];
  }

  SliverToBoxAdapter _buildWalletSummarySliver(
    ThemeData theme,
    WalletProvider provider,
  ) {
    final cards = _walletMetrics(provider);

    return SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: ResponsiveWidget.isDesktop(context)
              ? 200
              : ResponsiveWidget.isTablet(context)
                  ? 80
                  : 16,
          vertical: 16,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth > 900 ? 4 : 2;
            return GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: cards.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: columns == 4 ? 2.25 : 2.6,
              ),
              itemBuilder: (context, index) {
                final item = cards[index];
                return OttTvFocus(
                  focusNode: _metricFocusNodes[index],
                  borderRadius: 14,
                  scale: 1.04,
                  alignment: 0.25,
                  semanticLabel: '${item.label} ${item.value}',
                  onTap: () {},
                  onKeyEvent: (node, event) {
                    if (event is! KeyDownEvent) return KeyEventResult.ignored;
                    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                      if (index < 2 && columns == 2) {
                        _metricFocusNodes[index + 2].requestFocus();
                        return KeyEventResult.handled;
                      }
                      // Next stop: the Completed / In Progress tabs.
                      _tabFocusNodes[_tab].requestFocus();
                      return KeyEventResult.handled;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                      if (index >= 2 && columns == 2) {
                        _metricFocusNodes[index - 2].requestFocus();
                        return KeyEventResult.handled;
                      }
                      _rechargeButtonFocusNode.requestFocus();
                      return KeyEventResult.handled;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
                        (index % columns == 0)) {
                      final moved =
                          node.focusInDirection(TraversalDirection.left);
                      if (moved) return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: theme.cardColor,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: theme.canvasColor.withValues(alpha: 0.08),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(item.icon, color: theme.primaryColor, size: 28),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                item.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: theme.canvasColor
                                      .withValues(alpha: 0.68),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                item.value,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: theme.canvasColor,
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _buildWithdrawHistorySliver(
    ThemeData theme,
    WalletProvider provider,
    double horizontal,
  ) {
    final withdrawList = provider.filteredTransactionHistory
        .where((tx) => tx.action?.toLowerCase() != "credit")
        .toList();

    if (withdrawList.isEmpty) {
      return SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: horizontal),
        sliver: const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text("No withdraw transactions"),
          ),
        ),
      );
    }

    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: horizontal),
      sliver: SliverList.separated(
        itemCount: withdrawList.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (_, i) {
          final withdrawNode = _getWithdrawFocusNode(i);
          return _tvTransactionFocus(
            withdrawList[i],
            _plainTransactionTile(theme, withdrawList[i]),
            focusNode: withdrawNode,
            alignment: 0.35,
            onMoveDown: () {
              if (i + 1 < withdrawList.length) {
                _getWithdrawFocusNode(i + 1).requestFocus();
              }
            },
            onMoveUp: () {
              if (i - 1 >= 0) {
                _getWithdrawFocusNode(i - 1).requestFocus();
              } else {
                final txList = provider.filteredTransactionHistory;
                if (txList.isNotEmpty) {
                  _getTransactionFocusNode(txList.length - 1).requestFocus();
                } else {
                  _tabFocusNodes[_tab].requestFocus();
                }
              }
            },
          );
        },
      ),
    );
  }

  Widget _tvTransactionFocus(
    Transactions tx,
    Widget child, {
    FocusNode? focusNode,
    double? alignment,
    VoidCallback? onMoveDown,
    VoidCallback? onMoveUp,
  }) {
    if (ResponsiveWidget.isMobile(context)) return child;
    return OttTvFocus(
      focusNode: focusNode,
      borderRadius: 14,
      scale: 1.02,
      alignment: alignment,
      semanticLabel: '${tx.status ?? 'Transaction'} ${tx.amount ?? 0}',
      onTap: () {},
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
            onMoveDown != null) {
          onMoveDown();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
            onMoveUp != null) {
          onMoveUp();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          final moved = node.focusInDirection(TraversalDirection.left);
          if (moved) return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: child,
    );
  }

  Widget _plainTransactionTile(ThemeData theme, Transactions tx) {
    final isCredit = tx.action?.toLowerCase() == "credit";
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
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
            foregroundColor: isCredit ? Colors.green : Colors.red,
            child: const Text(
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
                        DateFormat('dd MMM yyyy • hh:mm a').format(
                          DateTime.fromMillisecondsSinceEpoch(tx.date ?? 0),
                        ),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.canvasColor.withValues(alpha: 0.6),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  tx.reason?.toString() ?? "",
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.canvasColor.withValues(alpha: 0.6),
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
  }

  String _money(double value) => '₹ ${value.toStringAsFixed(0)}';

  Future<void> _submitRecharge({
    required WalletProvider provider,
    required TextEditingController controller,
    required BuildContext dialogContext,
    required BuildContext pageContext,
    required ValueChanged<bool> setProcessing,
  }) async {
    // In-flight guard: a repeated Select press must not open a second
    // checkout.
    if (_rechargeInFlight) return;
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

    _rechargeInFlight = true;
    final Object? paymentResult;
    try {
      setProcessing(true);
      Navigator.pop(dialogContext);

      paymentResult = await Navigator.push(
        pageContext,
        MaterialPageRoute(
          builder: (_) => PaymentPage(amount: amt),
        ),
      );
    } finally {
      _rechargeInFlight = false;
    }

    if (!mounted) return;
    // Back pressed before checkout opened: nothing was paid.
    if (paymentResult == null) return;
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
            fontSize: 36,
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
          fontSize: 36,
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

  // ---------------- Android TV ----------------

  /// Android TV wallet (in-tab, right of the nav rail): balance, Recharge and
  /// the summary figures in a panel on the left; the Completed / In Progress
  /// tabs with the transaction + withdraw history or the local recharge
  /// attempts on the right. Same provider data and the same recharge flow
  /// ([_showBuyDialog] → [_submitRecharge]) as the other layouts.
  Widget _buildTv(BuildContext context) {
    final theme = Theme.of(context);
    final lang = AppLocalizations.of(context)!;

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
          child: Consumer<WalletProvider>(
            builder: (_, provider, __) {
              final transactions = provider.filteredTransactionHistory;
              final withdrawList = transactions
                  .where((tx) => tx.action?.toLowerCase() != "credit")
                  .toList();

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(lang.wallet, style: TvDesign.pageTitle(theme)),
                  const SizedBox(height: 14),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 300,
                          child: SingleChildScrollView(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _buildTvBalancePanel(theme, lang, provider),
                                // Balance error, outside the balance card.
                                if (provider.balanceError != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 12),
                                    child: Card(
                                      key: const ValueKey(
                                          'wallet-balance-error'),
                                      margin: EdgeInsets.zero,
                                      child: ApiErrorView(
                                        compact: true,
                                        failure: provider.balanceError!,
                                        onRetry: () => unawaited(
                                            _retryWallet(provider)),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: _buildTvHistoryPanel(
                            theme,
                            lang,
                            provider,
                            transactions,
                            withdrawList,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  BoxDecoration _tvPanelDecoration(ThemeData theme) => BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(TvDesign.panelRadius),
        border: Border.all(color: theme.canvasColor.withValues(alpha: 0.06)),
      );

  Widget _buildTvBalancePanel(
    ThemeData theme,
    AppLocalizations lang,
    WalletProvider provider,
  ) {
    final metrics = _walletMetrics(provider);
    const amountStyle = TextStyle(
      color: Colors.white,
      fontSize: 24,
      fontWeight: FontWeight.w800,
    );

    final Widget amount;
    if (provider.balanceLoaded) {
      amount = FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text(
          "₹ ${provider.walletBalance.toStringAsFixed(1)}",
          key: const ValueKey('wallet-balance-amount'),
          maxLines: 1,
          style: amountStyle,
        ),
      );
    } else if (provider.balanceError != null) {
      amount = const Text(
        '₹ --',
        key: ValueKey('wallet-balance-unknown'),
        style: amountStyle,
      );
    } else {
      amount = const Padding(
        padding: EdgeInsets.symmetric(vertical: 6),
        child: SizedBox(
          key: ValueKey('wallet-balance-loading'),
          width: 18,
          height: 18,
          child:
              CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _tvPanelDecoration(theme),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
            decoration: BoxDecoration(
              color: theme.primaryColor,
              borderRadius: BorderRadius.circular(TvDesign.cardRadius),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.account_balance_wallet,
                  size: 30,
                  color: Colors.white54,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        // A kept balance after a failed refresh is labelled
                        // so.
                        provider.balanceLoaded && provider.balanceError != null
                            ? lang.walletLastUpdatedBalance
                            : lang.availableBalance,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      amount,
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 36,
            child: ElevatedButton.icon(
              focusNode: _rechargeButtonFocusNode,
              autofocus: true,
              style: ElevatedButton.styleFrom(
                backgroundColor: theme.primaryColor,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: _showBuyDialog,
              icon: const Icon(Icons.add, size: 18),
              label: Text(
                lang.rechargeWallet,
                style:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
              ),
            ),
          ),
          const SizedBox(height: 14),
          for (var i = 1; i < metrics.length; i++) ...[
            if (i > 1) const SizedBox(height: 8),
            _tvMetricRow(theme, metrics[i]),
          ],
        ],
      ),
    );
  }

  Widget _tvMetricRow(ThemeData theme, _WalletMetric item) {
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(item.icon, size: 16, color: theme.primaryColor),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.canvasColor.withValues(alpha: 0.68),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            item.value,
            style: TextStyle(
              color: theme.canvasColor,
              fontSize: 13,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  /// Android TV Completed / In Progress chip: a remote focus stop; OK
  /// switches the tab.
  Widget _tvTabChip(
    ThemeData theme, {
    required int index,
    required String label,
    required String semanticLabel,
    required Key key,
  }) {
    final selected = _tab == index;
    return OttTvFocus(
      key: key,
      borderRadius: 16,
      scale: 1.04,
      semanticLabel: semanticLabel,
      onTap: () => _selectTab(index),
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? theme.primaryColor : theme.scaffoldBackgroundColor,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected
                ? theme.primaryColor
                : theme.canvasColor.withValues(alpha: 0.12),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.white : theme.canvasColor,
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _buildTvHistoryPanel(
    ThemeData theme,
    AppLocalizations lang,
    WalletProvider provider,
    List<Transactions> transactions,
    List<Transactions> withdrawList,
  ) {
    final muted = theme.canvasColor.withValues(alpha: 0.62);
    Widget emptyLine(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 14),
          child: Text(text, style: TextStyle(color: muted, fontSize: 12)),
        );

    final activeCount = _pending.activeCount;
    final tabs = Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
      child: Wrap(
        key: const ValueKey('wallet-tabs'),
        spacing: 8,
        runSpacing: 8,
        children: [
          _tvTabChip(
            theme,
            key: const ValueKey('wallet-tab-completed'),
            index: 0,
            label: lang.walletTabCompleted,
            semanticLabel: lang.walletCompletedTransactions,
          ),
          _tvTabChip(
            theme,
            key: const ValueKey('wallet-tab-in-progress'),
            index: 1,
            label: activeCount > 0
                ? lang.walletTabInProgressCount(activeCount)
                : lang.walletTabInProgress,
            semanticLabel: activeCount > 0
                ? '${lang.walletInProgressTransactions}, '
                    '${lang.walletPendingCountLabel(activeCount)}'
                : lang.walletInProgressTransactions,
          ),
        ],
      ),
    );

    // Flattened so the list stays lazy even for long histories.
    final rows = <Widget>[tabs];
    if (_tab == 1) {
      // In Progress: local recharge attempts (Check status etc.).
      rows.add(
        PendingRechargeSection(
          controller: _pending,
          reconcileOnOpen: false,
          onCredited: () => unawaited(provider.onPaymentVerified()),
        ),
      );
    } else {
      final confirmed = _pending.confirmedNotInHistory(
        backendHistoryIds: {
          for (final tx in provider.transactionHistory)
            if (tx.id != null) tx.id.toString(),
        },
        historyLoaded: provider.historyLoaded,
      );
      rows.add(
        TvSectionHeader(
          lang.transactionHistory,
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        ),
      );
      if (confirmed.isNotEmpty) {
        rows.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: ConfirmedRechargeList(items: confirmed),
          ),
        );
      }
      if (transactions.isEmpty &&
          !provider.historyLoaded &&
          provider.historyError == null) {
        // Not loaded yet (or retrying): loader, never "No transactions".
        rows.add(
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(child: CircularProgressIndicator()),
          ),
        );
      } else if (transactions.isEmpty && provider.historyError != null) {
        // Failed with nothing to show: the real error and Try Again (not
        // repeated when the balance banner already shows the same reason).
        rows.add(
          _sameFailure(provider)
              ? emptyLine(lang.apiErrTitle)
              : ApiErrorView(
                  compact: true,
                  failure: provider.historyError!,
                  onRetry: () => unawaited(provider.retryHistory()),
                ),
        );
      } else {
        if (provider.historyError != null && !_sameFailure(provider)) {
          // Failed refresh: loaded history stays; non-blocking notice.
          rows.add(
            ApiErrorView(
              compact: true,
              failure: provider.historyError!,
              onRetry: () => unawaited(provider.retryHistory()),
            ),
          );
        }
        if (transactions.isEmpty) {
          rows.add(emptyLine(lang.walletNoCompletedTransactions));
        }
        for (final tx in transactions) {
          rows.add(_tvTransactionItem(theme, tx));
        }
      }
      rows.add(
        const TvSectionHeader(
          "Withdraw History",
          padding: EdgeInsets.fromLTRB(4, 10, 4, 8),
        ),
      );
      if (withdrawList.isEmpty) rows.add(emptyLine("No withdraw transactions"));
      for (final tx in withdrawList) {
        rows.add(_tvTransactionItem(theme, tx));
      }
    }

    return Container(
      decoration: _tvPanelDecoration(theme),
      clipBehavior: Clip.antiAlias,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
        itemCount: rows.length,
        itemBuilder: (_, i) => rows[i],
      ),
    );
  }

  Widget _tvTransactionItem(ThemeData theme, Transactions tx) {
    final isCredit = tx.action?.toLowerCase() == "credit";
    final amountColor = isCredit ? Colors.green : Colors.red;
    final reason = tx.reason?.toString().trim() ?? "";
    final date = DateFormat('dd MMM yyyy • hh:mm a').format(
      DateTime.fromMillisecondsSinceEpoch(tx.date ?? 0),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      // Rows carry no action; they are focus stops so the remote can scroll
      // through the history (as in the existing tablet/TV layout).
      child: OttTvFocus(
        onTap: () {},
        borderRadius: 8,
        scale: 1.0,
        semanticLabel: '${tx.status ?? 'Transaction'} ${tx.amount ?? 0}',
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              CircleAvatar(
                radius: 13,
                backgroundColor: theme.cardColor,
                foregroundColor: amountColor,
                child: const Text(
                  '₹',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tx.status ?? "",
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: theme.canvasColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      reason.isEmpty ? date : '$date  ·  $reason',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TvDesign.caption(theme),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Text(
                "${isCredit ? "+" : "-"}${tx.amount?.toStringAsFixed(0) ?? "0"}",
                style: TextStyle(
                  color: amountColor,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WalletMetric {
  const _WalletMetric({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;
}

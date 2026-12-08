import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/core/services/WalletService.dart';
import 'package:ott/app/pages/wallet%20page/WalletPage.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/app/widgets/content_type_chip.dart';
import 'package:ott/data/models/response/getWalletAmount.dart';
import 'package:ott/data/models/response/walletHistory.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Backend wallet answers for the page (mocked; no network).
class _Wallet extends WalletService {
  _Wallet({this.history, this.historyError});

  static const double balance = 83.40;
  final List<Transactions>? history;
  final Object? historyError;
  final Completer<void> historyGate = Completer<void>()..complete();

  @override
  Future<GetWalletAmountResponse> getBalance() async => GetWalletAmountResponse(
      success: true, message: 'ok', data: Wallet(balance: balance));

  int historyCalls = 0;

  @override
  Future<WalletHistory> getTransactionHistory() async {
    historyCalls++;
    await historyGate.future;
    if (historyError != null) throw historyError!;
    return WalletHistory(success: true, message: 'ok', data: history ?? []);
  }
}

PendingRazorpayVerification _attempt(
  String localId, {
  String orderId = '',
  required PendingVerificationState state,
  String? lastOutcome,
  int userId = 7,
}) =>
    PendingRazorpayVerification(
      localId: localId,
      orderId: orderId,
      amountPaise: 100,
      userId: userId,
      plan: 0,
      createdAt: DateTime.utc(2026, 12, 8, 10),
      state: state,
      lastOutcome: lastOutcome,
      // Already checked: recovery leaves closed attempts alone.
      lastCheckedAt: DateTime.utc(2026, 12, 8, 10, 5),
    );

Future<WalletProvider> _pump(
  WidgetTester t,
  WalletService service, {
  Brightness brightness = Brightness.light,
  Size size = const Size(390, 900),
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final wallet = WalletProvider(walletService: service);
  await t.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<ThemeProvider>(
          create: (_) =>
              ThemeProvider(isDark: brightness == Brightness.dark)),
      ChangeNotifierProvider<WalletProvider>.value(value: wallet),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: WalletPage(
        // One service per test (the app-wide instance cannot be shared
        // across widget tests). No token: recovery makes no network call.
        verificationService: RazorpayWalletVerificationService(
          hasAuthToken: () async => false,
          currentUserId: () async => 7,
          followUpDelays: const [],
        ),
      ),
    ),
  ));
  return wallet;
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 20; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUp(() async {
    // Signed in as user 7 without a token: recovery makes no network call.
    SharedPreferences.setMockInitialValues({
      'loggedUser': jsonEncode({'id': 7}),
    });
    FlutterSecureStorage.setMockInitialValues({});
    RazorpayWalletVerificationService.debugPlatformOverride = true;
  });
  tearDown(
      () => RazorpayWalletVerificationService.debugPlatformOverride = null);

  for (final brightness in Brightness.values) {
    testWidgets('tabs, pending count, sections and balance ($brightness)',
        (t) async {
      final store = PendingRazorpayVerificationStore();
      await store.upsert(_attempt('rcg_proc',
          orderId: 'order_proc',
          state: PendingVerificationState.awaitingCallback,
          lastOutcome: checkoutClosedOutcome));
      await store.upsert(_attempt('rcg_review',
          orderId: 'order_review',
          state: PendingVerificationState.needsReconciliation));
      await store.upsert(_attempt('rcg_cancel',
          orderId: 'order_cancel', state: PendingVerificationState.cancelled));
      await store.upsert(_attempt('rcg_fail',
          orderId: 'order_fail', state: PendingVerificationState.failed));
      await store.upsert(_attempt('rcg_other',
          orderId: 'order_other',
          state: PendingVerificationState.awaitingCallback,
          lastOutcome: checkoutClosedOutcome,
          userId: 99));

      await _pump(
          t,
          _Wallet(history: [
            Transactions(
                id: 1,
                amount: 50,
                status: 'Wallet Recharge',
                action: 'credit',
                reason: 'Razorpay',
                date: 1796700000000),
            Transactions(
                id: 2,
                amount: 20,
                status: 'Movie Purchase',
                action: 'debit',
                reason: 'Movie',
                date: 1796700000000),
          ]),
          brightness: brightness);
      await _settle(t);

      // Balance is the backend balance only (pending ₹1 never added).
      expect(find.text('₹ 83.40'), findsOneWidget);
      // Home page chips; Completed selected by default.
      final chips = t.widgetList<ContentTypeChip>(find.byType(ContentTypeChip));
      expect(chips.map((c) => (c.label, c.selected)), [
        ('Completed', true),
        // Active only: Processing + Under Review (not Cancelled/Failed, not
        // another user's attempt).
        ('In Progress (2)', false),
      ]);
      expect(find.text('Transaction History'), findsNothing);

      // Completed tab: backend history, credit and debit.
      expect(find.text('Wallet Recharge'), findsOneWidget);
      expect(find.text('Movie Purchase'), findsOneWidget);
      expect(find.text('+₹ 50.00'), findsOneWidget);
      expect(find.text('-₹ 20.00'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('wallet-tab-in-progress')));
      await _settle(t);
      expect(
          t
              .widget<ContentTypeChip>(
                  find.byKey(const ValueKey('wallet-tab-in-progress')))
              .selected,
          isTrue);
      expect(find.text('Active Payments'), findsOneWidget);
      expect(find.text('Previous Attempts'), findsOneWidget);
      expect(find.text('Processing'), findsOneWidget);
      expect(find.text('Under Review'), findsOneWidget);
      await t.scrollUntilVisible(find.text('Failed'), 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('Cancelled'), findsOneWidget);
      expect(find.text('Failed'), findsOneWidget);
      expect(find.byKey(const ValueKey('pending-recharge-rcg_other')),
          findsNothing,
          reason: "another customer's attempt is never shown");
      expect(t.takeException(), isNull);
    });
  }

  for (final width in [320.0, 390.0, 600.0]) {
    testWidgets('tabs centred as one group (${width.toInt()} px)', (t) async {
      await _pump(t, _Wallet(), size: Size(width, 800));
      await _settle(t);
      final a = t.getRect(find.byKey(const ValueKey('wallet-tab-completed')));
      final b =
          t.getRect(find.byKey(const ValueKey('wallet-tab-in-progress')));
      // Each line of chips has equal free space on both sides (the test
      // font is wider than the app's, so narrow screens may wrap).
      final lines = a.top == b.top
          ? [a.expandToInclude(b)]
          : [a, b];
      for (final line in lines) {
        expect((line.left - (width - line.right)).abs(), lessThan(1.0));
        expect(line.width, lessThan(width - 32), reason: 'not stretched');
      }
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('small screen (320 px): tabs fit without overflow', (t) async {
    await _pump(t, _Wallet(), size: const Size(320, 640));
    await _settle(t);
    expect(find.text('Completed'), findsOneWidget);
    expect(find.text('In Progress'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('Completed: empty only after a successful empty answer',
      (t) async {
    await _pump(t, _Wallet(history: const []));
    await _settle(t);
    expect(find.text('No Completed Transactions'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('wallet-tab-in-progress')));
    await _settle(t);
    expect(find.text('No Payments In Progress'), findsOneWidget);
    expect(find.text('Previous Attempts'), findsNothing);
  });

  testWidgets('Completed: history failure shows the error, not empty',
      (t) async {
    await _pump(
        t,
        _Wallet(
            historyError: const ApiException(
                ApiFailure(kind: ApiErrorKind.serviceUnavailable))));
    await _settle(t);
    expect(find.text('No Completed Transactions'), findsNothing);
    expect(find.text('The service is temporarily unavailable. Please try '
        'again later.'), findsOneWidget);
    expect(find.text('Try Again'), findsOneWidget);
  });

  testWidgets('switching tabs: no reload, no payment pop-up, data kept',
      (t) async {
    final wallet = _Wallet(history: [
      Transactions(id: 1, amount: 5, status: 'Wallet Recharge', action: 'credit'),
    ]);
    await _pump(t, wallet);
    await _settle(t);
    expect(wallet.historyCalls, 1);
    for (var i = 0; i < 3; i++) {
      await t.tap(find.byKey(const ValueKey('wallet-tab-in-progress')));
      await _settle(t);
      await t.tap(find.byKey(const ValueKey('wallet-tab-completed')));
      await _settle(t);
    }
    expect(wallet.historyCalls, 1, reason: 'tab switches never refetch');
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Wallet Recharge'), findsOneWidget);
    expect(find.text('₹ 83.40'), findsOneWidget);
  });
}

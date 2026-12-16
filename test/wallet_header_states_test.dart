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
import 'package:ott/data/models/response/getWalletAmount.dart';
import 'package:ott/data/models/response/walletHistory.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:ott/l10n/app_localizations_en.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Scripted wallet backend (mocked; no network).
class _Wallet extends WalletService {
  /// Next balance answers: a double, an error to throw, or a Completer.
  final List<Object> balances = [];
  final List<Object> histories = [];

  @override
  Future<GetWalletAmountResponse> getBalance() async {
    final next = balances.isEmpty ? 83.40 : balances.removeAt(0);
    if (next is Completer<double>) {
      return GetWalletAmountResponse(
          success: true, data: Wallet(balance: await next.future));
    }
    if (next is double) {
      return GetWalletAmountResponse(success: true, data: Wallet(balance: next));
    }
    throw next;
  }

  @override
  Future<WalletHistory> getTransactionHistory() async {
    final next = histories.isEmpty ? 'ok' : histories.removeAt(0);
    if (next == 'ok') {
      return WalletHistory(success: true, data: [
        Transactions(
            id: 1, amount: 5, status: 'Wallet Recharge', action: 'credit'),
      ]);
    }
    throw next;
  }
}

const _offline = ApiException(ApiFailure(kind: ApiErrorKind.noInternet));
const _server = ApiException(ApiFailure(kind: ApiErrorKind.serverError));

Future<WalletProvider> _pump(WidgetTester t, _Wallet backend,
    {int userId = 7, Brightness brightness = Brightness.light}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  t.view.padding = const FakeViewPadding(top: 47);
  addTearDown(t.view.reset);
  final wallet = WalletProvider(
      walletService: backend, currentUserId: () async => userId);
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
      // Opened from another screen, as in the app (back button shown).
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => WalletPage(
                verificationService: RazorpayWalletVerificationService(
                  hasAuthToken: () async => false,
                  currentUserId: () async => userId,
                  followUpDelays: const [],
                ),
              ),
            )),
            child: const Text('open wallet'),
          ),
        ),
      ),
    ),
  ));
  await t.tap(find.text('open wallet'));
  await t.pump();
  return wallet;
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 20; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

/// Header geometry: slot, label and button positions plus the header box.
List<Object> _layout(WidgetTester t) {
  final label = t.getRect(find.byKey(const ValueKey('wallet-balance-label')));
  return [
    t.getRect(find.byKey(const ValueKey('wallet-balance-slot'))),
    // The label text may change ("Last Updated Balance"): same line, centred.
    (label.center.dx, label.top, label.bottom),
    t.getRect(find.text('Recharge Wallet')),
    t.getRect(find.byType(FlexibleSpaceBar)),
  ];
}

void main() {
  final lang = AppLocalizationsEn();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'loggedUser': jsonEncode({'id': 7}),
    });
    FlutterSecureStorage.setMockInitialValues({});
    RazorpayWalletVerificationService.debugPlatformOverride = true;
  });
  tearDown(
      () => RazorpayWalletVerificationService.debugPlatformOverride = null);

  for (final brightness in Brightness.values) {
    testWidgets(
        'loading, success and error keep the same header layout ($brightness)',
        (t) async {
      final gate = Completer<double>();
      final backend = _Wallet()..balances.addAll([gate, _server]);
      final wallet = await _pump(t, backend, brightness: brightness);
      await _settle(t);

      // Loading: small loader in the amount slot.
      expect(find.byKey(const ValueKey('wallet-balance-loading')),
          findsOneWidget);
      final loading = _layout(t);

      gate.complete(83.40);
      await _settle(t);
      expect(find.text('₹ 83.40'), findsOneWidget);
      expect(find.text('Available Balance'), findsOneWidget);
      expect(_layout(t), loading, reason: 'success: nothing moved');

      // A later refresh fails: last balance kept and labelled.
      await wallet.getBalance();
      await _settle(t);
      expect(find.text('₹ 83.40'), findsOneWidget);
      expect(find.text('Last Updated Balance'), findsOneWidget);
      expect(_layout(t), loading, reason: 'error: nothing moved');

      // The message is outside the red header, with Try Again.
      final banner = find.byKey(const ValueKey('wallet-balance-error'));
      expect(
          find.descendant(of: banner, matching: find.text(lang.apiErrServer)),
          findsOneWidget);
      expect(t.getRect(banner).top,
          greaterThanOrEqualTo(t.getRect(find.byType(FlexibleSpaceBar)).bottom));
      expect(t.takeException(), isNull);
    });
  }

  for (final (name, error, message) in [
    ('timeout', TimeoutException('slow') as Object, lang.apiErrTimeout),
    ('server failure', _server as Object, lang.apiErrServer),
    ('no internet', _offline as Object, lang.apiErrNoInternet),
  ]) {
    testWidgets('first load fails ($name): ₹ --, message below, aligned',
        (t) async {
      final backend = _Wallet()..balances.add(error);
      await _pump(t, backend);
      await _settle(t);
      expect(find.text('₹ --'), findsOneWidget);
      expect(find.text('Available Balance'), findsOneWidget);
      // The header holds no error text and does not overlap the status bar
      // or the back button.
      final header = find.byType(FlexibleSpaceBar);
      expect(find.descendant(of: header, matching: find.text(message)),
          findsNothing);
      expect(find.descendant(of: header, matching: find.text('Try Again')),
          findsNothing);
      final slot = t.getRect(find.byKey(const ValueKey('wallet-balance-slot')));
      expect(slot.top, greaterThanOrEqualTo(47), reason: 'below status bar');
      final back = t.getRect(find.byType(BackButton));
      expect(slot.overlaps(back), isFalse);
      expect(find.text(message), findsOneWidget, reason: 'shown once');
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('both APIs fail for the same reason: one message, Try Again '
      'retries both', (t) async {
    final backend = _Wallet()
      ..balances.addAll([_offline, 50.0])
      ..histories.addAll([_offline, 'ok']);
    await _pump(t, backend);
    await _settle(t);
    expect(find.text(lang.apiErrNoInternet), findsOneWidget,
        reason: 'not duplicated in the Completed tab');
    expect(find.byKey(const ValueKey('wallet-history-unavailable')),
        findsOneWidget);
    await t.tap(find.text('Try Again'));
    await _settle(t);
    expect(find.text('₹ 50.00'), findsOneWidget);
    expect(find.text('Wallet Recharge'), findsOneWidget);
    expect(find.text(lang.apiErrNoInternet), findsNothing);
  });

  testWidgets('pending recharges stay visible while the wallet APIs fail',
      (t) async {
    await PendingRazorpayVerificationStore().upsert(PendingRazorpayVerification(
      localId: 'rcg_keep',
      orderId: 'order_keep',
      amountPaise: 100,
      userId: 7,
      plan: 0,
      createdAt: DateTime.utc(2026, 12, 8, 10),
      state: PendingVerificationState.awaitingCallback,
      lastOutcome: checkoutClosedOutcome,
      lastCheckedAt: DateTime.utc(2026, 12, 8, 10, 5),
    ));
    final backend = _Wallet()
      ..balances.add(_offline)
      ..histories.add(_offline);
    await _pump(t, backend);
    await _settle(t);
    await t.tap(find.byKey(const ValueKey('wallet-tab-in-progress')));
    await _settle(t);
    expect(find.byKey(const ValueKey('pending-recharge-rcg_keep')),
        findsOneWidget);
  });

  test('another account: previous balance and history are dropped', () async {
    var user = 7;
    final backend = _Wallet()
      ..balances.addAll([83.40, _server]);
    final wallet = WalletProvider(
        walletService: backend, currentUserId: () async => user);
    await wallet.getBalance();
    await wallet.getTransactionHistory();
    expect(wallet.balanceLoaded, isTrue);
    user = 8; // logged in as someone else
    await wallet.getBalance(); // fails
    expect(wallet.balanceLoaded, isFalse,
        reason: "never label another customer's balance as last updated");
    expect(wallet.walletBalance, 0);
    expect(wallet.transactionHistory, isEmpty);
    expect(wallet.historyLoaded, isFalse);
  });
}

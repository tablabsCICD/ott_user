// iOS wallet page (final_iOS): the final_ott compact header, wallet API
// states and Completed / In Progress tabs, with Apple In-App Purchase
// recharge attempts in place of Razorpay ones. Mocked backend and StoreKit.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/services/AppleIapService.dart';
import 'package:ott/app/core/services/WalletService.dart';
import 'package:ott/app/core/services/apple_iap_pending_store.dart';
import 'package:ott/app/pages/wallet%20page/WalletPage.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/data/models/response/getWalletAmount.dart';
import 'package:ott/data/models/response/walletHistory.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:ott/l10n/app_localizations_en.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Scripted wallet backend (balance / history; Apple calls are counted).
class _Wallet extends WalletService {
  final List<Object> balances = [];
  final List<Object> histories = [];
  final List<String> appleCalls = [];
  int balanceCalls = 0;
  int historyCalls = 0;

  @override
  Future<GetWalletAmountResponse> getBalance() async {
    balanceCalls++;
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
    historyCalls++;
    final next = histories.isEmpty ? 'ok' : histories.removeAt(0);
    if (next == 'ok') {
      return WalletHistory(success: true, data: [
        Transactions(
            id: 1, amount: 5, status: 'Wallet Recharge', action: 'credit'),
      ]);
    }
    throw next;
  }

  @override
  Future<AppleIapWalletVerificationResult> getAppleIapTransactionStatus(
      String transactionId) async {
    appleCalls.add('status:$transactionId');
    throw const AppleIapVerificationException('offline',
        reason: 'network', isTransient: true);
  }
}

class _Iap implements InAppPurchase {
  final _stream = StreamController<List<PurchaseDetails>>.broadcast();

  @override
  Stream<List<PurchaseDetails>> get purchaseStream => _stream.stream;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<ProductDetailsResponse> queryProductDetails(Set<String> ids) async =>
      ProductDetailsResponse(productDetails: const [], notFoundIDs: const []);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _offline = ApiException(ApiFailure(kind: ApiErrorKind.noInternet));
const _server = ApiException(ApiFailure(kind: ApiErrorKind.serverError));
const _product = 'com.filmytell.wallet.199';

class _Env {
  final int userId = 7;
  final storage = MemoryAppleIapKeyValueStore();
  final backend = _Wallet();
  late final store = AppleIapPendingStore(storage: storage);
  late final AppleIapService iap = AppleIapService(
    inAppPurchase: _Iap(),
    walletService: backend,
    pendingStore: store,
    unfinishedTransactions: () async => throw Exception('no StoreKit'),
    connectivityChanges: () => const Stream.empty(),
    currentUserId: () async => userId,
    clock: () => DateTime(2026, 12, 9, 10),
    isStoreKit2: () => true,
    sessionChanges: ValueNotifier<int>(0),
    isOnline: () async => false,
  );

  Future<void> attempt(String localId, AppleRechargeStage stage,
      {String? transactionId, int? walletHistoryId, double? credited}) {
    final at = DateTime(2026, 12, 9, 9, 30);
    return store.saveAttempt(AppleRechargeAttempt(
      localId: localId,
      userId: userId,
      productId: _product,
      walletAmount: 199,
      createdAt: at,
      updatedAt: at,
      stage: stage,
      transactionId: transactionId,
      walletHistoryId: walletHistoryId,
      creditedAmount: credited,
    ));
  }
}

Future<WalletProvider> _pump(WidgetTester t, _Env env,
    {Brightness brightness = Brightness.light}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  t.view.padding = const FakeViewPadding(top: 47);
  addTearDown(t.view.reset);
  final wallet = WalletProvider(
      walletService: env.backend, currentUserId: () async => env.userId);
  await t.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<ThemeProvider>(
          create: (_) =>
              ThemeProvider(isDark: brightness == Brightness.dark)),
      ChangeNotifierProvider<WalletProvider>.value(value: wallet),
      ChangeNotifierProvider<AppleIapService>.value(value: env.iap),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      // Opened from another screen, as in the app (back button shown).
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const WalletPage())),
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
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump(const Duration(milliseconds: 50));
  }
}

List<Object> _layout(WidgetTester t) {
  final label = t.getRect(find.byKey(const ValueKey('wallet-balance-label')));
  return [
    t.getRect(find.byKey(const ValueKey('wallet-balance-slot'))),
    (label.center.dx, label.top, label.bottom),
    t.getRect(find.text('Recharge Wallet')),
    t.getRect(find.byType(FlexibleSpaceBar)),
  ];
}

Future<void> _tearDown(WidgetTester t, _Env env) async {
  await t.pumpWidget(const SizedBox());
  env.iap.dispose();
}

void main() {
  final lang = AppLocalizationsEn();
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'loggedUser': jsonEncode({'id': 7}),
    });
    FlutterSecureStorage.setMockInitialValues({});
  });

  for (final brightness in Brightness.values) {
    testWidgets(
        'loading, success and error keep the same header layout ($brightness)',
        (t) async {
      final env = _Env();
      final gate = Completer<double>();
      env.backend.balances.addAll([gate, _server]);
      final wallet = await _pump(t, env, brightness: brightness);
      await _settle(t);
      expect(find.byKey(const ValueKey('wallet-balance-loading')),
          findsOneWidget);
      final loading = _layout(t);

      gate.complete(83.40);
      await _settle(t);
      expect(find.text('₹ 83.40'), findsOneWidget);
      expect(find.text('Available Balance'), findsOneWidget);
      expect(_layout(t), loading, reason: 'success: nothing moved');

      await t.runAsync(wallet.getBalance); // a later refresh fails
      await _settle(t);
      expect(find.text('₹ 83.40'), findsOneWidget);
      expect(find.text('Last Updated Balance'), findsOneWidget);
      expect(_layout(t), loading, reason: 'error: nothing moved');
      final banner = find.byKey(const ValueKey('wallet-balance-error'));
      expect(
          find.descendant(of: banner, matching: find.text(lang.apiErrServer)),
          findsOneWidget);
      expect(t.getRect(banner).top,
          greaterThanOrEqualTo(t.getRect(find.byType(FlexibleSpaceBar)).bottom));
      expect(t.takeException(), isNull);
      await _tearDown(t, env);
    }, variant: ios);
  }

  for (final (name, error, message) in [
    ('timeout', TimeoutException('slow') as Object, lang.apiErrTimeout),
    ('server failure', _server as Object, lang.apiErrServer),
    ('no internet', _offline as Object, lang.apiErrNoInternet),
  ]) {
    testWidgets('first load fails ($name): ₹ --, message below, aligned',
        (t) async {
      final env = _Env();
      env.backend.balances.add(error);
      await _pump(t, env);
      await _settle(t);
      expect(find.text('₹ --'), findsOneWidget);
      final header = find.byType(FlexibleSpaceBar);
      expect(find.descendant(of: header, matching: find.text(message)),
          findsNothing);
      final slot = t.getRect(find.byKey(const ValueKey('wallet-balance-slot')));
      expect(slot.top, greaterThanOrEqualTo(47), reason: 'below status bar');
      expect(slot.overlaps(t.getRect(find.byType(BackButton))), isFalse);
      expect(find.text(message), findsOneWidget, reason: 'shown once');
      expect(t.takeException(), isNull);
      await _tearDown(t, env);
    }, variant: ios);
  }

  testWidgets('both APIs fail for the same reason: one message; Try Again '
      'retries both', (t) async {
    final env = _Env();
    env.backend
      ..balances.addAll([_offline, 50.0])
      ..histories.addAll([_offline, 'ok']);
    await _pump(t, env);
    await _settle(t);
    expect(find.text(lang.apiErrNoInternet), findsOneWidget);
    expect(find.byKey(const ValueKey('wallet-history-unavailable')),
        findsOneWidget);
    await t.tap(find.text('Try Again'));
    await _settle(t);
    expect(find.text('₹ 50.00'), findsOneWidget);
    expect(find.text('Wallet Recharge'), findsOneWidget);
    expect(find.text(lang.apiErrNoInternet), findsNothing);
    await _tearDown(t, env);
  }, variant: ios);

  testWidgets('tabs: Completed by default; In Progress shows the active '
      'count; switching makes no request and opens no dialog', (t) async {
    final env = _Env();
    await env.attempt('apl_a', AppleRechargeStage.paid, transactionId: '7001');
    await env.store.upsert(
        transactionId: '7001', productId: _product, ownerUserId: 7);
    await env.attempt('apl_b', AppleRechargeStage.cancelled);
    await _pump(t, env);
    await _settle(t);

    expect(find.text('Wallet Recharge'), findsOneWidget,
        reason: 'Completed tab: backend history');
    expect(find.text('In Progress (1)'), findsOneWidget,
        reason: 'one active payment; the cancelled one is not counted');
    final balanceCalls = env.backend.balanceCalls;
    final historyCalls = env.backend.historyCalls;

    await t.tap(find.byKey(const ValueKey('wallet-tab-in-progress')));
    await _settle(t);
    expect(find.text('Active Payments'), findsOneWidget);
    expect(find.byKey(const ValueKey('apple-recharge-apl_a')), findsOneWidget);
    expect(find.text('Previous Attempts'), findsOneWidget);
    expect(find.byKey(const ValueKey('apple-recharge-apl_b')), findsOneWidget);
    expect(find.text('Apple In-App Purchase'), findsNWidgets(2));
    expect(find.textContaining('Razorpay'), findsNothing);
    expect(find.text('Transaction reference: 7001'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);

    await t.tap(find.byKey(const ValueKey('wallet-tab-completed')));
    await _settle(t);
    expect(env.backend.balanceCalls, balanceCalls);
    expect(env.backend.historyCalls, historyCalls);
    expect(find.byType(AlertDialog), findsNothing);
    await _tearDown(t, env);
  }, variant: ios);

  testWidgets('no payments in progress: empty state, no count', (t) async {
    final env = _Env();
    await _pump(t, env);
    await _settle(t);
    expect(find.text('In Progress'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('wallet-tab-in-progress')));
    await _settle(t);
    expect(find.text('No Payments In Progress'), findsOneWidget);
    await _tearDown(t, env);
  }, variant: ios);

  testWidgets('Apple payments in progress stay visible while the wallet APIs '
      'fail', (t) async {
    final env = _Env();
    await env.attempt('apl_keep', AppleRechargeStage.paid,
        transactionId: '7002');
    await env.store.upsert(
        transactionId: '7002', productId: _product, ownerUserId: 7);
    env.backend
      ..balances.add(_offline)
      ..histories.add(_offline);
    await _pump(t, env);
    await _settle(t);
    await t.tap(find.byKey(const ValueKey('wallet-tab-in-progress')));
    await _settle(t);
    expect(find.byKey(const ValueKey('apple-recharge-apl_keep')),
        findsOneWidget);
    expect(find.text('Processing'), findsOneWidget);
    await _tearDown(t, env);
  }, variant: ios);

  testWidgets('a confirmed Apple credit is kept in Completed while the '
      'history is unavailable, and hidden once the history has it',
      (t) async {
    final env = _Env();
    await env.attempt('apl_ok', AppleRechargeStage.credited,
        transactionId: '7003', walletHistoryId: 1, credited: 139.3);
    env.backend.histories.add(_server);
    final wallet = await _pump(t, env);
    await _settle(t);
    expect(find.byKey(const ValueKey('apple-recharge-apl_ok')),
        findsOneWidget);
    expect(find.text('₹139.30'), findsOneWidget,
        reason: 'the backend-credited amount, not the pack');

    await t.runAsync(wallet.retryHistory); // history now has entry id 1
    await _settle(t);
    expect(find.byKey(const ValueKey('apple-recharge-apl_ok')), findsNothing);
    expect(find.text('Wallet Recharge'), findsOneWidget);
    await _tearDown(t, env);
  }, variant: ios);

  test('another account: previous balance and history are dropped', () async {
    var user = 7;
    final backend = _Wallet()..balances.addAll([83.40, _server]);
    final wallet = WalletProvider(
        walletService: backend, currentUserId: () async => user);
    await wallet.getBalance();
    await wallet.getTransactionHistory();
    expect(wallet.balanceLoaded, isTrue);
    user = 8;
    await wallet.getBalance();
    expect(wallet.balanceLoaded, isFalse);
    expect(wallet.walletBalance, 0);
    expect(wallet.transactionHistory, isEmpty);
  });
}

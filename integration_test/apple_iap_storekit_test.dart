// Apple IAP wallet recharge on the iOS simulator with REAL StoreKit (local
// StoreKit configuration ios/FilmytellTesting.storekit, driven through
// Apple's StoreKitTest by RunnerTests/FilmytellAppleIapIntegrationTests),
// the real in_app_purchase plugin, the real AppleIapService and the real
// wallet screens.
//
// The Filmytell backend is an in-memory TEST backend with an isolated test
// wallet: nothing is sent to filmytell.com, no production wallet is read or
// changed, and no money is involved (locally signed StoreKit transactions).
//
// Run (see APPLE_IAP_SIMULATOR_TEST_REPORT.md):
//   flutter build ios --config-only --simulator integration_test/apple_iap_storekit_test.dart
//   xcodebuild test -workspace ios/Runner.xcworkspace -scheme Runner \
//     -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
//     -only-testing:RunnerTests/FilmytellAppleIapIntegrationTests
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_storekit/store_kit_2_wrappers.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ott/app/core/services/AppleIapService.dart';
import 'package:ott/app/core/services/WalletService.dart';
import 'package:ott/app/core/services/apple_iap_pending_store.dart';
import 'package:ott/app/pages/wallet%20page/WalletPage.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/app/widgets/apple_recharge_history_section.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'package:ott/data/models/response/getWalletAmount.dart';
import 'package:ott/data/models/response/walletHistory.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';

const _channel = MethodChannel('filmytell.test/storekit');
const _userId = 7;
const _accountToken = 'a1b2c3d4-0000-4000-8000-00000000f17e';
const _p99 = 'com.filmytell.wallet.99';

Future<T?> _native<T>(String method, [Object? args]) =>
    _channel.invokeMethod<T>(method, args);

/// Isolated test backend: the same contract as the Filmytell Apple IAP API
/// (verify / status / retry, `walletCreditStatus`, `duplicate`,
/// `walletHistoryId`, 30% iOS deduction), with its own test wallet.
class _TestBackend extends WalletService {
  _TestBackend({required this.openingBalance}) : balance = openingBalance;

  final double openingBalance;
  double balance;
  final List<Transactions> history = [];

  /// transactionId -> wallet history ID of its single credit.
  final Map<String, int> credits = {};
  final List<String> calls = [];
  final List<Map<String, dynamic>> verifiedEvidence = [];

  /// Next verify / status outcomes: 'timeout', 'socket', 'http502',
  /// 'http503', 'http504', 'invalid', 'business', 'lost'.
  final List<String> verifyFailures = [];
  final List<String> statusFailures = [];
  int _historyId = 9000;

  int creditsFor(String transactionId) =>
      history.where((t) => t.reason == 'Apple IAP $transactionId').length;

  Never _fail(String mode) {
    switch (mode) {
      case 'timeout':
        throw TimeoutException('test backend timeout');
      case 'socket':
        throw const SocketException('test backend offline');
      case 'invalid':
        // An HTML error page from a proxy: not a JSON answer.
        throw const AppleIapVerificationException('invalid response',
            reason: 'http_502', isTransient: true, statusCode: 502);
      default:
        final code = int.parse(mode.replaceFirst('http', ''));
        throw AppleIapVerificationException('http $code',
            reason: 'http_$code', isTransient: true, statusCode: code);
    }
  }

  Map<String, dynamic> _payload(String jws) {
    final parts = jws.split('.');
    return jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))))
        as Map<String, dynamic>;
  }

  static double _catalog(String productId) =>
      double.parse(productId.split('.').last);

  AppleIapWalletVerificationResult _credited(String id, String productId,
      {required bool duplicate}) {
    final credited =
        double.parse((_catalog(productId) * 0.70).toStringAsFixed(2));
    return AppleIapWalletVerificationResult.fromBody({
      'transactionId': id,
      'productId': productId,
      'paymentStatus': 'VERIFIED',
      'walletCreditStatus': 'CREDITED',
      'walletHistoryId': credits[id],
      'creditedAmount': credited,
      'walletBalance': balance,
      'duplicate': duplicate,
      'success': true,
    }, fallbackTransactionId: id);
  }

  void _credit(String id, String productId) {
    if (credits.containsKey(id)) return; // idempotent
    final credited =
        double.parse((_catalog(productId) * 0.70).toStringAsFixed(2));
    balance = double.parse((balance + credited).toStringAsFixed(2));
    credits[id] = ++_historyId;
    history.add(Transactions(
      id: _historyId,
      amount: credited,
      action: 'credit',
      status: 'Wallet Recharge',
      reason: 'Apple IAP $id',
      date: DateTime.now().millisecondsSinceEpoch,
      requestedAmount: _catalog(productId),
      creditedAmount: credited,
      deductionAmount:
          double.parse((_catalog(productId) * 0.30).toStringAsFixed(2)),
      paymentGateway: 'APPLE',
      operatingSystem: 'IOS',
    ));
  }

  final Map<String, String> _products = {};

  @override
  Future<String> fetchAppleAccountToken() async {
    calls.add('account-token');
    return _accountToken;
  }

  @override
  Future<AppleIapWalletVerificationResult> verifyAppleIapPurchase({
    required String productId,
    required String transactionId,
    String? signedTransactionInfo,
    String? receiptData,
  }) async {
    calls.add('verify:$transactionId');
    final mode = verifyFailures.isEmpty ? null : verifyFailures.removeAt(0);
    if (mode != null && mode != 'lost' && mode != 'business') _fail(mode);
    if (mode == 'business') {
      // HTTP 200, success:false, no credit status.
      return AppleIapWalletVerificationResult.fromBody(
          {'success': false, 'message': 'Try again later'},
          fallbackTransactionId: transactionId);
    }
    // The signed StoreKit transaction must be for this purchase and this
    // customer (the backend verifies the same with Apple's signature).
    final jws = signedTransactionInfo ?? '';
    expect(jws.split('.'), hasLength(3), reason: 'signed transaction (JWS)');
    final payload = _payload(jws);
    expect('${payload['transactionId']}', transactionId);
    expect(payload['productId'], productId);
    expect(payload['appAccountToken'], _accountToken,
        reason: 'appAccountToken carried on the Apple transaction');
    verifiedEvidence.add(payload);
    _products[transactionId] = productId;
    final duplicate = credits.containsKey(transactionId);
    _credit(transactionId, productId);
    if (mode == 'lost') throw TimeoutException('response lost after credit');
    return _credited(transactionId, productId, duplicate: duplicate);
  }

  @override
  Future<AppleIapWalletVerificationResult> getAppleIapTransactionStatus(
      String transactionId) async {
    calls.add('status:$transactionId');
    final mode = statusFailures.isEmpty ? null : statusFailures.removeAt(0);
    if (mode != null) _fail(mode);
    if (!credits.containsKey(transactionId)) {
      throw const AppleIapVerificationException('not found',
          reason: 'http_404', isTransient: true, statusCode: 404);
    }
    return _credited(transactionId, _products[transactionId]!,
        duplicate: false);
  }

  @override
  Future<AppleIapWalletVerificationResult> retryAppleIapTransaction(
    String transactionId, {
    String? environment,
  }) async {
    calls.add('retry:$transactionId');
    if (!credits.containsKey(transactionId)) {
      throw const AppleIapVerificationException('not found',
          reason: 'http_404', isTransient: true, statusCode: 404);
    }
    return _credited(transactionId, _products[transactionId]!,
        duplicate: true);
  }

  @override
  Future<GetWalletAmountResponse> getBalance() async =>
      GetWalletAmountResponse(success: true, data: Wallet(balance: balance));

  @override
  Future<WalletHistory> getTransactionHistory() async =>
      WalletHistory(success: true, data: history.reversed.toList());
}

class _Env {
  _Env({double openingBalance = 20.0})
      : backend = _TestBackend(openingBalance: openingBalance);

  final _TestBackend backend;
  final storage = MemoryAppleIapKeyValueStore();
  late AppleIapService iap = newService();
  late final WalletProvider wallet = WalletProvider(
    walletService: backend,
    currentUserId: () async => _userId,
    balanceRefreshDelays: const [],
  );

  /// A new service on the same local storage: what a relaunch creates.
  AppleIapService newService() => AppleIapService(
        walletService: backend,
        pendingStore: AppleIapPendingStore(storage: storage),
        currentUserId: () async => _userId,
        sessionChanges: ValueNotifier<int>(0),
        // Locally signed (Xcode) StoreKit transactions are allowed ONLY
        // because this test's backend is a local fake.
        allowLocalStoreKitTransactions: true,
      );
}

final _shotKey = GlobalKey();
final Map<String, String> _results = {};

Widget _app(_Env env, {bool dark = false}) => RepaintBoundary(
      key: _shotKey,
      child: MultiProvider(
        providers: [
          ChangeNotifierProvider<ThemeProvider>(
              create: (_) => ThemeProvider(isDark: dark)),
          ChangeNotifierProvider<WalletProvider>.value(value: env.wallet),
          ChangeNotifierProvider<AppleIapService>.value(value: env.iap),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const WalletPage(),
        ),
      ),
    );

Future<void> _shot(WidgetTester t, String name) async {
  await t.pump();
  final boundary =
      _shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await boundary.toImage(pixelRatio: 2);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  final dir = Directory('${Directory.systemTemp.path}/iap_shots')
    ..createSync(recursive: true);
  final file = File('${dir.path}/$name.png')
    ..writeAsBytesSync(bytes!.buffer.asUint8List());
  debugPrint('IAP_SCREENSHOT ${file.path}');
}

/// Waits (real time) until [done] holds, pumping frames.
Future<void> _until(WidgetTester t, bool Function() done,
    {Duration timeout = const Duration(seconds: 30), String? what}) async {
  final end = DateTime.now().add(timeout);
  while (!done()) {
    if (DateTime.now().isAfter(end)) {
      fail('timed out waiting for ${what ?? 'condition'}');
    }
    await t.pump(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  await t.pump();
}

bool _shown(String text) => find.text(text).evaluate().isNotEmpty;

Future<Set<String>> _unfinishedIds() async =>
    {for (final t in await SK2Transaction.unfinishedTransactions()) t.id};

Future<void> _openRecharge(WidgetTester t, _Env env) async {
  await t.tap(find.byKey(const ValueKey('wallet-recharge-button')));
  await _until(t, () => env.iap.products.length == 4 && _shown('Buy'),
      what: 'StoreKit products');
}

Future<void> _tapBuy(WidgetTester t, String productId) async {
  final amount = productId.split('.').last;
  final card = find.ancestor(
    of: find.text('₹$amount'),
    matching: find.byType(Container),
  ).first;
  final buy = find.descendant(of: card, matching: find.text('Buy'));
  await t.ensureVisible(buy);
  await t.tap(buy);
  await t.pump();
}

Future<void> _closeDialog(WidgetTester t, String button) async {
  await t.tap(find.descendant(
      of: find.byType(AlertDialog), matching: find.text(button)));
  await _until(t, () => find.byType(AlertDialog).evaluate().isEmpty,
      what: 'dialog closed');
}

void _scenario(String name, Future<void> Function(WidgetTester t) body) {
  testWidgets(name, (t) async {
    _results[name] = 'FAIL: did not finish';
    PaymentDialogManager.instance.reset();
    await _native<void>('reset');
    try {
      await body(t);
      _results[name] = 'PASS';
    } catch (error) {
      _results[name] = 'FAIL: $error';
      rethrow;
    } finally {
      // Leave no unfinished local transaction for the next scenario.
      await _native<void>('reset');
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  setUpAll(() async {
    // The native test bundle sets up StoreKitTest and this channel.
    final end = DateTime.now().add(const Duration(minutes: 3));
    while (true) {
      try {
        await _native<bool>('ping');
        break;
      } on MissingPluginException {
        if (DateTime.now().isAfter(end)) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    debugDefaultTargetPlatformOverride = null;
  });

  tearDownAll(() async {
    await _native<void>('done', jsonEncode(_results));
  });

  _scenario('1 product loading', (t) async {
    final env = _Env();
    await t.pumpWidget(_app(env));
    await _openRecharge(t, env);
    final ids = env.iap.products.map((p) => p.id).toSet();
    expect(ids, {
      'com.filmytell.wallet.99',
      'com.filmytell.wallet.199',
      'com.filmytell.wallet.499',
      'com.filmytell.wallet.999',
    });
    for (final p in env.iap.products) {
      expect(p.price, contains('₹'), reason: 'Apple localized price');
      expect(_shown(p.price), isTrue);
    }
    expect(env.iap.isBusy, isFalse, reason: 'Buy enabled');
    await _shot(t, '01_products');
    env.iap.dispose();
  });

  _scenario('2 successful purchase credited once', (t) async {
    final env = _Env();
    await t.pumpWidget(_app(env));
    await _until(t, () => _shown('₹ 20.00'), what: 'opening balance');
    final opening = env.backend.balance;
    await _openRecharge(t, env);
    await _tapBuy(t, _p99);
    await _until(t, () => _shown('Wallet Recharge Successful'),
        timeout: const Duration(seconds: 60), what: 'credit confirmation');
    final id = env.backend.credits.keys.single;
    expect(env.backend.verifiedEvidence.single['environment'], 'Xcode');
    expect(_shown('Your payment has been verified and ₹69.30 has been '
        'successfully credited to your Filmytell wallet.'), isTrue);
    expect(await _unfinishedIds(), isNot(contains(id)),
        reason: 'finished only after CREDITED');
    await _shot(t, '02_success_dialog');
    await _closeDialog(t, 'OK');
    await _until(t, () => _shown('₹ 89.30'), what: 'refreshed balance');
    expect(env.backend.balance, opening + 69.30);
    expect(env.backend.creditsFor(id), 1);
    expect(_shown('In Progress'), isTrue, reason: 'no active payments');
    expect(find.text('Wallet Recharge'), findsWidgets);
    await _shot(t, '03_wallet_completed');
    env.iap.dispose();
  });

  _scenario('3 purchase cancellation', (t) async {
    final env = _Env();
    await t.pumpWidget(_app(env));
    await _openRecharge(t, env);
    await _native<void>('setPurchaseError', 'userCancelled');
    await _tapBuy(t, _p99);
    await _until(t, () => _shown('Payment Cancelled'),
        what: 'cancellation dialog');
    await _shot(t, '04_cancelled');
    await _closeDialog(t, 'Close');
    expect(env.backend.credits, isEmpty);
    expect(env.backend.calls.where((c) => c.startsWith('verify')), isEmpty);
    expect(env.iap.isBusy, isFalse, reason: 'Buy enabled again');
    expect(env.iap.rechargeHistory.single.status,
        AppleRechargeUiStatus.cancelled);
    env.iap.dispose();
  });

  _scenario('4 purchase failure', (t) async {
    final env = _Env();
    await t.pumpWidget(_app(env));
    await _openRecharge(t, env);
    await _native<void>('setPurchaseError', 'unknown');
    await _tapBuy(t, _p99);
    await _until(t, () => _shown('Recharge Not Started'),
        what: 'failure dialog');
    await _shot(t, '05_failed');
    await _closeDialog(t, 'Close');
    expect(env.backend.credits, isEmpty);
    expect(env.iap.isBusy, isFalse);
    expect(env.iap.activeRecharges, isEmpty, reason: 'nothing stuck');
    expect(t.takeException(), isNull);
    env.iap.dispose();
  });

  _scenario('5 interrupted before backend verification + Check Payment '
      'Status', (t) async {
    final env = _Env();
    env.backend.verifyFailures.add('timeout');
    await t.pumpWidget(_app(env));
    await _openRecharge(t, env);
    await _tapBuy(t, _p99);
    await _until(t, () => _shown('Payment Confirmation Pending'),
        timeout: const Duration(seconds: 60), what: 'pending dialog');
    final item = env.iap.rechargeHistory.single;
    final id = item.attempt.transactionId!;
    expect(int.tryParse(id), isNotNull, reason: 'Apple transaction ID');
    expect(item.status, AppleRechargeUiStatus.confirmationPending);
    expect(await _unfinishedIds(), contains(id), reason: 'not finished');
    expect(env.backend.credits, isEmpty);
    await _shot(t, '06_confirmation_pending');
    await _closeDialog(t, 'Close');
    // Back to the wallet: In Progress tab.
    await t.pageBack();
    await _until(t, () => _shown('In Progress (1)'), what: 'tab count');
    await t.tap(find.byKey(const ValueKey('wallet-tab-in-progress')));
    await _until(t, () => _shown('Processing'), what: 'processing tile');
    expect(_shown('Transaction reference: $id'), isTrue);
    await _shot(t, '07_in_progress');
    // Check Payment Status (two quick taps: one request).
    final check =
        find.byKey(ValueKey('apple-recharge-check-${item.localId}'));
    final before = env.backend.calls.length;
    await t.tap(check);
    await t.tap(check, warnIfMissed: false);
    await _until(t, () => _shown('Wallet Recharge Successful'),
        timeout: const Duration(seconds: 60), what: 'credited after check');
    final made = env.backend.calls.sublist(before);
    expect(made.where((c) => c.startsWith('status')).length, 1,
        reason: 'repeated taps share one check');
    expect(made.every((c) => c.endsWith(':$id')), isTrue,
        reason: 'only the Apple transaction ID is ever sent');
    expect(env.backend.creditsFor(id), 1);
    expect(await _unfinishedIds(), isNot(contains(id)));
    await _closeDialog(t, 'OK');
    await _until(t, () => _shown('₹ 89.30'), what: 'balance refresh');
    await t.tap(find.byKey(const ValueKey('wallet-tab-completed')));
    await t.pump();
    await _shot(t, '08_completed_after_check');
    env.iap.dispose();
  });

  _scenario('6 backend failures keep the purchase recoverable', (t) async {
    final env = _Env();
    await t.pumpWidget(_app(env));
    await _openRecharge(t, env);
    for (final mode in [
      'http502',
      'http503',
      'http504',
      'timeout',
      'socket',
      'invalid',
      'business',
    ]) {
      env.backend.verifyFailures.add(mode);
      final product = env.iap.products.firstWhere((p) => p.id == _p99);
      final before = env.backend.credits.length;
      await env.iap.buyProduct(product);
      await _until(t, () => env.iap.pendingTransactions.isNotEmpty,
          timeout: const Duration(seconds: 60), what: 'pending after $mode');
      final id = env.iap.pendingTransactions.single.transactionId;
      expect(env.backend.credits.length, before, reason: mode);
      expect(await _unfinishedIds(), contains(id), reason: mode);
      final status = env.iap.rechargeHistory
          .firstWhere((i) => i.attempt.transactionId == id)
          .status;
      expect(status, AppleRechargeUiStatus.confirmationPending,
          reason: '$mode: never failed or cancelled');
      PaymentDialogManager.instance.reset();
      env.iap.consumeMessage();
      // Backend back: recovery credits the same transaction once.
      await env.iap.recoverPendingTransactions(reason: 'manual', force: true);
      expect(env.backend.creditsFor(id), 1, reason: mode);
      expect(await _unfinishedIds(), isNot(contains(id)), reason: mode);
      await t.pump();
    }
    expect(env.backend.credits.length, 7);
    env.iap.dispose();
  });

  _scenario('7 pending purchase recovered after a restart', (t) async {
    final env = _Env();
    env.backend.verifyFailures.add('timeout');
    final product = await _loadProduct(t, env);
    await env.iap.buyProduct(product);
    await _until(t, () => env.iap.pendingTransactions.isNotEmpty,
        timeout: const Duration(seconds: 60), what: 'pending');
    final id = env.iap.pendingTransactions.single.transactionId;
    final localId = env.iap.rechargeHistory.single.localId;
    env.iap.dispose(); // the app is closed

    final relaunched = env.newService(); // the app is opened again
    await relaunched.startMonitoring();
    await _until(t, () => env.backend.credits.containsKey(id),
        what: 'launch recovery');
    expect(relaunched.rechargeHistory.single.localId, localId,
        reason: 'the original record is reused');
    expect(env.backend.creditsFor(id), 1);
    expect(await _unfinishedIds(), isNot(contains(id)));

    // A purchase completed while the app was closed.
    final outside = await _native<String>('buyOutside',
        {'productId': 'com.filmytell.wallet.199', 'token': _accountToken});
    relaunched.dispose();
    final again = env.newService();
    await again.startMonitoring();
    await _until(t, () => env.backend.credits.containsKey(outside),
        what: 'purchase made while closed');
    expect(env.backend.creditsFor(outside!), 1);
    expect(await _unfinishedIds(), isNot(contains(outside)));
    again.dispose();
  });

  _scenario('8 duplicate delivery: one credit, one history entry', (t) async {
    final env = _Env();
    env.backend.verifyFailures.add('lost'); // credited, answer lost
    final product = await _loadProduct(t, env);
    await env.iap.buyProduct(product);
    await _until(t, () => env.backend.credits.isNotEmpty,
        timeout: const Duration(seconds: 60), what: 'credit');
    final id = env.backend.credits.keys.single;
    await env.iap.recoverPendingTransactions(reason: 'manual', force: true);
    await env.iap.recoverPendingTransactions(reason: 'manual', force: true);
    final relaunched = env.newService();
    env.iap.dispose();
    await relaunched.startMonitoring();
    expect(env.backend.calls.where((c) => c == 'verify:$id').length, 1,
        reason: 'never submitted for a second credit');
    expect(env.backend.creditsFor(id), 1);
    expect(env.backend.history.length, 1);
    expect(relaunched.pendingTransactions, isEmpty);
    expect(relaunched.activeRecharges, isEmpty,
        reason: 'not shown again as pending');
    expect(await _unfinishedIds(), isNot(contains(id)));
    relaunched.dispose();
  });

  _scenario('10 wallet UI in dark theme', (t) async {
    final env = _Env();
    env.backend.verifyFailures.add('timeout');
    await t.pumpWidget(_app(env, dark: true));
    final product = await _loadProduct(t, env);
    await env.iap.buyProduct(product);
    await _until(t, () => env.iap.pendingTransactions.isNotEmpty,
        timeout: const Duration(seconds: 60), what: 'pending');
    PaymentDialogManager.instance.reset();
    await t.pump();
    if (find.byType(AlertDialog).evaluate().isNotEmpty) {
      await _closeDialog(t, 'Close');
    }
    expect(_shown('In Progress (1)'), isTrue);
    await _shot(t, '09_dark_wallet');
    await t.tap(find.byKey(const ValueKey('wallet-tab-in-progress')));
    await t.pump();
    await _shot(t, '10_dark_in_progress');
    expect(t.takeException(), isNull, reason: 'no overflow / errors');
    await env.iap.recoverPendingTransactions(reason: 'manual', force: true);
    env.iap.dispose();
  });
}

Future<ProductDetails> _loadProduct(WidgetTester t, _Env env) async {
  if (env.iap.products.isEmpty) await env.iap.initialize();
  await _until(t, () => env.iap.products.isNotEmpty, what: 'products');
  return env.iap.products.firstWhere((p) => p.id == _p99);
}

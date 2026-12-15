import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_storekit/in_app_purchase_storekit.dart';
import 'package:in_app_purchase_storekit/store_kit_2_wrappers.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/services/AppleIapService.dart';
import 'package:ott/app/core/services/WalletService.dart';
import 'package:ott/app/core/services/apple_iap_pending_store.dart';
import 'package:ott/app/core/services/apple_receipt_service.dart';
import 'package:ott/app/pages/wallet%20page/AppleWalletRechargeScreen.dart';
import 'package:ott/app/widgets/apple_recharge_history_section.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';

const _product = 'com.filmytell.wallet.199';

class _FakeIap implements InAppPurchase {
  final purchases = StreamController<List<PurchaseDetails>>.broadcast();
  final List<String> finished = [];
  int buyCalls = 0;
  Object? buyError;
  String? lastAccountToken;

  @override
  Stream<List<PurchaseDetails>> get purchaseStream => purchases.stream;

  @override
  Future<bool> isAvailable() async => available;

  bool available = true;

  @override
  Future<ProductDetailsResponse> queryProductDetails(Set<String> ids) async =>
      ProductDetailsResponse(productDetails: [_details()], notFoundIDs: []);

  @override
  Future<bool> buyConsumable({
    required PurchaseParam purchaseParam,
    bool autoConsume = true,
  }) async {
    buyCalls++;
    lastAccountToken = purchaseParam.applicationUserName;
    if (buyError != null) throw buyError!;
    return true;
  }

  @override
  Future<void> completePurchase(PurchaseDetails purchase) async =>
      finished.add(purchase.purchaseID!);

  @override
  Future<void> restorePurchases({String? applicationUserName}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Simulates the backend ledger for `api/apple/verify`,
/// `GET api/apple-iap/transactions/{id}` and `POST .../retry`.
///
/// Script entries: an [Exception] or [Error] is thrown; a [String] is the
/// walletCreditStatus to return ([_absent] for none); [_lost] credits the
/// ledger and then times out; null uses the default.
class _FakeWallet extends WalletService {
  /// Every backend call, e.g. `verify:1001`, `status:1001`, `retry:1001`.
  final List<String> log = [];

  /// Transaction IDs sent to `api/apple/verify`.
  final List<String> calls = [];

  /// signedTransactionInfo sent per verify call (null when absent).
  final List<String?> signed = [];

  /// verificationData (receipt) sent per verify call.
  final List<String?> receipts = [];

  /// `environment` passed to each retry call.
  final List<String?> retryEnvironments = [];

  /// Server-side status per transaction; absent means HTTP 404.
  final Map<String, String> ledger = {};

  String accountToken = _serverToken;
  Object? accountTokenError;
  int accountTokenCalls = 0;

  /// Status the backend reaches after verify / retry.
  String verifyOutcome = 'CREDITED';
  String retryOutcome = 'CREDITED';

  /// Overrides for the response.
  double? creditedAmount = -1; // -1: use the pack amount
  bool alreadyProcessed = false;
  int? walletHistoryId = 501;

  final List<Object?> script = []; // verify
  final List<Object?> statusScript = [];
  final List<Object?> retryScript = [];

  int get retries => log.where((e) => e.startsWith('retry:')).length;
  int get statusChecks => log.where((e) => e.startsWith('status:')).length;

  @override
  Future<String> fetchAppleAccountToken() async {
    accountTokenCalls++;
    log.add('account-token');
    if (accountTokenError != null) throw accountTokenError!;
    return accountToken;
  }

  AppleIapWalletVerificationResult _respond(String id, String? status) =>
      AppleIapWalletVerificationResult.fromBody(
        {
          'success': true,
          'data': {
            'transactionId': id,
            if (status != null && status != _absent)
              'walletCreditStatus': status,
            if (creditedAmount != null)
              'creditedAmount': creditedAmount == -1 ? 199 : creditedAmount,
            'alreadyProcessed': alreadyProcessed,
            if (status == 'CREDITED' && walletHistoryId != null)
              'walletHistoryId': walletHistoryId,
          },
        },
        fallbackTransactionId: id,
      );

  Object? _next(List<Object?> script) =>
      script.isEmpty ? null : script.removeAt(0);

  @override
  Future<AppleIapWalletVerificationResult> verifyAppleIapPurchase({
    required String productId,
    required String transactionId,
    String? signedTransactionInfo,
    String? receiptData,
  }) async {
    log.add('verify:$transactionId');
    calls.add(transactionId);
    signed.add(signedTransactionInfo);
    receipts.add(receiptData);
    final outcome = _next(script);
    if (outcome == _lost) {
      ledger[transactionId] = verifyOutcome;
      throw TimeoutException('response lost');
    }
    if (outcome is Exception || outcome is Error) throw outcome!;
    final status = outcome is String ? outcome : verifyOutcome;
    if (status != _absent) ledger[transactionId] = status;
    return _respond(transactionId, status);
  }

  @override
  Future<AppleIapWalletVerificationResult> getAppleIapTransactionStatus(
    String transactionId,
  ) async {
    log.add('status:$transactionId');
    final outcome = _next(statusScript);
    if (outcome is Exception || outcome is Error) throw outcome!;
    final status = outcome is String ? outcome : ledger[transactionId];
    if (status == null) throw _http(404);
    return _respond(transactionId, status);
  }

  @override
  Future<AppleIapWalletVerificationResult> retryAppleIapTransaction(
    String transactionId, {
    String? environment,
  }) async {
    log.add('retry:$transactionId');
    retryEnvironments.add(environment);
    final outcome = _next(retryScript);
    if (outcome is Exception || outcome is Error) throw outcome!;
    final status = outcome is String ? outcome : retryOutcome;
    ledger[transactionId] = status;
    return _respond(transactionId, status);
  }

  @override
  Future<Map<String, Object>> refreshWalletSnapshot() async =>
      {'success': false, 'message': 'offline in tests'};
}

const _absent = 'ABSENT';
const _lost = 'LOST';
const _serverToken = '0b7d3c1e-2f4a-4c5d-9e8f-1a2b3c4d5e6f';

AppleIapVerificationException _http(int code) => AppleIapVerificationException(
      'http $code',
      reason: 'http_$code',
      statusCode: code,
      isTransient: code == 404 || code >= 500,
    );

class _FakeReceipt extends AppleReceiptService {
  _FakeReceipt(InAppPurchase iap) : super(inAppPurchase: iap);

  /// The receipt already on the device (no refresh needed), or null.
  String? existing;

  /// Calls that may refresh the receipt (and show an Apple ID prompt).
  int refreshingLoads = 0;

  @override
  Future<String> loadBase64AppReceipt() async {
    refreshingLoads++;
    return 'refreshed-receipt';
  }

  @override
  Future<String?> loadExistingBase64AppReceipt() async => existing;
}

ProductDetails _details() => ProductDetails(
      id: _product,
      title: 'Wallet 199',
      description: '',
      price: '₹199',
      rawPrice: 199,
      currencyCode: 'INR',
    );

/// Shape of a StoreKit 2 JWS (header.payload.signature); not a real one.
String _jws(String id) => 'eyJhbGciOiJFUzI1NiJ9.$id.c2ln';

PurchaseDetails _paid(
  String id, {
  int? owner,
  String? token,
  String product = _product,
  String? serverData,
  String? environment = 'Sandbox',
}) =>
    SK2PurchaseDetails(
      productID: product,
      purchaseID: id,
      verificationData: PurchaseVerificationData(
        localVerificationData: environment == null
            ? ''
            : jsonEncode({'environment': environment}),
        serverVerificationData: serverData ?? _jws(id),
        source: kIAPSource,
      ),
      transactionDate: '0',
      status: PurchaseStatus.purchased,
      appAccountToken: token ??
          (owner == null ? null : AppleIapService.accountTokenFor(owner)),
    );

PurchaseDetails _status(PurchaseStatus status) => SK2PurchaseDetails(
      productID: _product,
      purchaseID: null,
      verificationData: PurchaseVerificationData(
        localVerificationData: '',
        serverVerificationData: '',
        source: kIAPSource,
      ),
      transactionDate: null,
      status: status,
    );

SK2Transaction _unfinished(
  String id, {
  int? owner,
  String? token,
  bool withJws = true,
  String? environment,
}) =>
    SK2Transaction(
      id: id,
      originalId: id,
      productId: _product,
      purchaseDate: '0',
      receiptData: withJws ? _jws(id) : null,
      jsonRepresentation:
          environment == null ? null : jsonEncode({'environment': environment}),
      appAccountToken: token ??
          (owner == null ? null : AppleIapService.accountTokenFor(owner)),
    );

class _Harness {
  _Harness({
    MemoryAppleIapKeyValueStore? storage,
    this.userId = 7,
    this.allowLocalStoreKit = false,
  })
      : storage = storage ?? MemoryAppleIapKeyValueStore();

  final MemoryAppleIapKeyValueStore storage;
  final bool allowLocalStoreKit;
  final iap = _FakeIap();
  final wallet = _FakeWallet();
  late final receipt = _FakeReceipt(iap);
  final connectivity = StreamController<List<ConnectivityResult>>.broadcast();
  List<SK2Transaction> unfinished = [];

  /// Thrown by the StoreKit unfinished-transactions query when set.
  Object? unfinishedError;
  bool online = true;
  int? userId;
  DateTime now = DateTime(2026, 11, 30, 12);
  final List<AppleIapUserMessage> background = [];
  int walletRefreshes = 0;
  final session = ValueNotifier<int>(0);

  late final AppleIapService service = AppleIapService(
    inAppPurchase: iap,
    walletService: wallet,
    receiptService: receipt,
    pendingStore: AppleIapPendingStore(storage: storage),
    unfinishedTransactions: () async {
      if (unfinishedError != null) throw unfinishedError!;
      return unfinished.where((t) => !iap.finished.contains(t.id)).toList();
    },
    isOnline: () async => online,
    allowLocalStoreKitTransactions: allowLocalStoreKit,
    connectivityChanges: () => connectivity.stream,
    currentUserId: () async => userId,
    clock: () => now,
    isStoreKit2: () => true,
    sessionChanges: session,
  )
    ..onBackgroundMessage = background.add
    ..onWalletCredited = () => walletRefreshes++;

  Future<void> deliver(PurchaseDetails purchase) async {
    iap.purchases.add([purchase]);
    await _settle();
  }

  void dispose() {
    service.dispose();
    connectivity.close();
  }
}

Future<void> _settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    PaymentDialogManager.instance.reset();
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  group('purchase flow', () {
    test('successful purchase is verified, credited once, then finished',
        () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.buyProduct(_details());
      expect(h.wallet.accountTokenCalls, 1);
      expect(h.iap.lastAccountToken, _serverToken);

      await h.deliver(_paid('1001', token: _serverToken));

      expect(h.wallet.calls, ['1001']);
      expect(h.iap.finished, ['1001']);
      expect(h.service.pendingMessage?.type, AppleIapDialogType.success);
      expect(h.service.pendingTransactions, isEmpty);
      expect(h.service.phase, AppleIapPurchasePhase.credited);
      h.dispose();
    });

    test('repeated Buy taps start only one Apple purchase', () async {
      final h = _Harness();
      await h.service.initialize();
      final first = h.service.buyProduct(_details());
      final second = h.service.buyProduct(_details());
      final third = h.service.buyProduct(_details());
      await Future.wait([first, second, third]);
      expect(h.iap.buyCalls, 1);
      await h.deliver(_paid('1101', owner: 7));
      expect(h.wallet.calls, ['1101']);
      h.dispose();
    });

    test('several legitimate purchases are each credited exactly once',
        () async {
      final h = _Harness();
      await h.service.initialize();
      for (final id in ['1201', '1202', '1203']) {
        await h.service.buyProduct(_details());
        await h.deliver(_paid(id, owner: 7));
        await h.deliver(_paid(id, owner: 7)); // duplicate callback
      }
      expect(h.wallet.calls, ['1201', '1202', '1203']);
      expect(h.iap.finished.toSet(), {'1201', '1202', '1203'});
      expect(h.iap.buyCalls, 3);
      h.dispose();
    });

    test('cancelled purchase: no verification, no finish', () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_status(PurchaseStatus.canceled));
      expect(h.wallet.calls, isEmpty);
      expect(h.iap.finished, isEmpty);
      expect(h.service.pendingMessage?.type, AppleIapDialogType.cancelled);
      expect(h.service.isPurchasing, isFalse);
      h.dispose();
    });

    test('failed purchase: no verification and a non-technical message',
        () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_status(PurchaseStatus.error));
      expect(h.wallet.calls, isEmpty);
      expect(h.service.pendingMessage?.type, AppleIapDialogType.failed);
      h.dispose();
    });

    test('Ask to Buy pending: shown as pending, buttons not left busy',
        () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_status(PurchaseStatus.pending));
      expect(h.service.pendingMessage?.type, AppleIapDialogType.pending);
      expect(h.service.phase, AppleIapPurchasePhase.pending);
      expect(h.service.isBusy, isFalse);

      // Approved later: arrives through the listener and is credited.
      await h.deliver(_paid('1005', owner: 7));
      expect(h.wallet.calls, ['1005']);
      expect(h.iap.finished, ['1005']);
      h.dispose();
    });

    test('signed out: Apple purchase is never started', () async {
      final h = _Harness(userId: null);
      await h.service.initialize();
      await h.service.buyProduct(_details());
      expect(h.iap.buyCalls, 0);
      expect(h.service.pendingMessage?.title, 'Sign in required');
      h.dispose();
    });

    test('unfinished earlier purchase blocks a second payment and recovers it',
        () async {
      final h = _Harness();
      h.wallet.script.add(TimeoutException('t')); // launch attempt fails
      h.unfinished = [_unfinished('1002', owner: 7)];
      await h.service.initialize();
      expect(h.iap.finished, isEmpty);

      h.iap.buyError =
          PlatformException(code: 'storekit_duplicate_product_object');
      await h.service.buyProduct(_details());
      await _settle();

      expect(h.service.pendingMessage?.type,
          AppleIapDialogType.verificationPending);
      expect(h.wallet.calls, ['1002', '1002']);
      expect(h.iap.finished, ['1002']);
      h.dispose();
    });

    test('non-wallet product is never verified or finished', () async {
      final h = _Harness();
      await h.service.initialize();
      await h.deliver(_paid('1003', owner: 7, product: 'com.other.product'));
      expect(h.wallet.calls, isEmpty);
      expect(h.iap.finished, isEmpty);
      h.dispose();
    });

    test('repeated delivery of the same transaction credits once', () async {
      final h = _Harness();
      await h.service.initialize();
      h.iap.purchases.add([_paid('1004', owner: 7), _paid('1004', owner: 7)]);
      h.iap.purchases.add([_paid('1004', owner: 7)]);
      await _settle();
      expect(h.wallet.calls, ['1004']);
      // A delivery that arrives while the first is still verifying is
      // skipped; later redeliveries are finished from the local credit record.
      expect(h.iap.finished.toSet(), {'1004'});
      h.dispose();
    });
  });

  group('recovery', () {
    test('app closed before verification: recovered on next launch', () async {
      final h = _Harness()..unfinished = [_unfinished('2001', owner: 7)];
      await h.service.startMonitoring();
      expect(h.service.isMonitoring, isTrue);
      expect(h.wallet.calls, ['2001']);
      expect(h.iap.finished, ['2001']);
      expect(h.walletRefreshes, 1);
      expect(h.background.single.type, AppleIapDialogType.restored);
      h.dispose();
    });

    test('network lost: transaction stays unfinished, retried on reconnect',
        () async {
      final h = _Harness();
      h.wallet.script.add(const SocketException('offline'));
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid('2002', owner: 7));

      expect(h.iap.finished, isEmpty);
      expect(h.service.pendingTransactions.single.transactionId, '2002');
      expect(h.service.pendingMessage?.type, AppleIapDialogType.network);

      h.connectivity.add([ConnectivityResult.wifi]);
      await _settle();
      expect(h.wallet.calls, ['2002', '2002']);
      expect(h.iap.finished, ['2002']);
      expect(h.service.pendingTransactions, isEmpty);
      h.dispose();
    });

    test('backend timeout: retried after backoff, not before', () async {
      final h = _Harness();
      h.wallet.script.add(TimeoutException('slow'));
      await h.service.initialize();
      await h.deliver(_paid('2003', owner: 7));
      expect(h.iap.finished, isEmpty);

      await h.service.recoverPendingTransactions(reason: 'retry_timer');
      expect(h.wallet.calls, ['2003'], reason: 'backoff not yet elapsed');

      h.now = h.now.add(AppleIapService.retryBackoff.first);
      await h.service.recoverPendingTransactions(reason: 'retry_timer');
      expect(h.wallet.calls, ['2003', '2003']);
      expect(h.iap.finished, ['2003']);
      h.dispose();
    });

    test('backend credited but response lost: retry finishes, never re-pays',
        () async {
      // The client cannot tell this apart from a timeout. It retries; a
      // backend that replays the original result lets it finish. Whether the
      // backend replays rather than double-credits is a backend dependency.
      final h = _Harness();
      h.wallet.script.add(_lost);
      await h.service.initialize();
      await h.deliver(_paid('2004', owner: 7));
      expect(h.iap.finished, isEmpty);
      await h.service.recoverPendingTransactions(force: true);
      // The status lookup finds the credit: no second verify.
      expect(h.wallet.calls, ['2004']);
      expect(h.wallet.log, ['verify:2004', 'status:2004']);
      expect(h.iap.finished, ['2004']);
      h.dispose();
    });

    test('crash after credit, before finish: finished without a second credit',
        () async {
      final storage = MemoryAppleIapKeyValueStore();
      await AppleIapPendingStore(storage: storage).markCredited('2005');
      final h = _Harness(storage: storage)
        ..unfinished = [_unfinished('2005', owner: 7)];
      await h.service.startMonitoring();
      await h.deliver(_paid('2005', owner: 7)); // also redelivered by StoreKit
      expect(h.wallet.calls, isEmpty);
      expect(h.iap.finished, contains('2005'));
      h.dispose();
    });

    test('pending record survives a restart (new service instance)', () async {
      final storage = MemoryAppleIapKeyValueStore();
      final first = _Harness(storage: storage);
      first.wallet.script.add(TimeoutException('t'));
      await first.service.initialize();
      await first.deliver(_paid('2006', owner: 7));
      first.dispose();

      // StoreKit no longer reports it (e.g. not yet redelivered); the local
      // record still drives the status check and the backend retry.
      final second = _Harness(storage: storage);
      second.wallet.ledger['2006'] = 'CREDIT_PENDING';
      await second.service.startMonitoring();
      expect(second.wallet.calls, isEmpty);
      expect(second.wallet.log, ['status:2006', 'retry:2006']);
      expect(second.iap.finished, ['2006']);
      second.dispose();
    });

    test('logged out after payment: waits, then credits after sign-in',
        () async {
      final h = _Harness(userId: null)
        ..unfinished = [_unfinished('2007', owner: 7)];
      await h.service.startMonitoring();
      expect(h.wallet.calls, isEmpty);
      expect(h.iap.finished, isEmpty);

      h.userId = 7;
      h.now = h.now.add(AppleIapService.ownerWaitInterval);
      await h.service.recoverPendingTransactions(reason: 'retry_timer');
      expect(h.wallet.calls, ['2007']);
      expect(h.iap.finished, ['2007']);
      h.dispose();
    });

    test('another account signed in: payment is never credited to it',
        () async {
      final h = _Harness(userId: 9)
        ..unfinished = [_unfinished('2008', owner: 7)];
      await h.service.startMonitoring();
      await h.service.recoverPendingTransactions(force: true);
      expect(h.wallet.calls, isEmpty);
      expect(h.iap.finished, isEmpty);
      expect(h.service.pendingTransactions, isEmpty,
          reason: 'not shown to a different account');

      h.userId = 7;
      await h.service.recoverPendingTransactions(force: true);
      expect(h.wallet.calls, ['2008']);
      expect(h.iap.finished, ['2008']);
      h.dispose();
    });

    test('legacy transaction without owner is bound to the first verifier',
        () async {
      final h = _Harness()..unfinished = [_unfinished('2009')];
      h.wallet.script.add(TimeoutException('t'));
      await h.service.startMonitoring();
      final record = await AppleIapPendingStore(storage: h.storage).get('2009');
      expect(record?.ownerUserId, 7);

      h.userId = 9; // a different account cannot take it over now
      await h.service.recoverPendingTransactions(force: true);
      expect(h.wallet.calls, ['2009']);
      h.dispose();
    });

    test('backend rejection: kept unfinished, flagged for support after 3',
        () async {
      const rejected = AppleIapVerificationException(
        'invalid receipt',
        reason: 'http_400',
        isTransient: false,
      );
      final h = _Harness()..unfinished = [_unfinished('2010', owner: 7)];
      h.wallet.script.addAll([rejected, rejected, rejected]);
      await h.service.startMonitoring();

      h.now = h.now.add(const Duration(hours: 1));
      await h.service.recoverPendingTransactions(reason: 'retry_timer');
      await h.service.recoverPendingTransactions(reason: 'connectivity');
      expect(h.wallet.calls.length, 1,
          reason: 'rejections are not auto-retried');

      await h.service.restorePurchases();
      await h.service.restorePurchases();
      expect(h.wallet.calls.length, 3);
      expect(h.iap.finished, isEmpty);
      expect(h.service.pendingTransactions.single.requiresSupport, isTrue);
      expect(
          h.service.pendingMessage?.type, AppleIapDialogType.requiresSupport);
      expect(h.service.pendingMessage?.message, contains('2010'));
      h.dispose();
    });

    test('restore with nothing pending reports that clearly', () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.restorePurchases();
      expect(h.service.pendingMessage?.title, 'Purchases checked');
      h.dispose();
    });

    test('credit while the recharge screen is open is shown on the screen',
        () async {
      final h = _Harness()..unfinished = [_unfinished('2011', owner: 7)];
      h.service.attachScreen();
      await h.service.startMonitoring();
      expect(h.background, isEmpty);
      expect(h.walletRefreshes, 0, reason: 'the screen refreshes the wallet');
      expect(h.service.pendingMessage?.type, AppleIapDialogType.restored);
      h.dispose();
    });

    test('startMonitoring is idempotent (one listener)', () async {
      final h = _Harness();
      await h.service.startMonitoring();
      await h.service.startMonitoring();
      await h.service.initialize();
      await h.deliver(_paid('2012', owner: 7));
      expect(h.wallet.calls, ['2012']);
      h.dispose();
    });
  });

  group('signed transaction and credit messages', () {
    test('live purchase sends the StoreKit 2 signed transaction', () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid('4001', owner: 7));
      expect(h.wallet.signed, [_jws('4001')]);
      h.dispose();
    });

    test('recovered transaction sends its signed transaction too', () async {
      final h = _Harness()..unfinished = [_unfinished('4002', owner: 7)];
      await h.service.startMonitoring();
      expect(h.wallet.calls, ['4002']);
      expect(h.wallet.signed, [_jws('4002')]);
      h.dispose();
    });

    test('a value that is not a JWS is never sent as one', () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid('4003', owner: 7, serverData: 'not-a-jws'));
      expect(h.wallet.signed, [null]);
      expect(h.iap.finished, ['4003']);
      h.dispose();
    });

    test('signed transaction is kept for a retry after a network failure',
        () async {
      final h = _Harness();
      h.wallet.script.add(const SocketException('offline'));
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid('4004', owner: 7));
      expect(h.iap.finished, isEmpty);
      h.now = h.now.add(const Duration(minutes: 1));
      h.connectivity.add([ConnectivityResult.wifi]);
      await _settle();
      expect(h.wallet.signed, [_jws('4004'), _jws('4004')]);
      expect(h.iap.finished, ['4004']);
      h.dispose();
    });

    test('backend omits creditedAmount: no amount is invented', () async {
      final h = _Harness();
      h.wallet.creditedAmount = null;
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid('4005', owner: 7));
      final message = h.service.pendingMessage!;
      expect(message.type, AppleIapDialogType.success);
      expect(message.creditedAmount, isNull);
      expect(message.message, isNot(contains('199')));
      expect(h.iap.finished, ['4005']);
      h.dispose();
    });

    test('credited amount comes from the backend, not the pack price',
        () async {
      final h = _Harness();
      h.wallet.creditedAmount = 139.3;
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid('4006', owner: 7));
      expect(h.service.pendingMessage!.creditedAmount, 139.3);
      expect(h.service.pendingMessage!.message, contains('139.30'));
      h.dispose();
    });

    test('already processed replay is not announced as a new credit', () async {
      final h = _Harness()..unfinished = [_unfinished('4007', owner: 7)];
      h.wallet.alreadyProcessed = true;
      await h.service.startMonitoring();
      final message = h.background.single;
      expect(message.title, 'Payment Already Added');
      expect(message.creditedAmount, isNull);
      expect(h.iap.finished, ['4007']);
      h.dispose();
    });
  });

  group('server account token', () {
    test('fetched before each purchase, passed to StoreKit, mapped locally',
        () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.buyProduct(_details());
      expect(h.wallet.log.first, 'account-token');
      expect(h.iap.lastAccountToken, _serverToken);
      final store = AppleIapPendingStore(storage: h.storage);
      expect(await store.userIdForAccountToken(_serverToken), 7);
      expect(await store.userIdForAccountToken(_serverToken.toUpperCase()), 7);
      h.dispose();
    });

    test('token failure: the Apple purchase is never started', () async {
      final h = _Harness();
      h.wallet.accountTokenError = TimeoutException('offline');
      await h.service.initialize();
      await h.service.buyProduct(_details());
      expect(h.iap.buyCalls, 0);
      expect(h.service.pendingMessage?.type, AppleIapDialogType.notStarted);
      expect(h.service.isBusy, isFalse);
      expect(h.service.activeProductId, isNull);
      h.dispose();
    });

    test('server token attributes a transaction recovered on a later launch',
        () async {
      final storage = MemoryAppleIapKeyValueStore();
      await AppleIapPendingStore(storage: storage)
          .rememberAccountToken(_serverToken, 7);
      // Another account is signed in: never credited to it.
      final h = _Harness(storage: storage, userId: 9)
        ..unfinished = [_unfinished('5001', token: _serverToken)];
      await h.service.startMonitoring();
      expect(h.wallet.log, isEmpty);
      expect(h.iap.finished, isEmpty);
      h.userId = 7;
      await h.service.recoverPendingTransactions(force: true);
      expect(h.iap.finished, ['5001']);
      h.dispose();
    });

    test('legacy derived token from older builds is still recognised',
        () async {
      final h = _Harness(userId: 9)
        ..unfinished = [_unfinished('5002', owner: 7)];
      await h.service.startMonitoring();
      expect(h.wallet.log, isEmpty);
      h.dispose();
    });
  });

  group('credit confirmation', () {
    Future<_Harness> bought(String id, {void Function(_Harness)? setUp}) async {
      final h = _Harness();
      setUp?.call(h);
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid(id, token: _serverToken));
      return h;
    }

    test('verify without receipt refresh when the JWS is available', () async {
      final h = await bought('6001');
      expect(h.wallet.signed, [_jws('6001')]);
      expect(h.wallet.receipts, [null]);
      expect(h.receipt.refreshingLoads, 0);
      h.dispose();
    });

    test('with a JWS, the receipt is not sent (contract: receipt only '
        'without signed evidence)', () async {
      final h = await bought('6002', setUp: (h) => h.receipt.existing = 'r');
      expect(h.wallet.signed, [_jws('6002')]);
      expect(h.wallet.receipts, [null]);
      expect(h.receipt.refreshingLoads, 0);
      h.dispose();
    });

    test('without a JWS, an existing receipt is sent, never refreshed',
        () async {
      final h = _Harness()..receipt.existing = 'r';
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid('6012', token: _serverToken, serverData: 'r'));
      expect(h.wallet.signed, [null]);
      expect(h.wallet.receipts, ['r']);
      expect(h.receipt.refreshingLoads, 0);
      h.dispose();
    });

    test('CREDIT_PENDING: kept unfinished, then status + retry credits it',
        () async {
      final h = await bought('6003',
          setUp: (h) => h.wallet.verifyOutcome = 'CREDIT_PENDING');
      expect(h.iap.finished, isEmpty);
      expect(h.service.pendingMessage?.type,
          AppleIapDialogType.verificationPending);
      expect(h.service.pendingMessage?.reference, '6003');
      expect(h.service.pendingTransactions.single.lastFailure,
          AppleIapFailureKind.creditPending);

      h.now = h.now.add(AppleIapService.retryBackoff.first);
      await h.service.recoverPendingTransactions(reason: 'retry_timer');
      expect(h.wallet.log, [
        'account-token',
        'verify:6003',
        'status:6003',
        'retry:6003',
      ]);
      expect(h.iap.finished, ['6003']);
      h.dispose();
    });

    test('verify without walletCreditStatus asks the status endpoint',
        () async {
      final h = await bought('6004', setUp: (h) {
        h.wallet.script.add(_absent);
        h.wallet.ledger['6004'] = 'CREDITED';
      });
      expect(h.wallet.log, ['account-token', 'verify:6004', 'status:6004']);
      expect(h.iap.finished, ['6004']);
      h.dispose();
    });

    test('no status anywhere: never finished', () async {
      final h =
          await bought('6005', setUp: (h) => h.wallet.script.add(_absent));
      expect(h.iap.finished, isEmpty);
      expect(h.service.pendingTransactions.single.transactionId, '6005');
      h.dispose();
    });

    test('HTTP 404 from verify: pending, not finished', () async {
      final h =
          await bought('6006', setUp: (h) => h.wallet.script.add(_http(404)));
      expect(h.iap.finished, isEmpty);
      expect(h.service.pendingMessage?.type,
          AppleIapDialogType.verificationPending);
      expect(h.service.pendingTransactions.single.lastFailure,
          AppleIapFailureKind.creditPending);
      h.dispose();
    });

    for (final status in ['MANUAL_REVIEW_REQUIRED', 'REFUNDED', 'REVOKED']) {
      test('$status: under review, unfinished, not retried by the timer',
          () async {
        final h =
            await bought('6007', setUp: (h) => h.wallet.verifyOutcome = status);
        expect(h.iap.finished, isEmpty);
        expect(
            h.service.pendingMessage?.type, AppleIapDialogType.requiresSupport);
        expect(h.service.pendingMessage?.reference, '6007');
        expect(h.service.phase, AppleIapPurchasePhase.requiresSupport);
        expect(h.service.pendingTransactions.single.requiresSupport, isTrue);

        final calls = h.wallet.log.length;
        h.now = h.now.add(const Duration(hours: 1));
        await h.service.recoverPendingTransactions(reason: 'retry_timer');
        await h.service.recoverPendingTransactions(reason: 'connectivity');
        expect(h.wallet.log.length, calls);

        // Resolved by the backend (e.g. after review): found on a manual check.
        h.wallet.ledger['6007'] = 'CREDITED';
        await h.service.checkPendingTransactions();
        expect(h.iap.finished, ['6007']);
        h.dispose();
      });
    }

    test('REFUNDED overrides an earlier CREDITED status', () async {
      final h =
          await bought('6008', setUp: (h) => h.wallet.script.add('REFUNDED'));
      expect(h.iap.finished, isEmpty);
      h.wallet.ledger['6008'] = 'REFUNDED';
      await h.service.checkPendingTransactions();
      expect(h.iap.finished, isEmpty);
      expect(
          h.service.pendingMessage?.type, AppleIapDialogType.requiresSupport);
      h.dispose();
    });

    test('HTTP 403: never credited, kept, not auto-retried', () async {
      final h =
          await bought('6009', setUp: (h) => h.wallet.script.add(_http(403)));
      expect(h.iap.finished, isEmpty);
      expect(h.service.pendingTransactions.single.lastFailure,
          AppleIapFailureKind.forbidden);
      expect(
          h.service.pendingMessage?.type, AppleIapDialogType.requiresSupport);
      final calls = h.wallet.log.length;
      h.now = h.now.add(const Duration(hours: 1));
      await h.service.recoverPendingTransactions(reason: 'retry_timer');
      expect(h.wallet.log.length, calls);
      h.dispose();
    });

    test('duplicate verify (alreadyProcessed): finished, "already added"',
        () async {
      final h =
          await bought('6010', setUp: (h) => h.wallet.alreadyProcessed = true);
      expect(h.iap.finished, ['6010']);
      expect(h.service.pendingMessage?.alreadyProcessed, isTrue);
      expect(h.service.pendingMessage?.title, 'Payment Already Added');
      expect(h.service.pendingMessage?.creditedAmount, isNull);
      h.dispose();
    });

    test('creditedAmount for the message comes from the server', () async {
      final h =
          await bought('6011', setUp: (h) => h.wallet.creditedAmount = 139.3);
      expect(h.service.pendingMessage?.creditedAmount, 139.3);
      expect(h.service.pendingMessage?.reference, '6011');
      h.dispose();
    });
  });

  group('recovery via status + retry', () {
    test('retry backoff is bounded: the timer gives up after the cap',
        () async {
      final h = _Harness()..unfinished = [_unfinished('7001', owner: 7)];
      h.wallet.ledger['7001'] = 'CREDIT_PENDING';
      h.wallet.retryOutcome = 'CREDIT_PENDING';
      await h.service.startMonitoring();
      for (var i = 0; i < AppleIapService.maxAutomaticAttempts * 2; i++) {
        h.now = h.now.add(const Duration(hours: 1));
        await h.service.recoverPendingTransactions(reason: 'retry_timer');
      }
      expect(h.wallet.retries, AppleIapService.maxAutomaticAttempts);
      expect(h.iap.finished, isEmpty);

      // Still re-checked on request.
      h.wallet.retryOutcome = 'CREDITED';
      await h.service.checkPendingTransactions();
      expect(h.iap.finished, ['7001']);
      h.dispose();
    });

    test('unknown to the backend (404) with JWS: verified', () async {
      final h = _Harness()..unfinished = [_unfinished('7002', owner: 7)];
      await h.service.startMonitoring();
      expect(h.wallet.log, ['status:7002', 'verify:7002']);
      expect(h.iap.finished, ['7002']);
      h.dispose();
    });

    test('unknown to the backend, no JWS: retry route looks it up with Apple',
        () async {
      final h = _Harness()
        ..unfinished = [_unfinished('7003', owner: 7, withJws: false)];
      await h.service.startMonitoring();
      expect(h.wallet.log, ['status:7003', 'retry:7003']);
      expect(h.wallet.calls, isEmpty, reason: 'no verify without evidence');
      expect(h.receipt.refreshingLoads, 0);
      expect(h.iap.finished, ['7003']);
      h.dispose();
    });

    test('unknown to the backend and to the retry lookup: kept, backoff',
        () async {
      final h = _Harness()
        ..unfinished = [_unfinished('7013', owner: 7, withJws: false)];
      h.wallet.retryScript.add(_http(404));
      await h.service.startMonitoring();
      expect(h.wallet.log, ['status:7013', 'retry:7013']);
      expect(h.iap.finished, isEmpty);
      final record = h.service.pendingTransactions.single;
      expect(record.lastFailure, AppleIapFailureKind.creditPending);
      expect(record.nextAttemptAt, isNotNull);
      h.dispose();
    });

    test('network failure on status: retried with backoff, not before',
        () async {
      final h = _Harness()..unfinished = [_unfinished('7004', owner: 7)];
      h.wallet.statusScript.add(const SocketException('offline'));
      await h.service.startMonitoring();
      expect(h.iap.finished, isEmpty);
      await h.service.recoverPendingTransactions(reason: 'retry_timer');
      expect(h.wallet.statusChecks, 1);
      h.now = h.now.add(AppleIapService.retryBackoff.first);
      await h.service.recoverPendingTransactions(reason: 'retry_timer');
      expect(h.iap.finished, ['7004']);
      h.dispose();
    });

    test('checkTransaction returns the result without showing it', () async {
      final h = _Harness();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid('7005', token: _serverToken));
      h.service.consumeMessage();

      h.wallet.retryOutcome = 'CREDITED';
      final result = await h.service.checkTransaction('7005');
      expect(result.type, AppleIapDialogType.restored);
      expect(result.creditedAmount, 199);
      expect(h.service.pendingMessage, isNull, reason: 'shown by the dialog');
      expect(h.iap.finished, ['7005']);
      expect(h.walletRefreshes, 1);
      h.dispose();
    });

    test('checkTransaction while still pending reports pending', () async {
      final h = _Harness();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      h.wallet.retryOutcome = 'CREDIT_PENDING';
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid('7006', token: _serverToken));
      h.service.consumeMessage();
      final result = await h.service.checkTransaction('7006');
      expect(result.type, AppleIapDialogType.verificationPending);
      expect(result.reference, '7006');
      expect(h.service.pendingMessage, isNull);
      expect(h.iap.finished, isEmpty);
      h.dispose();
    });
  });

  group('message ownership', () {
    test('only the most recently attached screen shows messages', () {
      final h = _Harness();
      final inline = Object();
      final pushed = Object();
      h.service.attachScreen(inline);
      expect(h.service.isMessageOwner(inline), isTrue);
      h.service.attachScreen(pushed);
      expect(h.service.isMessageOwner(inline), isFalse);
      expect(h.service.isMessageOwner(pushed), isTrue);
      h.service.detachScreen(pushed);
      expect(h.service.isMessageOwner(inline), isTrue);
      h.service.detachScreen(inline);
      expect(h.service.isMessageOwner(inline), isFalse);
      h.dispose();
    });
  });

  group('recharge screens', () {
    Future<_Harness> pumpWalletWithPushedCopy(WidgetTester tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final h = _Harness();
      final walletProvider = WalletProvider(
        walletService: h.wallet,
        balanceRefreshDelays: const [],
        currentUserId: () async => h.userId,
      );
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<AppleIapService>.value(value: h.service),
          ChangeNotifierProvider<WalletProvider>.value(value: walletProvider),
          ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          // The wallet page embeds the recharge screen inline...
          home: Scaffold(
            body: ListView(children: const [
              AppleWalletRechargeScreen(
                showAppBar: false,
                popOnSuccess: false,
              ),
            ]),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      // ...and its Recharge button pushes a second copy.
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(navigator.push(MaterialPageRoute<void>(
        builder: (_) => const AppleWalletRechargeScreen(),
      )));
      await tester.pumpAndSettle();
      expect(find.byType(AppleWalletRechargeScreen, skipOffstage: false),
          findsNWidgets(2));
      return h;
    }

    Future<void> tearDownScreens(WidgetTester tester, _Harness h) async {
      await tester.pumpWidget(const SizedBox());
      h.dispose();
      // Widget tests must restore foundation debug variables themselves.
      debugDefaultTargetPlatformOverride = null;
    }

    Finder inDialog(String text) => find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(text),
        );

    testWidgets('a cancelled purchase is shown exactly once', (tester) async {
      final h = await pumpWalletWithPushedCopy(tester);
      await h.service.buyProduct(_details());
      h.iap.purchases.add([_status(PurchaseStatus.canceled)]);
      await tester.pumpAndSettle();
      expect(find.text('Payment Cancelled'), findsOneWidget);
      expect(h.service.pendingMessage, isNull);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Payment Cancelled'), findsNothing,
          reason: 'not shown again by the inline copy');
      await tearDownScreens(tester, h);
    });

    testWidgets('success: shown once with the server amount, then pops',
        (tester) async {
      final h = await pumpWalletWithPushedCopy(tester);
      h.wallet.creditedAmount = 139.3;
      await h.service.buyProduct(_details());
      h.iap.purchases.add([_paid('8001', token: _serverToken)]);
      await tester.pumpAndSettle();
      expect(find.text('Wallet Recharge Successful'), findsOneWidget);
      expect(find.textContaining('₹139.30'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Wallet Recharge Successful'), findsNothing);
      expect(find.byType(AppleWalletRechargeScreen, skipOffstage: false),
          findsOneWidget,
          reason: 'the pushed copy pops after a credit');
      await tearDownScreens(tester, h);
    });

    testWidgets('pending: Check Payment Status re-checks that transaction',
        (tester) async {
      final h = await pumpWalletWithPushedCopy(tester);
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      h.iap.purchases.add([_paid('8002', token: _serverToken)]);
      await tester.pumpAndSettle();
      expect(inDialog('Payment Processing'), findsOneWidget);
      expect(inDialog('Transaction reference: 8002'), findsOneWidget);

      h.wallet.retryOutcome = 'CREDITED';
      await tester.tap(inDialog('Check Payment Status'));
      await tester.pumpAndSettle();
      expect(h.wallet.log.sublist(h.wallet.log.length - 2),
          ['status:8002', 'retry:8002']);
      expect(find.text('Wallet Recharge Successful'), findsOneWidget);
      expect(h.iap.finished, ['8002']);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Wallet Recharge Successful'), findsNothing,
          reason: 'the credit found by the check is not announced twice');
      await tearDownScreens(tester, h);
    });

    testWidgets('closing a pending dialog keeps the pending record',
        (tester) async {
      final h = await pumpWalletWithPushedCopy(tester);
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      h.iap.purchases.add([_paid('8003', token: _serverToken)]);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(h.service.pendingTransactions.single.transactionId, '8003');
      final attempt = h.service.rechargeHistory.single;
      expect(attempt.attempt.transactionId, '8003');
      expect(
          find.byKey(ValueKey('apple-recharge-${attempt.localId}'),
              skipOffstage: false),
          findsOneWidget,
          reason: 'still listed after closing the dialog');
      await tearDownScreens(tester, h);
    });

    testWidgets('under review: reference and Contact Support', (tester) async {
      final h = await pumpWalletWithPushedCopy(tester);
      h.wallet.verifyOutcome = 'MANUAL_REVIEW_REQUIRED';
      await h.service.buyProduct(_details());
      h.iap.purchases.add([_paid('8004', token: _serverToken)]);
      await tester.pumpAndSettle();
      expect(inDialog('Payment Under Review'), findsOneWidget);
      expect(inDialog('Transaction reference: 8004'), findsOneWidget);
      expect(inDialog('Contact Support'), findsOneWidget);
      expect(h.iap.finished, isEmpty);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tearDownScreens(tester, h);
    });
  });

  group('status mapping', () {
    test('Apple messages map to the six customer states', () {
      PaymentStatusKind? kind(AppleIapDialogType type) => appleIapStatusUpdate(
              AppleIapUserMessage(type: type, title: '', message: ''))
          ?.kind;
      expect(kind(AppleIapDialogType.success), PaymentStatusKind.success);
      expect(kind(AppleIapDialogType.restored), PaymentStatusKind.success);
      expect(
          kind(AppleIapDialogType.verification), PaymentStatusKind.confirming);
      expect(kind(AppleIapDialogType.verificationPending),
          PaymentStatusKind.pending);
      expect(kind(AppleIapDialogType.network), PaymentStatusKind.interrupted);
      expect(kind(AppleIapDialogType.requiresSupport),
          PaymentStatusKind.underReview);
      expect(kind(AppleIapDialogType.cancelled), PaymentStatusKind.cancelled);
      expect(kind(AppleIapDialogType.failed), PaymentStatusKind.unsuccessful);
      // Nothing was charged: why the purchase could not start.
      PaymentStatusKind? notStarted(String notice) => appleIapStatusUpdate(
              AppleIapUserMessage(
                  type: AppleIapDialogType.notStarted,
                  title: '',
                  message: '',
                  notice: notice))
          ?.kind;
      expect(notStarted('offline_before_payment'), PaymentStatusKind.noInternet);
      expect(notStarted('service_unavailable'),
          PaymentStatusKind.serviceUnavailable);
      expect(notStarted('not_started'), PaymentStatusKind.notStarted);
      expect(kind(AppleIapDialogType.pending), isNull);
      expect(kind(AppleIapDialogType.unavailable), isNull);
    });
  });

  group('account token', () {
    test('round-trips and is a valid UUID', () {
      final token = AppleIapService.accountTokenFor(123456);
      expect(
        RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-8[0-9a-f]{3}-[0-9a-f]{12}$')
            .hasMatch(token),
        isTrue,
      );
      expect(AppleIapService.userIdFromAccountToken(token), 123456);
      expect(
          AppleIapService.userIdFromAccountToken(token.toUpperCase()), 123456);
      expect(
        AppleIapService.userIdFromAccountToken(
            '123e4567-e89b-12d3-a456-426614174000'),
        isNull,
      );
      expect(AppleIapService.userIdFromAccountToken(null), isNull);
    });
  });

  group('wallet parity (final_ott)', () {
    test('a redelivered, already credited transaction leaves no pending record',
        () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9101', token: _serverToken));
      await h.deliver(_paid('9101', token: _serverToken)); // redelivery
      h.unfinished = [_unfinished('9101', token: _serverToken)];
      await h.service.recoverPendingTransactions(reason: 'launch');
      expect(h.wallet.calls, ['9101'], reason: 'credited once');
      expect(h.service.pendingTransactions, isEmpty);
      expect(await AppleIapPendingStore(storage: h.storage).all(), isEmpty);
      h.dispose();
    });

    test('an unconfirmed earlier payment blocks a new purchase', () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      h.wallet.retryOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9102', token: _serverToken));
      h.service.consumeMessage();
      final tokenCalls = h.wallet.accountTokenCalls;

      await h.service.buyProduct(_details());
      await _settle();
      expect(h.iap.buyCalls, 1, reason: 'Apple sheet not opened again');
      expect(h.wallet.accountTokenCalls, tokenCalls);
      final message = h.service.pendingMessage!;
      expect(message.type, AppleIapDialogType.verificationPending);
      expect(message.reference, '9102');
      expect(h.service.isBusy, isFalse);
      expect(h.service.pendingTransactions.single.transactionId, '9102');
      h.dispose();
    });

    test('once credited, a new purchase is allowed again', () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9103', token: _serverToken));
      h.wallet.retryOutcome = 'CREDITED';
      await h.service.checkTransaction('9103');
      expect(h.service.pendingTransactions, isEmpty);

      await h.service.buyProduct(_details());
      expect(h.iap.buyCalls, 2);
      h.dispose();
    });

    test('a transaction under review does not block a new purchase', () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'MANUAL_REVIEW_REQUIRED';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9104', token: _serverToken));
      expect(h.service.pendingTransactions.single.requiresSupport, isTrue);
      await h.service.buyProduct(_details());
      expect(h.iap.buyCalls, 2);
      h.dispose();
    });

    test('another account\'s pending payment does not block this account',
        () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      h.wallet.retryOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9105', token: _serverToken));
      h.userId = 8;
      await h.service.buyProduct(_details());
      expect(h.iap.buyCalls, 2);
      h.dispose();
    });

    test('logout and account switch re-scope the pending list', () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      h.wallet.retryOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9106', token: _serverToken));
      expect(h.service.pendingTransactions.single.transactionId, '9106');

      h.userId = null; // logout
      h.session.value++;
      await _settle();
      expect(h.service.pendingTransactions, isEmpty);
      expect(h.service.pendingMessage, isNull);

      final beforeOther = h.wallet.log.length;
      h.userId = 8; // another account signs in
      h.session.value++;
      await _settle();
      expect(h.service.pendingTransactions, isEmpty,
          reason: "user 7's recharge is never shown to user 8");
      expect(h.wallet.log.sublist(beforeOther), isEmpty,
          reason: 'never checked on behalf of user 8');

      h.wallet.retryOutcome = 'CREDITED';
      final before = h.wallet.log.length;
      h.userId = 7; // the owner signs back in: re-checked at once
      h.session.value++;
      await _settle();
      expect(h.wallet.log.sublist(before), contains('retry:9106'));
      expect(h.service.pendingTransactions, isEmpty);
      expect(h.iap.finished, ['9106']);
      h.dispose();
    });

    test('a profile refresh for the same user does not re-run recovery',
        () async {
      final h = _Harness();
      await h.service.initialize();
      final before = h.wallet.log.length;
      h.session.value++;
      await _settle();
      expect(h.wallet.log.length, before);
      h.dispose();
    });
  });

  group('recharge history (local attempts, Android parity)', () {
    AppleRechargeHistoryItem only(_Harness h) =>
        h.service.rechargeHistory.single;

    test('Buy records the attempt before the Apple sheet opens', () async {
      final h = _Harness();
      await h.service.initialize();
      expect(h.service.rechargeHistory, isEmpty,
          reason: 'opening the recharge screen creates nothing');
      h.iap.buyError = null;
      final buy = h.service.buyProduct(_details());
      final again = h.service.buyProduct(_details()); // double tap
      await Future.wait([buy, again]);
      expect(h.iap.buyCalls, 1);
      final item = only(h);
      final attempt = item.attempt;
      expect(attempt.userId, 7);
      expect(attempt.productId, _product);
      expect(attempt.walletAmount, 199);
      expect(attempt.displayPrice, '₹199');
      expect(attempt.currencyCode, 'INR');
      expect(attempt.stage, AppleRechargeStage.purchasing);
      expect(attempt.hasTransaction, isFalse);
      // Apple sheet open: nothing paid yet ("pending", not "processing").
      expect(item.status, AppleRechargeUiStatus.pending);
      expect(item.canDismiss, isFalse, reason: 'purchase in progress');
      final stored = await AppleIapPendingStore(storage: h.storage)
          .attempt(attempt.localId);
      expect(stored?.stage, AppleRechargeStage.purchasing,
          reason: 'persisted (survives a restart)');
      h.dispose();
    });

    test('paid then credited: the same attempt, linked and closed', () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.creditedAmount = 139.3;
      await h.service.buyProduct(_details());
      final localId = only(h).localId;
      await h.deliver(_paid('9401', token: _serverToken));
      await h.deliver(_paid('9401', token: _serverToken)); // duplicate
      final item = only(h);
      expect(item.localId, localId);
      expect(item.attempt.transactionId, '9401');
      expect(item.status, AppleRechargeUiStatus.successful);
      expect(item.attempt.creditedAmount, 139.3);
      expect(item.attempt.walletHistoryId, 501);
      expect(h.wallet.calls, ['9401'], reason: 'one credit request');
      h.dispose();
    });

    test('paid but not credited: Payment Confirmation Pending', () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9402', token: _serverToken));
      final item = only(h);
      expect(item.status, AppleRechargeUiStatus.confirmationPending);
      expect(item.canCheckStatus, isTrue);
      expect(item.canDismiss, isFalse, reason: 'a payment exists');
      h.dispose();
    });

    test('cancel, StoreKit error and Ask to Buy update the attempt', () async {
      Future<AppleRechargeHistoryItem> run(PurchaseStatus status) async {
        final h = _Harness();
        await h.service.initialize();
        await h.service.buyProduct(_details());
        await h.deliver(_status(status));
        final item = only(h);
        h.dispose();
        return item;
      }

      final cancelled = await run(PurchaseStatus.canceled);
      expect(cancelled.status, AppleRechargeUiStatus.cancelled);
      expect(cancelled.canCheckStatus, isFalse);
      final failed = await run(PurchaseStatus.error);
      expect(failed.status, AppleRechargeUiStatus.unsuccessful);
      final deferred = await run(PurchaseStatus.pending);
      expect(deferred.status, AppleRechargeUiStatus.pending);
      expect(deferred.canCheckStatus, isTrue);
    });

    test('account token unavailable: not started, sheet never opened',
        () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.accountTokenError = TimeoutException('t');
      await h.service.buyProduct(_details());
      expect(h.iap.buyCalls, 0);
      final item = only(h);
      expect(item.attempt.stage, AppleRechargeStage.notStarted);
      expect(item.status, AppleRechargeUiStatus.cancelled);
      h.dispose();
    });

    test('a blocked purchase (earlier payment pending) creates no attempt',
        () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      h.wallet.retryOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9403', token: _serverToken));
      await h.service.buyProduct(_details());
      expect(h.service.rechargeHistory, hasLength(1));
      h.dispose();
    });

    test('restart: an attempt without an Apple payment is closed safely',
        () async {
      final storage = MemoryAppleIapKeyValueStore();
      final first = _Harness(storage: storage);
      await first.service.initialize();
      first.iap.buyError = null;
      await first.service.buyProduct(_details()); // sheet open...
      first.dispose(); // ...and the app is killed

      final second = _Harness(storage: storage);
      await second.service.startMonitoring(); // StoreKit: nothing unfinished
      final item = only(second);
      expect(item.attempt.stage, AppleRechargeStage.notStarted);
      expect(item.status, AppleRechargeUiStatus.cancelled);
      expect(second.wallet.log, isEmpty,
          reason: 'no status request without a transaction ID');
      second.dispose();
    });

    test('restart: a payment completed while the app was closed is linked',
        () async {
      final storage = MemoryAppleIapKeyValueStore();
      final first = _Harness(storage: storage);
      await first.service.initialize();
      await first.service.buyProduct(_details());
      final localId = only(first).localId;
      first.dispose();

      final second = _Harness(storage: storage)
        ..unfinished = [_unfinished('9404', token: _serverToken)];
      await AppleIapPendingStore(storage: storage)
          .rememberAccountToken(_serverToken, 7);
      await second.service.startMonitoring();
      final item = only(second);
      expect(item.localId, localId, reason: 'same attempt, not a new row');
      expect(item.attempt.transactionId, '9404');
      expect(item.status, AppleRechargeUiStatus.successful);
      expect(second.iap.finished, ['9404']);
      second.dispose();
    });

    test('query failure: the attempt stays Interrupted (never assumed unpaid)',
        () async {
      final storage = MemoryAppleIapKeyValueStore();
      final first = _Harness(storage: storage);
      await first.service.initialize();
      await first.service.buyProduct(_details());
      first.dispose();

      final second = _Harness(storage: storage)
        ..unfinishedError = PlatformException(code: 'x');
      await second.service.startMonitoring();
      final item = only(second);
      expect(item.status, AppleRechargeUiStatus.interrupted);
      expect(item.canDismiss, isTrue);
      expect(item.canCheckStatus, isTrue);
      second.dispose();
    });

    test('an unfinished transaction without an attempt gets one', () async {
      final h = _Harness()
        ..unfinished = [_unfinished('9405', owner: 7)];
      h.wallet.script.add(TimeoutException('t'));
      await h.service.startMonitoring();
      final item = only(h);
      expect(item.attempt.transactionId, '9405');
      expect(item.attempt.walletAmount, 199);
      expect(item.status, AppleRechargeUiStatus.confirmationPending);
      h.dispose();
    });

    test('check without a transaction: StoreKit first, no status API',
        () async {
      final storage = MemoryAppleIapKeyValueStore();
      final first = _Harness(storage: storage);
      await first.service.initialize();
      await first.service.buyProduct(_details());
      first.dispose();
      final second = _Harness(storage: storage)
        ..unfinishedError = PlatformException(code: 'x');
      await second.service.startMonitoring();
      final localId = only(second).localId;

      second.unfinishedError = null; // StoreKit answers now: nothing paid
      final message = await second.service.checkAttempt(localId);
      expect(message?.type, AppleIapDialogType.cancelled);
      expect(message?.notice, 'no_payment_found');
      expect(second.wallet.log, isEmpty);
      expect(only(second).attempt.stage, AppleRechargeStage.notStarted);
      second.dispose();
    });

    test('check while offline: saved, no request, no failure', () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9406', token: _serverToken));
      final before = h.wallet.log.length;
      h.online = false;
      final message = await h.service.checkAttempt(only(h).localId);
      expect(message?.notice, 'no_internet');
      expect(message?.type, AppleIapDialogType.verificationPending);
      expect(h.wallet.log.length, before);
      expect(only(h).status, AppleRechargeUiStatus.confirmationPending);
      h.dispose();
    });

    test('check timeout keeps the payment unresolved (not failed)', () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9407', token: _serverToken));
      h.wallet.statusScript.add(TimeoutException('t'));
      final message = await h.service.checkAttempt(only(h).localId);
      // A timeout is not a connection loss: still "processing", with a
      // could-not-check note (never "interrupted", never failed).
      expect(message?.type, AppleIapDialogType.verificationPending);
      expect(message?.notice, 'timeout');
      expect(appleIapStatusUpdate(message!)?.kind,
          PaymentStatusKind.confirmationPending);
      expect(only(h).status, AppleRechargeUiStatus.confirmationPending);
      expect(only(h).attempt.lastCheckedAt, isNotNull);
      expect(only(h).attempt.checks, 1);
      h.dispose();
    });

    test('concurrent checks of one attempt share one request', () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      h.wallet.retryOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9408', token: _serverToken));
      final localId = only(h).localId;
      final before = h.wallet.statusChecks;
      await Future.wait([
        h.service.checkAttempt(localId),
        h.service.checkAttempt(localId),
        h.service.checkAttempt(localId),
      ]);
      expect(h.wallet.statusChecks - before, 1);
      h.dispose();
    });

    test("another account cannot see or check the attempt", () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9409', token: _serverToken));
      final localId = only(h).localId;
      h.userId = 8;
      h.session.value++;
      await _settle();
      expect(h.service.rechargeHistory, isEmpty);
      expect(await h.service.checkAttempt(localId), isNull);
      h.userId = 7;
      h.session.value++;
      await _settle();
      expect(only(h).localId, localId);
      h.dispose();
    });

    test('dismiss: only an attempt that never got an Apple payment', () async {
      final storage = MemoryAppleIapKeyValueStore();
      final first = _Harness(storage: storage);
      await first.service.initialize();
      await first.service.buyProduct(_details());
      first.dispose();
      final second = _Harness(storage: storage)
        ..unfinishedError = PlatformException(code: 'x');
      await second.service.startMonitoring();
      await second.service.dismissAttempt(only(second).localId);
      expect(only(second).status, AppleRechargeUiStatus.cancelled);
      second.dispose();

      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9410', token: _serverToken));
      await h.service.dismissAttempt(only(h).localId);
      expect(only(h).status, AppleRechargeUiStatus.confirmationPending,
          reason: 'a paid attempt is never dismissed');
      h.dispose();
    });

    test('under review and refunded-before-credit states', () async {
      Future<AppleRechargeHistoryItem> run(String outcome) async {
        final h = _Harness();
        await h.service.initialize();
        h.wallet.verifyOutcome = outcome;
        await h.service.buyProduct(_details());
        await h.deliver(_paid('9411', token: _serverToken));
        final item = only(h);
        h.dispose();
        return item;
      }

      expect((await run('MANUAL_REVIEW_REQUIRED')).status,
          AppleRechargeUiStatus.underReview);
      expect((await run('NOT_CREDITED')).status,
          AppleRechargeUiStatus.underReview);
    });

    test('closed attempts are pruned (credited 1 day, others 7 days)',
        () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9412', token: _serverToken)); // credited
      h.wallet.accountTokenError = TimeoutException('t');
      await h.service.buyProduct(_details()); // not started
      expect(h.service.rechargeHistory, hasLength(2));
      h.now = h.now.add(const Duration(days: 2));
      await h.service.recoverPendingTransactions(reason: 'manual');
      expect(h.service.rechargeHistory.single.attempt.stage,
          AppleRechargeStage.notStarted);
      h.now = h.now.add(const Duration(days: 6));
      await h.service.recoverPendingTransactions(reason: 'manual');
      expect(h.service.rechargeHistory, isEmpty);
      h.dispose();
    });

    test('a stale result is not shown when a recharge screen opens', () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_status(PurchaseStatus.canceled)); // no screen open
      expect(h.service.pendingMessage?.type, AppleIapDialogType.cancelled);
      h.service.attachScreen(Object());
      expect(h.service.pendingMessage, isNull);
      h.dispose();
    });

    test('product load failure is shown inline, never as a pop-up',
        () async {
      final h = _Harness();
      h.iap.available = false;
      await h.service.initialize();
      expect(h.service.pendingMessage, isNull);
      expect(h.service.errorMessage, isNotNull);
      h.dispose();
    });
  });

  group('backend credited by an Apple server notification (mocked backend)',
      () {
    // These use a mocked backend ledger: they verify how the app reacts when
    // the backend has already credited a transaction. They do not verify
    // that Apple delivers notifications to the backend.

    /// Buys, then the app's verify never reaches the backend (timeout); the
    /// mocked backend then credits the transaction as a notification would.
    Future<_Harness> paidButInterrupted({MemoryAppleIapKeyValueStore? storage}) async {
      final h = _Harness(storage: storage);
      await h.service.initialize();
      h.wallet.script.add(TimeoutException('verify interrupted'));
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9601', token: _serverToken));
      expect(h.iap.finished, isEmpty);
      expect(h.service.rechargeHistory.single.status,
          AppleRechargeUiStatus.confirmationPending);
      expect(h.wallet.ledger['9601'], isNull,
          reason: 'the verify request never reached the backend');
      return h;
    }

    void creditedByNotification(_Harness h) {
      h.wallet.ledger['9601'] = 'CREDITED';
      h.wallet.creditedAmount = 139.3;
    }

    test('restart: found via status only, finished, same record, refreshed',
        () async {
      final storage = MemoryAppleIapKeyValueStore();
      final first = await paidButInterrupted(storage: storage);
      final localId = first.service.rechargeHistory.single.localId;
      first.dispose(); // the app is closed

      final second = _Harness(storage: storage)
        ..unfinished = [_unfinished('9601', token: _serverToken)];
      creditedByNotification(second);
      await second.service.startMonitoring(); // app launch

      expect(second.wallet.log, ['status:9601'],
          reason: 'no verify, no retry, no new account token');
      expect(second.iap.buyCalls, 0, reason: 'no new payment');
      expect(second.iap.finished, ['9601']);
      final item = second.service.rechargeHistory.single;
      expect(item.localId, localId, reason: 'the same local record');
      expect(item.status, AppleRechargeUiStatus.successful);
      expect(item.attempt.creditedAmount, 139.3);
      expect(item.attempt.walletHistoryId, 501);
      expect(second.service.pendingTransactions, isEmpty);
      expect(second.walletRefreshes, 1, reason: 'balance + history refresh');
      expect(second.background.single.creditedAmount, 139.3,
          reason: 'a notice, not a dialog over another screen');
      second.dispose();
    });

    test('app open: reconnecting finds the credit', () async {
      final h = await paidButInterrupted();
      creditedByNotification(h);
      final before = h.wallet.log.length;
      h.connectivity.add([ConnectivityResult.wifi]);
      await _settle();
      expect(h.wallet.log.sublist(before), ['status:9601']);
      expect(h.iap.finished, ['9601']);
      expect(h.service.rechargeHistory.single.status,
          AppleRechargeUiStatus.successful);
      h.dispose();
    });

    test('app open: returning to the foreground finds the credit', () async {
      final h = await paidButInterrupted();
      creditedByNotification(h);
      h.service.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await _settle();
      expect(h.wallet.log.last, 'status:9601');
      expect(h.iap.finished, ['9601']);
      h.dispose();
    });

    test('opening the wallet re-checks now (throttled to once per 30 s)',
        () async {
      final h = await paidButInterrupted();
      creditedByNotification(h);
      final before = h.wallet.log.length;
      await h.service.initialize(); // within 30 s of the first open
      await _settle();
      expect(h.wallet.log.length, before, reason: 'throttled');
      h.now = h.now.add(const Duration(seconds: 31));
      await h.service.initialize(); // wallet opened again
      await _settle();
      expect(h.wallet.log.sublist(before), ['status:9601']);
      expect(h.iap.finished, ['9601']);
      h.dispose();
    });

    test('the scheduled retry finds the credit', () async {
      final h = await paidButInterrupted();
      creditedByNotification(h);
      h.now = h.now.add(const Duration(seconds: 16));
      await h.service.recoverPendingTransactions(reason: 'retry_timer');
      expect(h.wallet.log.last, 'status:9601');
      expect(h.iap.finished, ['9601']);
      h.dispose();
    });

    test('Check Payment Status: success with the backend amount', () async {
      final h = await paidButInterrupted();
      creditedByNotification(h);
      final message = await h.service
          .checkAttempt(h.service.rechargeHistory.single.localId);
      expect(appleIapStatusUpdate(message!)?.kind, PaymentStatusKind.success);
      expect(message.creditedAmount, 139.3);
      expect(h.wallet.calls, ['9601'], reason: 'only the original verify');
      expect(h.iap.finished, ['9601']);
      expect(h.walletRefreshes, 1);
      h.dispose();
    });

    test('a late duplicate StoreKit callback changes nothing', () async {
      final h = await paidButInterrupted();
      creditedByNotification(h);
      await h.service.recoverPendingTransactions(reason: 'manual', force: true);
      final calls = h.wallet.log.length;
      await h.deliver(_paid('9601', token: _serverToken));
      expect(h.wallet.log.length, calls, reason: 'no new backend request');
      expect(h.service.rechargeHistory, hasLength(1));
      expect(h.service.pendingTransactions, isEmpty);
      h.dispose();
    });

    test('refunded after the notification credit: never shown as success',
        () async {
      final h = await paidButInterrupted();
      h.wallet.ledger['9601'] = 'REFUNDED';
      await h.service.recoverPendingTransactions(reason: 'manual', force: true);
      expect(h.iap.finished, isEmpty);
      expect(h.service.rechargeHistory.single.status,
          isNot(AppleRechargeUiStatus.successful));
      expect(h.service.pendingTransactions.single.requiresSupport, isTrue);
      h.dispose();
    });

    testWidgets('history: the credited record is hidden once the backend '
        'history shows it (no duplicate rows)', (tester) async {
      // Set-up uses real timers (outside the widget test's fake clock).
      final h = (await tester.runAsync(() async {
        final h = await paidButInterrupted();
        creditedByNotification(h);
        await h.service
            .recoverPendingTransactions(reason: 'manual', force: true);
        return h;
      }))!;
      final walletProvider = WalletProvider(
        walletService: h.wallet,
        balanceRefreshDelays: const [],
        currentUserId: () async => h.userId,
      );
      Future<void> pump(Set<String> ids) => tester.pumpWidget(MultiProvider(
            providers: [
              ChangeNotifierProvider<AppleIapService>.value(value: h.service),
              ChangeNotifierProvider<WalletProvider>.value(
                  value: walletProvider),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: Builder(
                  builder: (context) => AppleConfirmedRechargeList(
                    items: context
                        .watch<AppleIapService>()
                        .confirmedNotInHistory(
                          backendHistoryIds: ids,
                          historyLoaded: true,
                        ),
                  ),
                ),
              ),
            ),
          ));
      await pump(const {});
      expect(find.text('Successful'), findsOneWidget);
      await pump(const {'501'}); // backend history now has the entry
      expect(find.text('Successful'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      h.dispose();
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('Apple Account verification (sign-in before the purchase)', () {
    // StoreKit errors as the plugin delivers them: the native error's
    // description is the PlatformException code.
    final accountError = PlatformException(
      code: 'Error Domain=AKAuthenticationError Code=-7005 "(null)" '
          'UserInfo={AKUsername=tester@example.com}',
      message: 'NSError',
    );
    final amsAuthError = PlatformException(
      code: 'Error Domain=AMSErrorDomain Code=6 "Authentication Failed"',
      message: 'NSError',
    );
    final otherError = PlatformException(
      code: 'Error Domain=SKErrorDomain Code=0 "(null)"',
      message: 'NSError',
    );

    test('detects Apple Account errors; logs domain and code only', () {
      expect(AppleIapService.isAppleAccountError(accountError), isTrue);
      expect(AppleIapService.isAppleAccountError(amsAuthError), isTrue);
      expect(AppleIapService.isAppleAccountError(otherError), isFalse);
      expect(AppleIapService.isAppleAccountError(TimeoutException('t')),
          isFalse);
      expect(AppleIapService.storeKitErrorSummary(accountError),
          'AKAuthenticationError/-7005');
      expect(AppleIapService.storeKitErrorSummary(accountError),
          isNot(contains('@')), reason: 'no account details in logs');
    });

    test('verification failed: failed attempt, no backend call, buttons free',
        () async {
      final h = _Harness();
      await h.service.initialize();
      h.iap.buyError = accountError;
      await h.service.buyProduct(_details());

      final item = h.service.rechargeHistory.single;
      expect(item.attempt.stage, AppleRechargeStage.failed);
      expect(item.attempt.reason, 'apple_account_verification');
      expect(item.status, AppleRechargeUiStatus.unsuccessful);
      expect(item.canCheckStatus, isFalse);
      final message = h.service.pendingMessage!;
      expect(appleIapStatusUpdate(message)?.kind,
          PaymentStatusKind.appleAccountVerification);
      expect(h.service.isBusy, isFalse, reason: 'Buy enabled again');
      expect(h.service.pendingTransactions, isEmpty);
      expect(h.wallet.calls, isEmpty, reason: 'no wallet verification');

      h.iap.buyError = null; // the customer retries
      h.service.consumeMessage();
      await h.service.buyProduct(_details());
      expect(h.iap.buyCalls, 2);
      h.dispose();
    });

    test('a thrown StoreKit cancellation is a cancellation', () async {
      final h = _Harness();
      await h.service.initialize();
      h.iap.buyError = PlatformException(
          code: 'userCancelled', message: 'StoreKitError');
      await h.service.buyProduct(_details());
      expect(AppleIapService.isStoreKitUserCancellation(h.iap.buyError!),
          isTrue);
      expect(h.service.rechargeHistory.single.status,
          AppleRechargeUiStatus.cancelled);
      expect(appleIapStatusUpdate(h.service.pendingMessage!)?.kind,
          PaymentStatusKind.cancelled);
      expect(h.service.isBusy, isFalse);
      h.dispose();
    });

    test('another StoreKit start failure stays "not started"', () async {
      final h = _Harness();
      await h.service.initialize();
      h.iap.buyError = otherError;
      await h.service.buyProduct(_details());
      expect(h.service.rechargeHistory.single.attempt.stage,
          AppleRechargeStage.notStarted);
      expect(appleIapStatusUpdate(h.service.pendingMessage!)?.kind,
          PaymentStatusKind.notStarted);
      h.dispose();
    });

    test('Apple sheet / sign-in open: Pending (not Processing), purchase '
        'buttons held, nothing to check yet', () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.buyProduct(_details()); // no StoreKit result yet
      final item = h.service.rechargeHistory.single;
      expect(item.attempt.stage, AppleRechargeStage.purchasing);
      expect(item.status, AppleRechargeUiStatus.pending);
      expect(item.canDismiss, isFalse);
      expect(h.service.isBusy, isTrue,
          reason: 'one Apple purchase at a time while Apple is answering');
      await h.service.buyProduct(_details());
      expect(h.iap.buyCalls, 1, reason: 'no second purchase meanwhile');
      expect(h.wallet.log.where((e) => !e.startsWith('account-token')),
          isEmpty, reason: 'no wallet verification without a transaction');

      // Apple's sign-in is cancelled: StoreKit reports cancelled.
      await h.deliver(_status(PurchaseStatus.canceled));
      expect(h.service.rechargeHistory.single.status,
          AppleRechargeUiStatus.cancelled);
      expect(h.service.isBusy, isFalse, reason: 'Buy enabled again');
      h.dispose();
    });

    test('paid, backend not reachable now: Payment Confirmation Pending',
        () {
      final kind = appleIapStatusUpdate(const AppleIapUserMessage(
        type: AppleIapDialogType.verificationPending,
        title: '',
        message: '',
        reference: '1',
        notice: 'timeout',
      ))?.kind;
      expect(kind, PaymentStatusKind.confirmationPending);
      expect(
          appleIapStatusUpdate(const AppleIapUserMessage(
            type: AppleIapDialogType.verificationPending,
            title: '',
            message: '',
            reference: '1',
          ))?.kind,
          PaymentStatusKind.pending);
    });
  });

  group('local StoreKit (Xcode) transactions never reach the backend', () {
    String xcodeJws(String id) {
      final payload = base64Url
          .encode(utf8.encode(jsonEncode({
            'transactionId': id,
            'environment': 'Xcode',
          })))
          .replaceAll('=', '');
      return 'eyJhbGciOiJFUzI1NiJ9.$payload.c2ln';
    }

    test('a local purchase is not verified, recorded or finished', () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9701', token: _serverToken, environment: 'Xcode'));
      expect(h.wallet.calls, isEmpty, reason: 'never sent to verify');
      expect(h.wallet.log.where((e) => e != 'account-token'), isEmpty);
      expect(h.service.pendingTransactions, isEmpty);
      expect(h.iap.finished, isEmpty, reason: 'StoreKit state untouched');
      final item = h.service.rechargeHistory.single;
      expect(item.attempt.stage, AppleRechargeStage.notStarted);
      expect(item.attempt.reason, 'local_storekit_test');
      expect(h.service.isBusy, isFalse);
      final message = h.service.pendingMessage!;
      expect(message.notice, 'local_storekit');
      final status = appleIapStatusUpdate(message)!;
      expect(status.kind, PaymentStatusKind.notStarted);
      expect(status.message, contains('not sent to Filmytell'));
      h.dispose();
    });

    test('the environment is read from the signed payload as well', () async {
      final h = _Harness();
      await h.service.initialize();
      await h.deliver(_paid('9702',
          token: _serverToken, environment: null, serverData: xcodeJws('9702')));
      expect(h.wallet.calls, isEmpty);
      expect(h.service.pendingTransactions, isEmpty);
      h.dispose();
    });

    test('an unfinished local transaction is ignored at launch', () async {
      final h = _Harness()
        ..unfinished = [
          _unfinished('9703', token: _serverToken, environment: 'Xcode'),
        ];
      await h.service.startMonitoring();
      expect(h.wallet.log, isEmpty);
      expect(h.service.pendingTransactions, isEmpty);
      expect(h.service.rechargeHistory, isEmpty);
      expect(h.iap.finished, isEmpty);
      h.dispose();
    });

    test('Sandbox and Production transactions are unaffected', () async {
      for (final env in ['Sandbox', 'Production']) {
        final h = _Harness();
        await h.service.initialize();
        await h.deliver(_paid('9704', token: _serverToken, environment: env));
        expect(h.wallet.calls, ['9704'], reason: env);
        h.dispose();
      }
    });

    test('an automated test with its own fake backend may opt in', () async {
      final h = _Harness(allowLocalStoreKit: true);
      await h.service.initialize();
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9705', token: _serverToken, environment: 'Xcode'));
      expect(h.wallet.calls, ['9705']);
      expect(h.iap.finished, ['9705']);
      h.dispose();
    });
  });

  group('recharge history widgets', () {
    Future<_Harness> pumpWallet(WidgetTester tester, {_Harness? harness}) async {
      tester.view.physicalSize = const Size(400, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final h = harness ?? _Harness();
      final walletProvider = WalletProvider(
        walletService: h.wallet,
        balanceRefreshDelays: const [],
        currentUserId: () async => h.userId,
      );
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<AppleIapService>.value(value: h.service),
          ChangeNotifierProvider<WalletProvider>.value(value: walletProvider),
          ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const AppleWalletRechargeScreen(),
        ),
      ));
      await tester.pumpAndSettle();
      return h;
    }

    Future<void> tearDownScreen(WidgetTester tester, _Harness h) async {
      await tester.pumpWidget(const SizedBox());
      h.dispose();
      debugDefaultTargetPlatformOverride = null;
    }

    Finder inDialog(String text) => find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(text),
        );

    testWidgets('tile: amount, method, date, status, reference; check credits',
        (tester) async {
      final h = await pumpWallet(tester);
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      h.wallet.retryOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      h.iap.purchases.add([_paid('9501', token: _serverToken)]);
      await tester.pumpAndSettle();
      await tester.tap(inDialog('Close'));
      await tester.pumpAndSettle();

      final item = h.service.rechargeHistory.single;
      final tile = find.byKey(ValueKey('apple-recharge-${item.localId}'));
      expect(tile, findsOneWidget);
      Finder inTile(String text) =>
          find.descendant(of: tile, matching: find.text(text));
      expect(inTile('Wallet Recharge'), findsOneWidget);
      expect(inTile('₹199.00'), findsOneWidget);
      expect(inTile('Apple In-App Purchase'), findsOneWidget);
      expect(inTile('Processing'), findsOneWidget);
      expect(inTile('30 Nov 2026, 12:00 PM'), findsOneWidget);
      expect(inTile('Transaction reference: 9501'), findsOneWidget);
      expect(inTile('Contact Support'), findsNothing);

      h.wallet.retryOutcome = 'CREDITED';
      await tester
          .tap(find.byKey(ValueKey('apple-recharge-check-${item.localId}')));
      await tester.pumpAndSettle();
      expect(h.wallet.log.sublist(h.wallet.log.length - 2),
          ['status:9501', 'retry:9501']);
      expect(inDialog('Wallet Recharge Successful'), findsOneWidget);
      expect(h.iap.finished, ['9501']);
      await tester.tap(inDialog('OK'));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('apple-recharge-${item.localId}')),
          findsNothing,
          reason: 'the recharge screen lists only payments still in progress');
      expect(h.service.rechargeHistory.single.status,
          AppleRechargeUiStatus.successful);
      await tearDownScreen(tester, h);
    });

    testWidgets('interrupted without a payment: Dismiss and a safe check',
        (tester) async {
      final storage = MemoryAppleIapKeyValueStore();
      final first = _Harness(storage: storage);
      await first.service.initialize();
      await first.service.buyProduct(_details());
      first.dispose();
      final h = _Harness(storage: storage)
        ..unfinishedError = PlatformException(code: 'x');
      await pumpWallet(tester, harness: h);
      final item = h.service.rechargeHistory.single;
      expect(find.text('Interrupted'), findsOneWidget);
      expect(find.byKey(ValueKey('apple-recharge-dismiss-${item.localId}')),
          findsOneWidget);

      h.unfinishedError = null;
      await tester
          .tap(find.byKey(ValueKey('apple-recharge-check-${item.localId}')));
      await tester.pumpAndSettle();
      expect(inDialog('Payment Cancelled'), findsOneWidget);
      expect(
          inDialog('No completed Apple payment was found for this recharge. '
              'No amount was charged.'),
          findsOneWidget);
      expect(h.wallet.log, isEmpty);
      await tester.tap(inDialog('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Interrupted'), findsNothing,
          reason: 'closed: no longer listed as in progress');
      expect(h.service.rechargeHistory.single.attempt.stage,
          AppleRechargeStage.notStarted);
      expect(h.service.previousRecharges, hasLength(1));
      await tearDownScreen(tester, h);
    });

    testWidgets('over 24 hours: needs-support text and Contact Support',
        (tester) async {
      final h = _Harness();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      h.wallet.retryOutcome = 'CREDIT_PENDING';
      await pumpWallet(tester, harness: h);
      await h.service.buyProduct(_details());
      h.iap.purchases.add([_paid('9502', token: _serverToken)]);
      await tester.pumpAndSettle();
      await tester.tap(inDialog('Close'));
      await tester.pumpAndSettle();
      h.now = h.now.add(const Duration(hours: 25));
      await h.service.recoverPendingTransactions(reason: 'manual');
      await tester.pumpAndSettle();
      expect(find.text('Unresolved for over 24 hours. Please contact support.'),
          findsOneWidget);
      expect(find.text('Contact Support'), findsOneWidget);
      await tearDownScreen(tester, h);
    });

    testWidgets('opening the recharge screen shows no payment pop-up',
        (tester) async {
      final h = _Harness();
      h.iap.available = false;
      await pumpWallet(tester, harness: h);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Wallet packages unavailable'), findsOneWidget);
      await tearDownScreen(tester, h);
    });

    testWidgets('one payment dialog at a time; an event is shown once',
        (tester) async {
      final h = await pumpWallet(tester);
      final context = tester.element(find.byType(AppleWalletRechargeScreen));
      const status = PaymentStatusUpdate(
          kind: PaymentStatusKind.pending, reference: '1');
      unawaited(showPaymentStatusDialog(context,
          status: status, eventKey: 'e1'));
      unawaited(showPaymentStatusDialog(context,
          status: status, eventKey: 'e2'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(inDialog('Close'));
      await tester.pumpAndSettle();
      unawaited(showPaymentStatusDialog(context,
          status: status, eventKey: 'e1'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing,
          reason: 'the same event is never shown twice');
      await tearDownScreen(tester, h);
    });
  });

  group('backend contract (Apple IAP integration doc)', () {
    // Payloads copied from the backend integration contract.
    const flatSuccess = {
      'transactionId': '1001',
      'originalTransactionId': '1001',
      'userId': 7,
      'productId': 'com.filmytell.wallet.99',
      'environment': 'Production',
      'currency': 'INR',
      'productWalletAmount': 99.0,
      'paymentStatus': 'VERIFIED',
      'walletCreditStatus': 'CREDITED',
      'walletHistoryId': 3,
      'creditedAmount': 69.3,
      'purchaseDate': 1796083200000,
      'verifiedAt': 1796083201000,
      'creditedAt': 1796083202000,
      'lastRecoveryAt': null,
      'recoveryAttempts': null,
      'success': true,
      'walletBalance': 253.3,
      'transaction_id': '1001',
      'duplicate': false,
    };
    Map<String, dynamic> view(Map<String, dynamic> changes) => {
          ...flatSuccess,
          'walletHistoryId': null,
          'creditedAmount': null,
          ...changes,
        }..removeWhere((k, _) => const [
              'success',
              'walletBalance',
              'transaction_id',
              'duplicate',
            ].contains(k));
    Map<String, dynamic> wrapped(
      Map<String, dynamic> data, {
      required int status,
      String message = 'Apple payment has no wallet credit.',
    }) =>
        {
          'message': message,
          'data': data,
          'statusCode': status,
          'total': null,
          'totalViews': null,
          'totalLikes': null,
          'totalRevenue': null,
          'success': status == 200,
        };
    Map<String, dynamic> errorEnvelope(int status, String code) => {
          'message': 'x',
          'data': {
            'errorCode': code,
            'appleErrorCode': code,
            'detail': 'x',
            'appleStatus': null,
            'environment': null,
          },
          'statusCode': status,
          'success': false,
        };

    Future<Object?> call(
      int status,
      Object body, {
      String id = '1001',
      String route = 'verify',
    }) async {
      final api = _FakeApi(http.Response(jsonEncode(body), status));
      final service = WalletService(apiHelper: api);
      try {
        return switch (route) {
          'status' => await service.getAppleIapTransactionStatus(id),
          'retry' => await service.retryAppleIapTransaction(id),
          _ => await service.verifyAppleIapPurchase(
              productId: 'com.filmytell.wallet.99',
              transactionId: id,
              signedTransactionInfo: 'a.b.c',
            ),
        };
      } catch (error) {
        return error;
      }
    }

    test('flat verify 200: credited, net amount, wallet history id', () async {
      final r = await call(200, flatSuccess) as AppleIapWalletVerificationResult;
      expect(r.isCredited, isTrue);
      expect(r.creditedAmount, 69.3);
      expect(r.walletHistoryId, 3);
      expect(r.walletBalance, 253.3);
      expect(r.paymentStatus, 'VERIFIED');
      expect(r.alreadyProcessed, isFalse);
    });

    test('duplicate: true is read as already processed', () async {
      final r = await call(200, {...flatSuccess, 'duplicate': true})
          as AppleIapWalletVerificationResult;
      expect(r.isCredited, isTrue);
      expect(r.alreadyProcessed, isTrue);
      expect(r.walletHistoryId, 3);
    });

    test('status 200 wraps the view under data', () async {
      final r = await call(
        200,
        wrapped(view({'walletCreditStatus': 'CREDIT_PENDING'}),
            status: 200, message: 'Apple transaction status.'),
        route: 'status',
      ) as AppleIapWalletVerificationResult;
      expect(r.status, AppleIapCreditStatus.creditPending);
      expect(r.transactionId, '1001');
    });

    test('409 refunded after credit: read (not thrown), refunded', () async {
      final r = await call(
        409,
        wrapped(
            view({
              'paymentStatus': 'REFUNDED',
              'walletCreditStatus': 'MANUAL_REVIEW_REQUIRED',
              'walletHistoryId': 3,
              'creditedAmount': 69.3,
            }),
            status: 409),
        route: 'retry',
      ) as AppleIapWalletVerificationResult;
      expect(r.status, AppleIapCreditStatus.refunded);
      expect(r.isCredited, isFalse);
    });

    test('409 revoked / refunded before credit (NOT_CREDITED)', () async {
      final revoked = await call(
        409,
        wrapped(
            view({
              'transactionId': '1002',
              'originalTransactionId': '1002',
              'paymentStatus': 'REVOKED',
              'walletCreditStatus': 'NOT_CREDITED',
            }),
            status: 409),
        id: '1002',
      ) as AppleIapWalletVerificationResult;
      expect(revoked.status, AppleIapCreditStatus.revoked);
      final closed = await call(
        409,
        wrapped(view({'walletCreditStatus': 'NOT_CREDITED'}), status: 409),
      ) as AppleIapWalletVerificationResult;
      expect(closed.status, AppleIapCreditStatus.notCredited);
    });

    test('409 legacy review: manual review', () async {
      final r = await call(
        409,
        wrapped(
            view({
              'paymentStatus': 'LEGACY_REVIEW',
              'walletCreditStatus': 'MANUAL_REVIEW_REQUIRED',
            }),
            status: 409),
      ) as AppleIapWalletVerificationResult;
      expect(r.status, AppleIapCreditStatus.manualReview);
    });

    test('CREDITED is never a credit without VERIFIED or with success:false',
        () async {
      final conflict = await call(
        409,
        wrapped(view({'walletCreditStatus': 'CREDITED'}), status: 409),
      ) as AppleIapWalletVerificationResult;
      expect(conflict.isCredited, isFalse);
      final review = await call(
          200, {...flatSuccess, 'paymentStatus': 'MANUAL_REVIEW'})
          as AppleIapWalletVerificationResult;
      expect(review.isCredited, isFalse);
      final refunded = await call(
          200, {...flatSuccess, 'paymentStatus': 'REFUNDED'})
          as AppleIapWalletVerificationResult;
      expect(refunded.status, AppleIapCreditStatus.refunded);
    });

    test('409 for a different transaction is a rejection', () async {
      final e = await call(
        409,
        wrapped(view({'walletCreditStatus': 'NOT_CREDITED'}), status: 409),
        id: '5555',
      );
      expect((e as AppleIapVerificationException).reason,
          'transaction_mismatch');
    });

    test('error envelopes are classified', () async {
      AppleIapVerificationException err(Object? e) =>
          e as AppleIapVerificationException;
      final invalid =
          err(await call(400, errorEnvelope(400, 'APPLE_IAP_REQUEST_INVALID')));
      expect(invalid.isTransient, isFalse);
      expect(
          err(await call(403, errorEnvelope(403, 'APPLE_IAP_OWNER_CONFLICT')))
              .isForbidden,
          isTrue);
      expect(
          err(await call(
                  404,
                  {
                    'message': 'Apple transaction not found.',
                    'data': null,
                    'statusCode': 404,
                    'success': false,
                  },
                  route: 'status'))
              .isNotFound,
          isTrue);
      expect(
          err(await call(
                  404, errorEnvelope(404, 'APPLE_IAP_TRANSACTION_NOT_FOUND'),
                  route: 'retry'))
              .isNotFound,
          isTrue);
      expect(
          err(await call(
                  502, errorEnvelope(502, 'APPLE_IAP_SERVICE_UNAVAILABLE')))
              .isTransient,
          isTrue);
      expect(
          err(await call(
                  500, errorEnvelope(500, 'APPLE_IAP_WALLET_CREDIT_FAILED')))
              .isTransient,
          isTrue);
      expect(
          err(await call(429, {
            'success': false,
            'message': 'Too many requests',
            'data': null,
            'statusCode': 429,
          }, route: 'retry'))
              .isTransient,
          isTrue);
      expect(
          err(await call(409, {'message': 'x', 'data': null}))
              .isTransient,
          isFalse,
          reason: '409 without a transaction view stays a rejection');
    });

    test('NOT_CREDITED: under review, never finished, no automatic retry',
        () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'NOT_CREDITED';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9301', token: _serverToken));
      expect(h.iap.finished, isEmpty);
      final record = h.service.pendingTransactions.single;
      expect(record.requiresSupport, isTrue);
      expect(record.waitsForManualCheck, isTrue);
      expect(h.service.pendingMessage?.type,
          AppleIapDialogType.requiresSupport);
      h.dispose();
    });

    test('a Sandbox transaction is retried with environment=Sandbox',
        () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9302', token: _serverToken)); // Sandbox
      expect(
          (await AppleIapPendingStore(storage: h.storage).get('9302'))
              ?.environment,
          'Sandbox');
      await h.service.checkTransaction('9302');
      expect(h.wallet.retryEnvironments.last, 'Sandbox');
      h.dispose();
    });

    test('environment from an unfinished transaction is kept for retry',
        () async {
      final h = _Harness()
        ..unfinished = [
          SK2Transaction(
            id: '9303',
            originalId: '9303',
            productId: _product,
            purchaseDate: '0',
            appAccountToken: AppleIapService.accountTokenFor(7),
            jsonRepresentation: jsonEncode({'environment': 'Production'}),
          ),
        ];
      await h.service.startMonitoring();
      expect(h.wallet.log, ['status:9303', 'retry:9303']);
      expect(h.wallet.retryEnvironments, ['Production']);
      h.dispose();
    });

    test('a duplicate credit found by a manual check is announced',
        () async {
      final h = _Harness();
      await h.service.initialize();
      h.wallet.verifyOutcome = 'CREDIT_PENDING';
      await h.service.buyProduct(_details());
      await h.deliver(_paid('9304', token: _serverToken));
      h.service.consumeMessage();
      h.wallet.alreadyProcessed = true; // e.g. credited by the server job
      h.wallet.retryOutcome = 'CREDITED';
      h.service.attachScreen(); // the recharge screen is open
      await h.service.checkPendingTransactions();
      expect(h.iap.finished, ['9304']);
      expect(h.service.pendingMessage?.type, isNot(AppleIapDialogType.pending),
          reason: 'not overwritten by "no unconfirmed payments found"');
      expect(h.service.pendingMessage?.alreadyProcessed, isTrue);
      h.dispose();
    });
  });

  group('pending store environment', () {
    test('environment persists and is filled in later, never replaced',
        () async {
      final storage = MemoryAppleIapKeyValueStore();
      final store = AppleIapPendingStore(storage: storage);
      await store.upsert(transactionId: '1', productId: _product);
      await store.upsert(
          transactionId: '1', productId: _product, environment: 'Sandbox');
      await store.upsert(
          transactionId: '1', productId: _product, environment: 'Production');
      final reloaded = await AppleIapPendingStore(storage: storage).get('1');
      expect(reloaded?.environment, 'Sandbox');
    });
  });

  group('pending store', () {
    test('owner is never replaced once bound', () async {
      final store =
          AppleIapPendingStore(storage: MemoryAppleIapKeyValueStore());
      await store.upsert(
          transactionId: '1', productId: _product, ownerUserId: 7);
      final again = await store.upsert(
          transactionId: '1', productId: _product, ownerUserId: 9);
      expect(again.ownerUserId, 7);
    });
  });

  group('WalletService Apple endpoints', () {
    Future<Object?> run(int status, Object body) async {
      final api = _FakeApi(
          http.Response(body is String ? body : jsonEncode(body), status));
      try {
        return await WalletService(apiHelper: api).verifyAppleIapPurchase(
          productId: _product,
          transactionId: '3001',
          signedTransactionInfo: 'a.b.c',
        );
      } catch (error) {
        return error;
      }
    }

    test('verify body: JWS, both id spellings as strings, no amount or user',
        () async {
      final api = _FakeApi(http.Response(
          jsonEncode({
            'success': true,
            'data': {'transactionId': '2000001204242986'},
          }),
          200));
      await WalletService(apiHelper: api).verifyAppleIapPurchase(
        productId: _product,
        transactionId: '2000001204242986',
        signedTransactionInfo: 'a.b.c',
      );
      expect(api.url, endsWith('api/apple/verify'));
      expect(api.sent, {
        'platform': 'IOS',
        'productId': _product,
        'transactionId': '2000001204242986',
        'transaction_id': '2000001204242986',
        'signedTransactionInfo': 'a.b.c',
      });
      expect(api.sent!['transactionId'], isA<String>());
    });

    test('verify sends the receipt only when given', () async {
      final api = _FakeApi(http.Response(jsonEncode({'success': true}), 200));
      await WalletService(apiHelper: api).verifyAppleIapPurchase(
        productId: _product,
        transactionId: '3001',
        signedTransactionInfo: 'a.b.c',
        receiptData: 'receipt',
      );
      expect(api.sent!['verificationData'], 'receipt');
    });

    test('walletCreditStatus is read from data or top level', () async {
      final nested = await run(200, {
        'data': {'walletCreditStatus': 'CREDITED', 'creditedAmount': 139.3},
      }) as AppleIapWalletVerificationResult;
      expect(nested.isCredited, isTrue);
      expect(nested.creditedAmount, 139.3);
      final top = await run(200, {'walletCreditStatus': 'CREDIT_PENDING'})
          as AppleIapWalletVerificationResult;
      expect(top.status, AppleIapCreditStatus.creditPending);
      final absent =
          await run(200, {'success': true}) as AppleIapWalletVerificationResult;
      expect(absent.status, isNull);
      expect(absent.isCredited, isFalse,
          reason: 'success:true alone is never a credit');
    });

    test('REFUNDED / REVOKED override a CREDITED status', () {
      AppleIapCreditStatus? parse(Map<String, dynamic> data) =>
          AppleIapWalletVerificationResult.fromBody(
            {'data': data},
            fallbackTransactionId: '1',
          ).status;
      expect(parse({'walletCreditStatus': 'CREDITED', 'status': 'REFUNDED'}),
          AppleIapCreditStatus.refunded);
      expect(
          parse({'walletCreditStatus': 'CREDITED', 'appleStatus': 'REVOKED'}),
          AppleIapCreditStatus.revoked);
      expect(parse({'walletCreditStatus': 'MANUAL_REVIEW_REQUIRED'}),
          AppleIapCreditStatus.manualReview);
      expect(
          parse({
            'walletCreditStatus': 'CREDIT_PENDING',
            'requiresSupport': true
          }),
          AppleIapCreditStatus.manualReview);
      expect(parse({'walletCreditStatus': 'SOMETHING_NEW'}),
          AppleIapCreditStatus.unknown);
    });

    test('HTTP classification', () async {
      AppleIapVerificationException err(Object? e) =>
          e as AppleIapVerificationException;
      expect(err(await run(400, {'message': 'bad'})).isTransient, isFalse);
      expect(err(await run(403, '{}')).isForbidden, isTrue);
      expect(err(await run(404, '{}')).isNotFound, isTrue);
      expect(err(await run(401, '{}')).isTransient, isTrue);
      expect(
          err(await run(502, '<html>Bad gateway</html>')).isTransient, isTrue);
    });

    test('a response for a different transaction is a rejection', () async {
      final error = await run(200, {
        'data': {'transactionId': '9999', 'walletCreditStatus': 'CREDITED'},
      });
      expect((error as AppleIapVerificationException).reason,
          'transaction_mismatch');
    });

    test('reads alreadyProcessed and never invents creditedAmount', () async {
      final result = await run(200, {
        'data': {
          'transactionId': '3001',
          'walletCreditStatus': 'CREDITED',
          'alreadyProcessed': true,
        },
      }) as AppleIapWalletVerificationResult;
      expect(result.alreadyProcessed, isTrue);
      expect(result.creditedAmount, isNull);
    });

    test('status and retry endpoints (environment only for Sandbox)',
        () async {
      final api = _FakeApi(http.Response(
          jsonEncode({
            'data': {'walletCreditStatus': 'CREDIT_PENDING'},
          }),
          200));
      final service = WalletService(apiHelper: api);
      await service.getAppleIapTransactionStatus('2000001204242986');
      expect(api.url, endsWith('api/apple-iap/transactions/2000001204242986'));
      expect(api.method, 'GET');
      await service.retryAppleIapTransaction('2000001204242986');
      expect(api.url,
          endsWith('api/apple-iap/transactions/2000001204242986/retry'));
      expect(api.method, 'POST');
      expect(api.url, isNot(contains('environment')));
      await service.retryAppleIapTransaction('2000001204242986',
          environment: 'Production');
      expect(api.url, isNot(contains('environment')));
      await service.retryAppleIapTransaction('2000001204242986',
          environment: 'Sandbox');
      expect(api.url,
          endsWith('transactions/2000001204242986/retry?environment=Sandbox'));
    });

    test('account token: data.appAccountToken must be a UUID', () async {
      Future<Object?> token(int status, Object body) async {
        final api = _FakeApi(http.Response(jsonEncode(body), status));
        try {
          final value =
              await WalletService(apiHelper: api).fetchAppleAccountToken();
          expect(api.url, endsWith('api/apple-iap/account-token'));
          expect(api.method, 'POST');
          return value;
        } catch (error) {
          return error;
        }
      }

      expect(
          await token(200, {
            'data': {'appAccountToken': _serverToken.toUpperCase()},
          }),
          _serverToken);
      expect(
          await token(200, {
            'data': {'appAccountToken': 'not-a-uuid'}
          }),
          isA<AppleIapAccountTokenException>());
      expect(
          await token(200, {'data': {}}), isA<AppleIapAccountTokenException>());
      expect(await token(500, {}), isA<AppleIapAccountTokenException>());
    });
  });
}

class _FakeApi extends ApiHelper {
  _FakeApi(this.response);

  final http.Response response;
  Map<String, dynamic>? sent;
  String? url;
  String? method;

  @override
  Future<dynamic> postApiWithBody(String url, Map<String, dynamic> data) async {
    this.url = url;
    method = 'POST';
    sent = data;
    return response;
  }

  @override
  Future<dynamic> getApi(String url) async {
    this.url = url;
    method = 'GET';
    return response;
  }
}

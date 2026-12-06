import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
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
import 'package:shared_preferences/shared_preferences.dart';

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
  Future<bool> isAvailable() async => true;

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

class _FakeWallet extends WalletService {
  final List<String> calls = [];

  /// signedTransactionInfo sent per call (null when absent).
  final List<String?> signed = [];

  /// Overrides for the success response.
  double? creditedAmount = -1; // -1: use the pack amount
  bool alreadyProcessed = false;

  /// Result per call; an Object is thrown, null means success.
  final List<Object?> script = [];

  @override
  Future<AppleIapWalletVerificationResult> verifyAppleIapPurchase({
    required String productId,
    required String transactionId,
    required int walletAmount,
    required String receiptData,
    String? signedTransactionInfo,
  }) async {
    calls.add(transactionId);
    signed.add(signedTransactionInfo);
    final outcome = script.isEmpty ? null : script.removeAt(0);
    if (outcome != null) throw outcome;
    return AppleIapWalletVerificationResult(
      success: true,
      message: 'ok',
      creditedAmount:
          creditedAmount == -1 ? walletAmount.toDouble() : creditedAmount,
      requestedAmount: walletAmount.toDouble(),
      transactionId: transactionId,
      alreadyProcessed: alreadyProcessed,
    );
  }
}

class _FakeReceipt extends AppleReceiptService {
  _FakeReceipt(InAppPurchase iap) : super(inAppPurchase: iap);

  @override
  Future<String> loadBase64AppReceipt() async => 'receipt';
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
  String product = _product,
  String? serverData,
}) =>
    SK2PurchaseDetails(
      productID: product,
      purchaseID: id,
      verificationData: PurchaseVerificationData(
        localVerificationData: jsonEncode({'environment': 'Sandbox'}),
        serverVerificationData: serverData ?? _jws(id),
        source: kIAPSource,
      ),
      transactionDate: '0',
      status: PurchaseStatus.purchased,
      appAccountToken:
          owner == null ? null : AppleIapService.accountTokenFor(owner),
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

SK2Transaction _unfinished(String id, {int? owner, bool withJws = true}) =>
    SK2Transaction(
      id: id,
      originalId: id,
      productId: _product,
      purchaseDate: '0',
      receiptData: withJws ? _jws(id) : null,
      appAccountToken:
          owner == null ? null : AppleIapService.accountTokenFor(owner),
    );

class _Harness {
  _Harness({MemoryAppleIapKeyValueStore? storage, this.userId = 7})
      : storage = storage ?? MemoryAppleIapKeyValueStore();

  final MemoryAppleIapKeyValueStore storage;
  final iap = _FakeIap();
  final wallet = _FakeWallet();
  final connectivity = StreamController<List<ConnectivityResult>>.broadcast();
  List<SK2Transaction> unfinished = [];
  int? userId;
  DateTime now = DateTime(2026, 11, 30, 12);
  final List<AppleIapUserMessage> background = [];
  int walletRefreshes = 0;

  late final AppleIapService service = AppleIapService(
    inAppPurchase: iap,
    walletService: wallet,
    receiptService: _FakeReceipt(iap),
    pendingStore: AppleIapPendingStore(storage: storage),
    unfinishedTransactions: () async =>
        unfinished.where((t) => !iap.finished.contains(t.id)).toList(),
    connectivityChanges: () => connectivity.stream,
    currentUserId: () async => userId,
    clock: () => now,
    isStoreKit2: () => true,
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

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  group('purchase flow', () {
    test('successful purchase is verified, credited once, then finished',
        () async {
      final h = _Harness();
      await h.service.initialize();
      await h.service.buyProduct(_details());
      expect(h.iap.lastAccountToken, AppleIapService.accountTokenFor(7));

      await h.deliver(_paid('1001', owner: 7));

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
      h.wallet.script.add(TimeoutException('response lost'));
      await h.service.initialize();
      await h.deliver(_paid('2004', owner: 7));
      await h.service.recoverPendingTransactions(force: true);
      expect(h.wallet.calls, ['2004', '2004']);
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
      // record still drives the retry.
      final second = _Harness(storage: storage);
      await second.service.startMonitoring();
      expect(second.wallet.calls, ['2006']);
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
      expect(message.requestedAmount, isNull);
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

    test('already processed replay is not announced as a new credit',
        () async {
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

  group('WalletService.verifyAppleIapPurchase', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({
        'loggedUser': jsonEncode({'id': 7}),
      });
    });

    Future<Object?> run(int status, String body) async {
      final api = _FakeApi(http.Response(body, status));
      try {
        await WalletService(apiHelper: api).verifyAppleIapPurchase(
          productId: _product,
          transactionId: '3001',
          walletAmount: 199,
          receiptData: 'receipt',
        );
        expect(
            api.sent!.keys.toSet(),
            {
              'userId',
              'platform',
              'productId',
              'transaction_id',
              'verificationData'
            },
            reason: 'request contract unchanged');
        return null;
      } catch (error) {
        return error;
      }
    }

    test('200 + success + same transaction: credited', () async {
      expect(
          await run(
              200, jsonEncode({'success': true, 'transactionId': '3001'})),
          isNull);
    });

    test('5xx (even an HTML page) is temporary', () async {
      final error = await run(502, '<html>Bad gateway</html>');
      expect(
          error,
          isA<AppleIapVerificationException>()
              .having((e) => e.isTransient, 'transient', isTrue));
    });

    test('401 expired session is temporary', () async {
      final error = await run(401, '{}');
      expect((error as AppleIapVerificationException).isTransient, isTrue);
    });

    test('400 is a rejection', () async {
      final error = await run(400, jsonEncode({'message': 'invalid'}));
      expect((error as AppleIapVerificationException).isTransient, isFalse);
    });

    test('200 without success is a rejection, never a credit', () async {
      final error = await run(200, jsonEncode({'message': 'ok'}));
      expect((error as AppleIapVerificationException).reason, 'not_verified');
    });

    test('signedTransactionInfo is sent only when available', () async {
      final api = _FakeApi(http.Response(
          jsonEncode({'success': true, 'transactionId': '3001'}), 200));
      await WalletService(apiHelper: api).verifyAppleIapPurchase(
        productId: _product,
        transactionId: '3001',
        walletAmount: 199,
        receiptData: 'receipt',
        signedTransactionInfo: 'a.b.c',
      );
      expect(api.sent!['signedTransactionInfo'], 'a.b.c');
      expect(api.sent!['verificationData'], 'receipt');
      expect(api.sent!.containsKey('wallet_amount'), isFalse,
          reason: 'the client never states the amount');
    });

    test('reads alreadyProcessed and never invents creditedAmount', () async {
      final api = _FakeApi(http.Response(
          jsonEncode({
            'success': true,
            'data': {'transactionId': '3001', 'alreadyProcessed': true},
          }),
          200));
      final result = await WalletService(apiHelper: api).verifyAppleIapPurchase(
        productId: _product,
        transactionId: '3001',
        walletAmount: 199,
        receiptData: 'receipt',
      );
      expect(result.alreadyProcessed, isTrue);
      expect(result.creditedAmount, isNull);
    });

    test('200 for a different transaction is a rejection', () async {
      final error = await run(
          200, jsonEncode({'success': true, 'transactionId': '9999'}));
      expect((error as AppleIapVerificationException).reason,
          'transaction_mismatch');
    });
  });
}

class _FakeApi extends ApiHelper {
  _FakeApi(this.response);

  final http.Response response;
  Map<String, dynamic>? sent;

  @override
  Future<dynamic> postApiWithBody(String url, Map<String, dynamic> data) async {
    sent = data;
    return response;
  }
}

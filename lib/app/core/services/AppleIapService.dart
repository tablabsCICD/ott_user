// ignore_for_file: file_names

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_storekit/in_app_purchase_storekit.dart';
import 'package:in_app_purchase_storekit/store_kit_2_wrappers.dart';
import 'package:ott/app/core/services/WalletService.dart';
import 'package:ott/app/core/services/apple_iap_log.dart';
import 'package:ott/app/core/services/apple_iap_pending_store.dart';
import 'package:ott/app/core/services/apple_receipt_service.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';

class AppleWalletPackage {
  const AppleWalletPackage({
    required this.walletAmount,
    required this.productId,
    required this.title,
  });

  final int walletAmount;
  final String productId;
  final String title;
}

enum AppleIapDialogType {
  success,
  failed,
  cancelled,
  network,
  unavailable,
  pending,
  restored,
  verification,

  /// Apple took the payment; the wallet credit is not yet confirmed.
  verificationPending,

  /// Automatic confirmation failed repeatedly; the user should contact support.
  requiresSupport,
}

/// Where the current (or most recent) purchase stands, for the UI.
enum AppleIapPurchasePhase {
  idle,
  initiated,
  pending,
  verificationPending,
  credited,
  failed,
  cancelled,
  recovering,
  requiresSupport,
}

class AppleIapUserMessage {
  const AppleIapUserMessage({
    required this.type,
    required this.title,
    required this.message,
    this.requestedAmount,
    this.creditedAmount,
    this.deductionAmount,
    this.deductionPercentage,
    this.deductionReason,
    this.operatingSystem,
    this.paymentGateway,
    this.settlementType,
  });

  final AppleIapDialogType type;
  final String title;
  final String message;
  final double? requestedAmount;
  final double? creditedAmount;
  final double? deductionAmount;
  final double? deductionPercentage;
  final String? deductionReason;
  final String? operatingSystem;
  final String? paymentGateway;
  final String? settlementType;
}

/// Apple IAP wallet recharge.
///
/// Completion rule: a paid transaction is finished only after the backend
/// confirms the wallet credit. Until then it stays unfinished in StoreKit and
/// in a local pending record, and is retried on launch, on resume, when
/// connectivity returns, on a backoff timer and on request.
class AppleIapService extends ChangeNotifier with WidgetsBindingObserver {
  AppleIapService({
    InAppPurchase? inAppPurchase,
    WalletService? walletService,
    AppleReceiptService? receiptService,
    AppleIapPendingStore? pendingStore,
    Future<List<SK2Transaction>> Function()? unfinishedTransactions,
    Stream<List<ConnectivityResult>> Function()? connectivityChanges,
    Future<int?> Function()? currentUserId,
    DateTime Function()? clock,
    bool Function()? isStoreKit2,
  })  : _iap = inAppPurchase ?? InAppPurchase.instance,
        _walletService = walletService ?? WalletService(),
        _receiptService =
            receiptService ?? AppleReceiptService(inAppPurchase: inAppPurchase),
        _store = pendingStore ?? AppleIapPendingStore(),
        _fetchUnfinished =
            unfinishedTransactions ?? SK2Transaction.unfinishedTransactions,
        _connectivityChanges =
            connectivityChanges ?? (() => Connectivity().onConnectivityChanged),
        _currentUserIdLoader = currentUserId ?? _loadCurrentUserId,
        _now = clock ?? DateTime.now,
        _isStoreKit2 = isStoreKit2 ??
            (() => InAppPurchaseStoreKitPlatform.isStoreKit2Enabled);

  static const List<AppleWalletPackage> packages = [
    AppleWalletPackage(
      walletAmount: 99,
      productId: 'com.filmytell.wallet.99',
      title: 'Filmytell Wallet ₹99',
    ),
    AppleWalletPackage(
      walletAmount: 199,
      productId: 'com.filmytell.wallet.199',
      title: 'Filmytell Wallet ₹199',
    ),
    AppleWalletPackage(
      walletAmount: 499,
      productId: 'com.filmytell.wallet.499',
      title: 'Filmytell Wallet ₹499',
    ),
    AppleWalletPackage(
      walletAmount: 999,
      productId: 'com.filmytell.wallet.999',
      title: 'Filmytell Wallet ₹999',
    ),
  ];

  static const Set<String> productIds = {
    'com.filmytell.wallet.99',
    'com.filmytell.wallet.199',
    'com.filmytell.wallet.499',
    'com.filmytell.wallet.999',
  };

  /// Delays between automatic retries after a temporary failure.
  static const List<Duration> retryBackoff = [
    Duration(seconds: 15),
    Duration(minutes: 1),
    Duration(minutes: 5),
    Duration(minutes: 15),
  ];

  /// Retry interval while waiting for the paying user to sign in.
  static const Duration ownerWaitInterval = Duration(minutes: 1);

  /// Retry interval while a different account is signed in.
  static const Duration otherAccountWaitInterval = Duration(minutes: 15);
  static const Duration _resumeThrottle = Duration(seconds: 30);
  static const String _duplicateProductCode =
      'storekit_duplicate_product_object';

  final InAppPurchase _iap;
  final WalletService _walletService;
  final AppleReceiptService _receiptService;
  final AppleIapPendingStore _store;
  final Future<List<SK2Transaction>> Function() _fetchUnfinished;
  final Stream<List<ConnectivityResult>> Function() _connectivityChanges;
  final Future<int?> Function() _currentUserIdLoader;
  final DateTime Function() _now;
  final bool Function() _isStoreKit2;

  /// Called when a credit is confirmed while the recharge screen is closed.
  VoidCallback? onWalletCredited;

  /// Shows a recovery result while the recharge screen is closed.
  void Function(AppleIapUserMessage message)? onBackgroundMessage;

  StreamSubscription<List<PurchaseDetails>>? _purchaseSubscription;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  Timer? _retryTimer;
  Future<AppleIapRecoverySummary>? _recoveryRun;
  DateTime? _lastResumeRecovery;
  List<ProductDetails> _products = [];
  Set<String> _notFoundProductIds = {};
  final Set<String> _verificationInProgress = {};

  /// StoreKit 2 signed transactions (JWS) by transaction ID, kept in memory
  /// only for the verification request: never persisted or logged.
  final Map<String, String> _signedTransactions = {};
  List<AppleIapPendingTransaction> _visiblePending = const [];

  bool _isAvailable = false;
  bool _isLoadingProducts = false;
  bool _isPurchasing = false;
  bool _isVerifying = false;
  bool _isRestoring = false;
  bool _isRecovering = false;
  bool _initialized = false;
  bool _monitoring = false;
  bool _disposed = false;
  int _attachedScreens = 0;
  int? _purchaseOwnerUserId;
  String? _activeProductId;
  String? _errorMessage;
  AppleIapUserMessage? _pendingMessage;
  AppleIapPurchasePhase _phase = AppleIapPurchasePhase.idle;

  bool get isAvailable => _isAvailable;
  bool get isLoadingProducts => _isLoadingProducts;
  bool get isPurchasing => _isPurchasing;
  bool get isVerifying => _isVerifying;
  bool get isRestoring => _isRestoring;
  bool get isRecovering => _isRecovering;
  bool get isMonitoring => _monitoring;
  bool get isBusy =>
      _isLoadingProducts || _isPurchasing || _isVerifying || _isRestoring;
  String? get activeProductId => _activeProductId;
  String? get errorMessage => _errorMessage;
  AppleIapUserMessage? get pendingMessage => _pendingMessage;
  AppleIapPurchasePhase get phase => _phase;
  List<ProductDetails> get products => List.unmodifiable(_products);
  Set<String> get notFoundProductIds => Set.unmodifiable(_notFoundProductIds);

  /// Paid transactions for the signed-in user whose credit is not confirmed.
  List<AppleIapPendingTransaction> get pendingTransactions => _visiblePending;

  bool get _isSupportedPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  ProductDetails? productFor(String productId) {
    for (final product in _products) {
      if (product.id == productId) return product;
    }
    return null;
  }

  /// UUID sent to Apple as `appAccountToken` so every transaction records
  /// which Filmytell account paid. Deterministic, so it survives reinstalls.
  static String accountTokenFor(int userId) =>
      '46494c4d-5459-4000-8000-${userId.toRadixString(16).padLeft(12, '0')}';

  /// The Filmytell user ID inside an [accountTokenFor] token, or null.
  static int? userIdFromAccountToken(String? token) {
    final value = token?.trim().toLowerCase() ?? '';
    const prefix = '46494c4d-5459-4000-8000-';
    if (value.length != prefix.length + 12 || !value.startsWith(prefix)) {
      return null;
    }
    return int.tryParse(value.substring(prefix.length), radix: 16);
  }

  static Future<int?> _loadCurrentUserId() async =>
      (await LocalSharePreferences.localSharePreferences.getUser())?.id;

  Future<int?> _currentUserId() async {
    try {
      return await _currentUserIdLoader();
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  /// Starts the app-wide purchase listener and recovery triggers. Call once at
  /// app startup; further calls do nothing.
  Future<void> startMonitoring() async {
    if (!_isSupportedPlatform || _monitoring || _disposed) return;
    _monitoring = true;

    // Subscribing starts StoreKit 2's Transaction.updates listener, which also
    // redelivers transactions left unfinished by an earlier session.
    _purchaseSubscription ??= _iap.purchaseStream.listen(
      _handlePurchaseUpdates,
      onError: (Object error) {
        AppleIapLog.event(
            'PURCHASE_STREAM_ERROR', {'error': error.runtimeType});
        _isPurchasing = false;
        _activeProductId = null;
        _setMessage(
          AppleIapDialogType.failed,
          'Purchase failed',
          'Unable to process purchase updates. Please try again.',
        );
      },
    );
    WidgetsBinding.instance.addObserver(this);
    try {
      _connectivitySubscription = _connectivityChanges().listen((results) {
        if (results.any((result) => result != ConnectivityResult.none)) {
          unawaited(recoverPendingTransactions(reason: 'connectivity'));
        }
      });
    } catch (_) {
      // Connectivity is only an extra trigger.
    }
    AppleIapLog.event('LISTENER_STARTED', {
      'storeKit': _isStoreKit2() ? 2 : 1,
    });
    await recoverPendingTransactions(reason: 'launch');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !_monitoring) return;
    final now = _now();
    final last = _lastResumeRecovery;
    if (last != null && now.difference(last) < _resumeThrottle) return;
    _lastResumeRecovery = now;
    unawaited(recoverPendingTransactions(reason: 'resume'));
  }

  /// The recharge screen shows messages itself while it is open.
  void attachScreen() => _attachedScreens++;

  void detachScreen() {
    if (_attachedScreens > 0) _attachedScreens--;
  }

  Future<void> initialize() async {
    if (!_isSupportedPlatform) {
      _isAvailable = false;
      _errorMessage = 'Apple wallet packages are available only on iOS.';
      notifyListeners();
      return;
    }

    await startMonitoring();
    if (_initialized) {
      unawaited(recoverPendingTransactions(reason: 'screen_open'));
      return;
    }
    _initialized = true;
    await loadProducts();
  }

  Future<void> loadProducts() async {
    if (!_isSupportedPlatform) return;

    _isLoadingProducts = true;
    _errorMessage = null;
    notifyListeners();

    try {
      _isAvailable = await _iap.isAvailable();
      if (!_isAvailable) {
        _products = [];
        _setMessage(
          AppleIapDialogType.unavailable,
          'Products unavailable',
          'Apple purchases are not available on this device right now.',
          notify: false,
        );
        return;
      }

      final ProductDetailsResponse response =
          await _iap.queryProductDetails(productIds);
      if (response.error != null) {
        AppleIapLog.event('PRODUCTS_FAILED', {'code': response.error!.code});
        _products = [];
        _errorMessage = 'Unable to load wallet packages. Please try again.';
        _setMessage(
          AppleIapDialogType.unavailable,
          'Products unavailable',
          'Unable to load wallet packages. Please try again.',
          notify: false,
        );
        return;
      }

      // StoreKit returns only products available for sale to this storefront.
      // Never synthesize purchasable products from locally configured amounts.
      _products = response.productDetails
          .where((product) => productIds.contains(product.id))
          .toList()
        ..sort((a, b) => _walletAmountFor(a.id).compareTo(
              _walletAmountFor(b.id),
            ));
      _notFoundProductIds = Set<String>.from(response.notFoundIDs);
      AppleIapLog.event('PRODUCTS_LOADED', {
        'found': _products.length,
        'notFound':
            _notFoundProductIds.isEmpty ? null : _notFoundProductIds.join(','),
      });

      if (_products.isEmpty) {
        _setMessage(
          AppleIapDialogType.unavailable,
          'Products unavailable',
          'Wallet credit packages are not configured for this Apple ID yet.',
          notify: false,
        );
      }
    } catch (error) {
      AppleIapLog.event('PRODUCTS_FAILED', {'error': error.runtimeType});
      _errorMessage = 'Unable to load wallet packages. Please check your '
          'connection.';
      _setMessage(
        AppleIapDialogType.network,
        'Network error',
        'Unable to load wallet packages. Please check your connection.',
        notify: false,
      );
    } finally {
      _isLoadingProducts = false;
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------------
  // Purchase
  // ---------------------------------------------------------------------------

  Future<void> buyProduct(ProductDetails product) async {
    if (!_isAvailable || !_products.any((item) => item.id == product.id)) {
      _setMessage(
        AppleIapDialogType.unavailable,
        'Products unavailable',
        'Apple purchases are not available on this device right now.',
      );
      return;
    }

    if (isBusy) return;

    _isPurchasing = true;
    _activeProductId = product.id;
    _errorMessage = null;
    _phase = AppleIapPurchasePhase.initiated;
    notifyListeners();

    final userId = await _currentUserId();
    if (userId == null) {
      _isPurchasing = false;
      _activeProductId = null;
      _phase = AppleIapPurchasePhase.failed;
      _setMessage(
        AppleIapDialogType.failed,
        'Sign in required',
        'Please sign in to your Filmytell account before buying wallet credits.',
      );
      return;
    }
    _purchaseOwnerUserId = userId;
    AppleIapLog.event('PURCHASE_INITIATED', {'productId': product.id});

    try {
      final purchaseParam = PurchaseParam(
        productDetails: product,
        applicationUserName: accountTokenFor(userId),
      );
      final launched = await _iap.buyConsumable(purchaseParam: purchaseParam);
      if (!launched) {
        AppleIapLog.event('PURCHASE_NOT_STARTED', {'productId': product.id});
        _isPurchasing = false;
        _activeProductId = null;
        _phase = AppleIapPurchasePhase.failed;
        _setMessage(
          AppleIapDialogType.failed,
          'Purchase could not start',
          'Apple could not start this purchase. Please try again.',
        );
      }
    } catch (error) {
      _isPurchasing = false;
      _activeProductId = null;
      if (error is PlatformException && error.code == _duplicateProductCode) {
        // StoreKit refuses a new purchase while an earlier one for the same
        // product is unfinished: that earlier payment is still uncredited.
        AppleIapLog.event('PURCHASE_BLOCKED_UNFINISHED', {
          'productId': product.id,
        });
        _phase = AppleIapPurchasePhase.verificationPending;
        _setMessage(
          AppleIapDialogType.verificationPending,
          'Earlier payment being confirmed',
          'Your earlier Apple payment for this pack is still being confirmed. '
              'You have not been charged again. The credit will be added '
              'automatically; please do not pay again.',
        );
        unawaited(
          recoverPendingTransactions(reason: 'duplicate_purchase', force: true),
        );
        return;
      }
      AppleIapLog.event('PURCHASE_START_FAILED', {
        'productId': product.id,
        'error': error is PlatformException ? error.code : error.runtimeType,
      });
      _phase = AppleIapPurchasePhase.failed;
      _setMessage(
        AppleIapDialogType.failed,
        'Purchase failed',
        'Unable to start Apple purchase. Please try again.',
      );
    }
  }

  /// "Restore Purchases": wallet credits are consumables, which Apple does
  /// not restore. This checks for paid but unconfirmed transactions instead,
  /// then runs StoreKit's restore for completeness.
  Future<void> restorePurchases() async {
    if (!_isSupportedPlatform || isBusy) return;

    _isRestoring = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final summary = await recoverPendingTransactions(
        reason: 'manual',
        force: true,
      );
      try {
        await _iap.restorePurchases();
      } catch (error) {
        AppleIapLog.event('RESTORE_FAILED', {'error': error.runtimeType});
      }
      if (summary.credited > 0) return; // success message already delivered
      if (summary.requiresSupport > 0) {
        _setMessage(
          AppleIapDialogType.requiresSupport,
          'Contact support',
          _supportText(),
          notify: false,
        );
      } else if (summary.pending > 0) {
        _setMessage(
          AppleIapDialogType.verificationPending,
          'Payment being confirmed',
          'Your Apple payment is still being confirmed. We will keep trying '
              'automatically; please do not pay again.',
          notify: false,
        );
      } else {
        _setMessage(
          AppleIapDialogType.pending,
          'Purchases checked',
          'No unconfirmed Apple payments were found for your account.',
          notify: false,
        );
      }
    } finally {
      _isRestoring = false;
      notifyListeners();
    }
  }

  Future<void> _handlePurchaseUpdates(
    List<PurchaseDetails> purchases,
  ) async {
    for (final purchase in purchases) {
      switch (purchase.status) {
        case PurchaseStatus.pending:
          AppleIapLog.event('PURCHASE_PENDING', {
            'productId': purchase.productID,
          });
          // Ask to Buy / deferred: Apple delivers the result later through the
          // listener (owner is carried by the account token), so the screen
          // is not kept busy in the meantime.
          _isPurchasing = false;
          _activeProductId = null;
          _phase = AppleIapPurchasePhase.pending;
          _setMessage(
            AppleIapDialogType.pending,
            'Purchase pending',
            'Apple is processing your wallet credit purchase. Your wallet '
                'will be credited once Apple approves it.',
          );
          break;
        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          await _onPaidTransaction(purchase);
          break;
        case PurchaseStatus.error:
          AppleIapLog.event('PURCHASE_FAILED', {
            'productId': purchase.productID,
            'code': purchase.error?.code,
          });
          _isPurchasing = false;
          _activeProductId = null;
          _phase = AppleIapPurchasePhase.failed;
          _setMessage(
            AppleIapDialogType.failed,
            'Purchase failed',
            'Apple could not complete the purchase. You have not been charged.',
          );
          if (purchase.pendingCompletePurchase) {
            await _completeSafely(purchase);
          }
          break;
        case PurchaseStatus.canceled:
          AppleIapLog.event('PURCHASE_CANCELLED', {
            'productId': purchase.productID,
          });
          _isPurchasing = false;
          _activeProductId = null;
          _phase = AppleIapPurchasePhase.cancelled;
          _setMessage(
            AppleIapDialogType.cancelled,
            'Purchase cancelled',
            'Your purchase was cancelled.',
          );
          break;
      }
    }
  }

  Future<void> _onPaidTransaction(PurchaseDetails purchase) async {
    final transactionId = purchase.purchaseID?.trim() ?? '';
    final productId = purchase.productID;
    final interactive = _isPurchasing && _activeProductId == productId;
    AppleIapLog.event('TRANSACTION_RECEIVED', {
      'transactionId': transactionId.isEmpty ? '(none)' : transactionId,
      'productId': productId,
      'status': purchase.status.name,
      'environment': _environmentOf(purchase),
      'interactive': interactive,
    });

    if (_walletAmountFor(productId) <= 0) {
      // Not a wallet product: never finish it here.
      if (interactive) {
        _isPurchasing = false;
        _activeProductId = null;
        _phase = AppleIapPurchasePhase.failed;
        _setMessage(
          AppleIapDialogType.unavailable,
          'Invalid product',
          'This Apple wallet product is not available.',
        );
      }
      return;
    }
    if (transactionId.isEmpty) {
      if (interactive) {
        _isPurchasing = false;
        _activeProductId = null;
        _phase = AppleIapPurchasePhase.failed;
        _setMessage(
          AppleIapDialogType.failed,
          'Purchase not confirmed',
          'Apple returned incomplete purchase data. If you were charged, the '
              'payment will be confirmed automatically.',
        );
      }
      return;
    }

    _rememberSignedTransaction(
      transactionId,
      purchase.verificationData.serverVerificationData,
    );
    final tokenOwner = userIdFromAccountToken(_appAccountTokenOf(purchase));
    await _store.upsert(
      transactionId: transactionId,
      productId: productId,
      ownerUserId: tokenOwner ?? (interactive ? _purchaseOwnerUserId : null),
      now: _now(),
    );
    await _verifyTransaction(
      transactionId: transactionId,
      productId: productId,
      purchase: purchase,
      interactive: interactive,
      showFailures: interactive,
      source: purchase.status == PurchaseStatus.restored ? 'restore' : 'stream',
    );
  }

  // ---------------------------------------------------------------------------
  // Recovery
  // ---------------------------------------------------------------------------

  /// Re-checks every paid but unconfirmed transaction.
  ///
  /// Merges StoreKit's unfinished transactions into the local pending list,
  /// then verifies each record that is due. [force] ignores backoff and also
  /// retries rejected transactions.
  Future<AppleIapRecoverySummary> recoverPendingTransactions({
    String reason = 'manual',
    bool force = false,
  }) {
    if (!_isSupportedPlatform || _disposed) {
      return Future.value(const AppleIapRecoverySummary());
    }
    final running = _recoveryRun;
    if (running != null) return running;
    final run = _runRecovery(reason: reason, force: force);
    _recoveryRun = run;
    return run.whenComplete(() => _recoveryRun = null);
  }

  Future<AppleIapRecoverySummary> _runRecovery({
    required String reason,
    required bool force,
  }) async {
    _isRecovering = true;
    var credited = 0;
    try {
      AppleIapLog.event('RECOVERY_STARTED', {'reason': reason});

      if (_isStoreKit2()) {
        try {
          for (final transaction in await _fetchUnfinished()) {
            if (_walletAmountFor(transaction.productId) <= 0) continue;
            AppleIapLog.event('UNFINISHED_FOUND', {
              'transactionId': transaction.id,
              'productId': transaction.productId,
              'environment': _environmentOfJson(transaction.jsonRepresentation),
            });
            _rememberSignedTransaction(transaction.id, transaction.receiptData);
            await _store.upsert(
              transactionId: transaction.id,
              productId: transaction.productId,
              ownerUserId: userIdFromAccountToken(transaction.appAccountToken),
              now: _now(),
            );
          }
        } catch (error) {
          AppleIapLog.event('UNFINISHED_QUERY_FAILED', {
            'error': error.runtimeType,
          });
        }
      }

      final now = _now();
      final retryAll = force || reason == 'launch';
      final records = await _store.all();
      if (records.isNotEmpty) {
        _phase = AppleIapPurchasePhase.recovering;
        notifyListeners();
      }
      for (final record in records) {
        if (!_isDue(record, now, reason: reason, retryAll: retryAll)) continue;
        final ok = await _verifyTransaction(
          transactionId: record.transactionId,
          productId: record.productId,
          interactive: false,
          showFailures: false,
          source: 'recovery_$reason',
        );
        if (ok) credited++;
      }

      final remaining = await _refreshVisiblePending();
      final summary = AppleIapRecoverySummary(
        credited: credited,
        pending: remaining.where((r) => !r.requiresSupport).length,
        requiresSupport: remaining.where((r) => r.requiresSupport).length,
      );
      if (_phase == AppleIapPurchasePhase.recovering) {
        _phase = summary.requiresSupport > 0
            ? AppleIapPurchasePhase.requiresSupport
            : summary.pending > 0
                ? AppleIapPurchasePhase.verificationPending
                : AppleIapPurchasePhase.idle;
      }
      AppleIapLog.event('RECOVERY_FINISHED', {
        'reason': reason,
        'credited': summary.credited,
        'pending': summary.pending,
        'requiresSupport': summary.requiresSupport,
      });
      _scheduleRetry(await _store.all());
      return summary;
    } finally {
      _isRecovering = false;
      if (!_disposed) notifyListeners();
    }
  }

  bool _isDue(
    AppleIapPendingTransaction record,
    DateTime now, {
    required String reason,
    required bool retryAll,
  }) {
    if (retryAll || record.lastFailure == null) return true;
    // Rejected transactions are retried only on launch or on request.
    if (record.lastFailure == AppleIapFailureKind.rejected) return false;
    if (reason == 'connectivity' || reason == 'resume') return true;
    final next = record.nextAttemptAt;
    return next == null || !next.isAfter(now);
  }

  void _scheduleRetry(List<AppleIapPendingTransaction> records) {
    _retryTimer?.cancel();
    _retryTimer = null;
    if (!_monitoring || _disposed) return;
    DateTime? earliest;
    for (final record in records) {
      if (record.lastFailure == AppleIapFailureKind.rejected) continue;
      final next = record.nextAttemptAt;
      if (next == null) continue;
      if (earliest == null || next.isBefore(earliest)) earliest = next;
    }
    if (earliest == null) return;
    var delay = earliest.difference(_now());
    if (delay < const Duration(seconds: 1)) delay = const Duration(seconds: 1);
    AppleIapLog.event('RETRY_SCHEDULED', {'inSeconds': delay.inSeconds});
    _retryTimer = Timer(delay, () {
      unawaited(recoverPendingTransactions(reason: 'retry_timer'));
    });
  }

  Future<List<AppleIapPendingTransaction>> _refreshVisiblePending() async {
    final userId = await _currentUserId();
    final all = await _store.all();
    _visiblePending = List.unmodifiable(all.where(
      (record) => record.ownerUserId == null || record.ownerUserId == userId,
    ));
    return _visiblePending;
  }

  // ---------------------------------------------------------------------------
  // Verification and completion
  // ---------------------------------------------------------------------------

  /// Verifies one transaction with the backend and finishes it only after the
  /// credit is confirmed. Returns true when the transaction was credited now.
  Future<bool> _verifyTransaction({
    required String transactionId,
    required String productId,
    required bool interactive,
    required bool showFailures,
    required String source,
    PurchaseDetails? purchase,
  }) async {
    if (await _store.isCredited(transactionId)) {
      // The backend already confirmed this credit but the app stopped before
      // finishing it. Finish without asking for a second credit.
      AppleIapLog.event('ALREADY_CREDITED', {
        'transactionId': transactionId,
        'productId': productId,
        'source': source,
      });
      await _finish(transactionId, productId, purchase);
      if (interactive) {
        _isPurchasing = false;
        _activeProductId = null;
        notifyListeners();
      }
      return false;
    }
    if (!_verificationInProgress.add(transactionId)) return false;

    final walletAmount = _walletAmountFor(productId);
    var record = await _store.get(transactionId) ??
        await _store.upsert(
          transactionId: transactionId,
          productId: productId,
          now: _now(),
        );
    try {
      final userId = await _currentUserId();
      if (userId == null) {
        await _deferForOwner(record, 'no_user');
        return false;
      }
      if (record.ownerUserId != null && record.ownerUserId != userId) {
        // Never credit a payment to whoever happens to be signed in.
        await _deferForOwner(record, 'owner_mismatch');
        return false;
      }
      if (record.ownerUserId == null) {
        // Purchases made before account tokens were added carry no owner.
        // Bind them to the first account that verifies them on this device.
        AppleIapLog.event('OWNER_BOUND', {
          'transactionId': transactionId,
          'ownerSource': 'signed_in_user',
        });
      }
      record =
          record.copyWith(ownerUserId: userId, attempts: record.attempts + 1);
      await _store.update(record);

      _isVerifying = true;
      _phase = AppleIapPurchasePhase.verificationPending;
      if (interactive) {
        _setMessage(
          AppleIapDialogType.verification,
          'Verifying purchase',
          'Your Apple purchase is being verified securely.',
        );
      } else {
        notifyListeners();
      }

      final signedTransaction = _signedTransactions[transactionId];
      AppleIapLog.event('VERIFY_REQUEST', {
        'transactionId': transactionId,
        'productId': productId,
        'attempt': record.attempts,
        'source': source,
        'signedTransaction': signedTransaction != null,
      });
      // The backend verifies the purchase with Apple; the legacy app receipt
      // is what the current backend contract accepts.
      final receiptData = await _receiptService.loadBase64AppReceipt();
      final result = await _walletService.verifyAppleIapPurchase(
        productId: productId,
        transactionId: transactionId,
        walletAmount: walletAmount,
        receiptData: receiptData,
        signedTransactionInfo: signedTransaction,
      );
      AppleIapLog.event('VERIFY_RESPONSE', {
        'transactionId': transactionId,
        'result': result.alreadyProcessed ? 'already_credited' : 'credited',
        'creditedAmount': result.creditedAmount,
      });

      await _store.markCredited(transactionId, now: _now());
      _signedTransactions.remove(transactionId);
      AppleIapLog.event('WALLET_CREDIT_CONFIRMED', {
        'transactionId': transactionId,
        'productId': productId,
      });
      await _finish(transactionId, productId, purchase);

      if (interactive) {
        _isPurchasing = false;
        _activeProductId = null;
      }
      _phase = AppleIapPurchasePhase.credited;
      final creditedAmount = result.creditedAmount;
      final recovered = !interactive;
      final String title;
      final String text;
      if (result.alreadyProcessed) {
        // Idempotent replay: say so, rather than announcing a new credit.
        title = 'Payment Already Added';
        text = 'This Apple payment was already added to your wallet. '
            'You have not been charged again.';
      } else {
        title = recovered ? 'Payment Confirmed' : 'Wallet Recharge Successful';
        text = creditedAmount == null
            ? 'Your wallet has been recharged. Your updated balance is shown '
                'in your wallet.'
            : '₹${creditedAmount.toStringAsFixed(2)} has been added '
                'to your wallet.';
      }
      _deliver(
        AppleIapUserMessage(
          type: recovered
              ? AppleIapDialogType.restored
              : AppleIapDialogType.success,
          title: title,
          message: text,
          // Without the backend's credited amount (or for a replay) the
          // summary dialog is not shown, so no amount is invented.
          requestedAmount: result.alreadyProcessed || creditedAmount == null
              ? null
              : result.requestedAmount ?? walletAmount.toDouble(),
          creditedAmount: result.alreadyProcessed ? null : creditedAmount,
          deductionAmount: result.deductionAmount,
          deductionPercentage: result.deductionPercentage,
          deductionReason: result.deductionReason,
          operatingSystem: result.operatingSystem,
          paymentGateway: result.paymentGateway,
          settlementType: result.settlementType,
        ),
        interactive: interactive,
      );
      return true;
    } catch (error) {
      final failure = _classify(error);
      final now = _now();
      if (failure.kind == AppleIapFailureKind.rejected) {
        record = record.copyWith(
          rejections: record.rejections + 1,
          lastFailure: failure.kind,
          lastReason: failure.reason,
          clearNextAttempt: true,
        );
      } else {
        final step = (record.attempts - 1).clamp(0, retryBackoff.length - 1);
        record = record.copyWith(
          lastFailure: failure.kind,
          lastReason: failure.reason,
          nextAttemptAt: now.add(retryBackoff[step]),
        );
      }
      await _store.update(record);
      AppleIapLog.event('VERIFY_FAILED', {
        'transactionId': transactionId,
        'productId': productId,
        'kind': failure.kind.name,
        'reason': failure.reason,
        'attempt': record.attempts,
        'rejections': record.rejections,
        'nextAttemptAt': record.nextAttemptAt?.toIso8601String(),
      });

      if (interactive) {
        _isPurchasing = false;
        _activeProductId = null;
      }
      _phase = record.requiresSupport
          ? AppleIapPurchasePhase.requiresSupport
          : AppleIapPurchasePhase.verificationPending;
      if (showFailures) {
        if (record.requiresSupport) {
          _setMessage(
            AppleIapDialogType.requiresSupport,
            'Contact support',
            _supportText(),
          );
        } else {
          _setMessage(
            failure.kind == AppleIapFailureKind.transient
                ? AppleIapDialogType.network
                : AppleIapDialogType.verificationPending,
            'Payment received, confirmation pending',
            'Apple has taken your payment, but we could not confirm it with '
                'Filmytell yet. Your wallet will be credited automatically '
                'once it is confirmed; please do not pay again.',
          );
        }
      }
      _scheduleRetry(await _store.all());
      return false;
    } finally {
      _verificationInProgress.remove(transactionId);
      _isVerifying = false;
      await _refreshVisiblePending();
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _deferForOwner(
    AppleIapPendingTransaction record,
    String reason,
  ) async {
    await _store.update(record.copyWith(
      lastFailure: AppleIapFailureKind.waitingForOwner,
      lastReason: reason,
      nextAttemptAt: _now().add(
        reason == 'no_user' ? ownerWaitInterval : otherAccountWaitInterval,
      ),
    ));
    AppleIapLog.event('VERIFY_DEFERRED', {
      'transactionId': record.transactionId,
      'productId': record.productId,
      'reason': reason,
    });
  }

  Future<void> _finish(
    String transactionId,
    String productId,
    PurchaseDetails? purchase,
  ) async {
    final details = purchase ??
        SK2PurchaseDetails(
          productID: productId,
          purchaseID: transactionId,
          verificationData: PurchaseVerificationData(
            localVerificationData: '',
            serverVerificationData: '',
            source: kIAPSource,
          ),
          transactionDate: null,
          status: PurchaseStatus.purchased,
        );
    try {
      await _iap.completePurchase(details);
      AppleIapLog.event('TRANSACTION_FINISHED', {
        'transactionId': transactionId,
        'productId': productId,
      });
    } catch (error) {
      // The credit is recorded locally, so the next delivery of this
      // transaction is finished without another credit request.
      AppleIapLog.event('FINISH_FAILED', {
        'transactionId': transactionId,
        'error': error.runtimeType,
      });
    }
  }

  Future<void> _completeSafely(PurchaseDetails purchase) async {
    try {
      await _iap.completePurchase(purchase);
    } catch (error) {
      AppleIapLog.event('FINISH_FAILED', {'error': error.runtimeType});
    }
  }

  _Failure _classify(Object error) {
    if (error is AppleIapVerificationException) {
      return _Failure(
        error.isTransient
            ? AppleIapFailureKind.transient
            : AppleIapFailureKind.rejected,
        error.reason,
      );
    }
    if (error is TimeoutException) {
      return const _Failure(AppleIapFailureKind.transient, 'timeout');
    }
    if (error is SocketException || error is http.ClientException) {
      return const _Failure(AppleIapFailureKind.transient, 'network');
    }
    if (error is FormatException) {
      return const _Failure(
          AppleIapFailureKind.transient, 'receipt_unavailable');
    }
    if (error is PlatformException) {
      return _Failure(AppleIapFailureKind.transient, 'storekit_${error.code}');
    }
    return _Failure(
        AppleIapFailureKind.transient, 'unexpected_${error.runtimeType}');
  }

  String _supportText() {
    final references = _visiblePending
        .where((record) => record.requiresSupport)
        .map((record) => record.transactionId)
        .join(', ');
    return 'We could not confirm your Apple payment automatically. Please '
        'contact Filmytell support'
        '${references.isEmpty ? '' : ' with reference $references'}. '
        'Please do not pay again for the same pack.';
  }

  void _deliver(AppleIapUserMessage message, {required bool interactive}) {
    if (interactive || _attachedScreens > 0) {
      _setMessage(
        message.type,
        message.title,
        message.message,
        requestedAmount: message.requestedAmount,
        creditedAmount: message.creditedAmount,
        deductionAmount: message.deductionAmount,
        deductionPercentage: message.deductionPercentage,
        deductionReason: message.deductionReason,
        operatingSystem: message.operatingSystem,
        paymentGateway: message.paymentGateway,
        settlementType: message.settlementType,
      );
      return;
    }
    // Recharge screen closed: refresh the wallet and notify app-wide.
    onWalletCredited?.call();
    onBackgroundMessage?.call(message);
  }

  /// Keeps a StoreKit 2 JWS (three base64url parts) for the verification
  /// request. Anything else (empty, a legacy receipt) is ignored.
  void _rememberSignedTransaction(String transactionId, String? value) {
    final jws = value?.trim() ?? '';
    if (jws.split('.').length == 3 && !jws.contains(' ')) {
      _signedTransactions[transactionId] = jws;
    }
  }

  String? _appAccountTokenOf(PurchaseDetails purchase) {
    if (purchase is SK2PurchaseDetails && purchase.appAccountToken != null) {
      return purchase.appAccountToken;
    }
    return _jsonField(
        purchase.verificationData.localVerificationData, 'appAccountToken');
  }

  String? _environmentOf(PurchaseDetails purchase) =>
      _environmentOfJson(purchase.verificationData.localVerificationData);

  String? _environmentOfJson(String? json) => _jsonField(json, 'environment');

  String? _jsonField(String? json, String field) {
    if (json == null || json.isEmpty) return null;
    try {
      final decoded = jsonDecode(json);
      if (decoded is Map) return decoded[field]?.toString();
    } catch (_) {}
    return null;
  }

  void consumeMessage() {
    _pendingMessage = null;
  }

  int _walletAmountFor(String productId) {
    for (final package in packages) {
      if (package.productId == productId) return package.walletAmount;
    }
    return 0;
  }

  void _setMessage(
    AppleIapDialogType type,
    String title,
    String message, {
    bool notify = true,
    double? requestedAmount,
    double? creditedAmount,
    double? deductionAmount,
    double? deductionPercentage,
    String? deductionReason,
    String? operatingSystem,
    String? paymentGateway,
    String? settlementType,
  }) {
    _pendingMessage = AppleIapUserMessage(
      type: type,
      title: title,
      message: message,
      requestedAmount: requestedAmount,
      creditedAmount: creditedAmount,
      deductionAmount: deductionAmount,
      deductionPercentage: deductionPercentage,
      deductionReason: deductionReason,
      operatingSystem: operatingSystem,
      paymentGateway: paymentGateway,
      settlementType: settlementType,
    );
    _errorMessage = type == AppleIapDialogType.success ||
            type == AppleIapDialogType.pending ||
            type == AppleIapDialogType.restored ||
            type == AppleIapDialogType.verification ||
            type == AppleIapDialogType.verificationPending
        ? null
        : message;
    if (notify && !_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    _connectivitySubscription?.cancel();
    _purchaseSubscription?.cancel();
    if (_monitoring) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

class _Failure {
  const _Failure(this.kind, this.reason);

  final AppleIapFailureKind kind;
  final String reason;
}

class AppleIapRecoverySummary {
  const AppleIapRecoverySummary({
    this.credited = 0,
    this.pending = 0,
    this.requiresSupport = 0,
  });

  final int credited;
  final int pending;
  final int requiresSupport;
}

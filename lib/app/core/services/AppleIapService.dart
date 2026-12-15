// ignore_for_file: file_names

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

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

  /// The backend needs a manual review (MANUAL_REVIEW_REQUIRED, REFUNDED,
  /// REVOKED, another account, or repeated rejections): contact support.
  requiresSupport,

  /// Nothing was charged: the purchase could not be started (signed out,
  /// account token unavailable, StoreKit refused to start).
  notStarted,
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
    this.creditedAmount,
    this.reference,
    this.alreadyProcessed = false,
    this.notice,
  });

  final AppleIapDialogType type;

  /// English text for logs and fallback dialogs; the recharge screen shows
  /// the localized customer wording for each state.
  final String title;
  final String message;

  /// The amount the backend says it credited; null when not reported.
  final double? creditedAmount;

  /// The Apple transaction ID, shown as the support reference.
  final String? reference;

  /// The backend had already credited this transaction (duplicate verify).
  final bool alreadyProcessed;

  /// `no_internet` / `timeout`: the check could not reach the backend (the
  /// state is unchanged); `no_payment_found`: StoreKit holds no payment for
  /// the recharge.
  final String? notice;
}

/// Customer-facing state of one local recharge attempt (same states as the
/// Android/web wallet history).
enum AppleRechargeUiStatus {
  pending,
  processing,
  interrupted,
  confirmationPending,
  successful,
  unsuccessful,
  cancelled,
  underReview,
  refunded,
}

/// One local recharge attempt as shown in the wallet transaction history.
@immutable
class AppleRechargeHistoryItem {
  const AppleRechargeHistoryItem({
    required this.attempt,
    required this.status,
    required this.busy,
    required this.needsSupport,
  });

  final AppleRechargeAttempt attempt;
  final AppleRechargeUiStatus status;

  /// A purchase, verification or status check is running for it.
  final bool busy;

  /// Unresolved for longer than the support window (24 hours).
  final bool needsSupport;

  String get localId => attempt.localId;

  /// The Apple transaction ID once known, else the local attempt ID.
  String get reference => attempt.transactionId ?? attempt.localId;

  /// Check Payment Status makes sense: the attempt is not resolved.
  bool get canCheckStatus => !attempt.isClosed;

  /// No Apple transaction was ever received and nothing is running: the
  /// attempt can be dismissed (StoreKit still delivers a late payment).
  bool get canDismiss =>
      !attempt.hasTransaction &&
      !busy &&
      (attempt.stage == AppleRechargeStage.initiated ||
          attempt.stage == AppleRechargeStage.purchasing);
}

/// Apple IAP wallet recharge.
///
/// Completion rule: a paid transaction is finished only when the backend
/// reports `walletCreditStatus == CREDITED`. Until then it stays unfinished
/// in StoreKit and in a local pending record, and is re-checked on launch, on
/// resume, when connectivity returns, on a bounded backoff timer and on
/// request.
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
    ValueListenable<int>? sessionChanges,
    Future<bool> Function()? isOnline,
    this.allowLocalStoreKitTransactions = false,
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
            (() => InAppPurchaseStoreKitPlatform.isStoreKit2Enabled),
        _sessionChanges =
            sessionChanges ?? LocalSharePreferences.sessionChanges,
        _isOnline = isOnline ?? _defaultIsOnline;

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

  /// After this many attempts the backoff timer stops; the transaction is
  /// still re-checked on launch, resume, reconnect and on request.
  static const int maxAutomaticAttempts = 10;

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

  /// Login / logout signal: pending records are scoped to the signed-in user.
  final ValueListenable<int> _sessionChanges;

  /// The user [pendingTransactions] was last scoped to.
  int? _scopedUserId;

  final Future<bool> Function() _isOnline;

  /// Local StoreKit testing (Xcode StoreKit configuration / StoreKitTest)
  /// signs its own transactions (environment `Xcode`); they are not App
  /// Store transactions and are never sent to the Filmytell backend. Only an
  /// automated test that injects its own fake backend sets this.
  final bool allowLocalStoreKitTransactions;

  /// Apple's environment value for transactions made with a local StoreKit
  /// configuration (Xcode / StoreKitTest). Never seen in App Store builds.
  static const String localStoreKitEnvironment = 'Xcode';

  bool _isLocalStoreKit(String? environment) =>
      !allowLocalStoreKitTransactions &&
      environment == localStoreKitEnvironment;

  /// Credited attempts stay in the local history this long (the backend
  /// wallet history is the lasting record).
  static const Duration closedCreditedRetention = Duration(days: 1);

  /// Cancelled / failed / refunded attempts stay this long.
  static const Duration closedHistoryRetention = Duration(days: 7);

  /// Unresolved attempts older than this offer Contact Support.
  static const Duration supportAfter = Duration(hours: 24);

  /// The attempt whose Apple sheet this session opened.
  String? _activeAttemptId;

  /// The signed-in user's attempts, newest first.
  List<AppleRechargeAttempt> _userAttempts = const [];

  /// Running "Check Payment Status" requests by attempt.
  final Map<String, Future<AppleIapUserMessage?>> _attemptChecks = {};

  /// The last StoreKit `Transaction.unfinished` query succeeded: a paid
  /// purchase that is not in it does not exist (wallet purchases are never
  /// finished before the credit is confirmed).
  bool _lastUnfinishedQueryOk = false;

  static Future<bool> _defaultIsOnline() async {
    try {
      // Bounded: a stuck connectivity plugin must never freeze a check.
      final results = await Connectivity()
          .checkConnectivity()
          .timeout(const Duration(seconds: 2));
      return results.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      return true; // unknown: let the request decide
    }
  }
  /// Called when a credit is confirmed while the recharge screen is closed.
  VoidCallback? onWalletCredited;

  /// Shows a recovery result while the recharge screen is closed.
  void Function(AppleIapUserMessage message)? onBackgroundMessage;

  StreamSubscription<List<PurchaseDetails>>? _purchaseSubscription;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  Timer? _retryTimer;
  Future<AppleIapRecoverySummary>? _recoveryRun;
  DateTime? _lastResumeRecovery;
  DateTime? _lastScreenOpenRecovery;
  List<ProductDetails> _products = [];
  Set<String> _notFoundProductIds = {};
  final Set<String> _verificationInProgress = {};

  /// Open recharge screens, most recent last. Only the most recent one
  /// shows messages, so each message is shown exactly once.
  final List<Object> _screens = [];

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

  /// The signed-in user's recharge attempts for the wallet history, newest
  /// first. Never another account's.
  List<AppleRechargeHistoryItem> get rechargeHistory {
    final now = _now();
    return [
      for (final attempt in _userAttempts)
        AppleRechargeHistoryItem(
          attempt: attempt,
          status: _uiStatusOf(attempt),
          busy: _attemptBusy(attempt),
          needsSupport: !attempt.isClosed &&
              now.difference(attempt.createdAt) > supportAfter,
        ),
    ];
  }

  bool _attemptBusy(AppleRechargeAttempt attempt) =>
      _attemptChecks.containsKey(attempt.localId) ||
      (_isPurchasing && attempt.localId == _activeAttemptId) ||
      (attempt.transactionId != null &&
          _verificationInProgress.contains(attempt.transactionId));

  AppleRechargeUiStatus _uiStatusOf(AppleRechargeAttempt attempt) {
    final busy = _attemptBusy(attempt);
    switch (attempt.stage) {
      case AppleRechargeStage.initiated:
        return busy
            ? AppleRechargeUiStatus.processing
            : AppleRechargeUiStatus.interrupted;
      case AppleRechargeStage.purchasing:
        // The Apple sheet (or Apple's own sign-in) is open: nothing has been
        // paid yet, so this is "pending", not "processing a payment".
        return busy
            ? AppleRechargeUiStatus.pending
            : AppleRechargeUiStatus.interrupted;
      case AppleRechargeStage.deferred:
        return AppleRechargeUiStatus.pending;
      case AppleRechargeStage.paid:
        return busy
            ? AppleRechargeUiStatus.processing
            : AppleRechargeUiStatus.confirmationPending;
      case AppleRechargeStage.credited:
        return AppleRechargeUiStatus.successful;
      case AppleRechargeStage.underReview:
        return AppleRechargeUiStatus.underReview;
      case AppleRechargeStage.refunded:
        return AppleRechargeUiStatus.refunded;
      case AppleRechargeStage.failed:
        return AppleRechargeUiStatus.unsuccessful;
      case AppleRechargeStage.cancelled:
      case AppleRechargeStage.notStarted:
        return AppleRechargeUiStatus.cancelled;
    }
  }

  bool get _isSupportedPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  ProductDetails? productFor(String productId) {
    for (final product in _products) {
      if (product.id == productId) return product;
    }
    return null;
  }

  /// Legacy `appAccountToken` derived locally by builds before the backend
  /// issued tokens. New purchases use `POST api/apple-iap/account-token`;
  /// this is kept only to attribute transactions made by older builds.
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

  /// The user a transaction's appAccountToken belongs to: a legacy derived
  /// token, or a server-issued token obtained on this device. Null otherwise.
  Future<int?> _ownerForToken(String? token) async =>
      userIdFromAccountToken(token) ??
      await _store.userIdForAccountToken(token);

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
    _sessionChanges.addListener(_onSessionChanged);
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

  /// Login, logout or account switch: never show (or keep working on behalf
  /// of) the previous account's pending recharges, and re-check the new
  /// account's own pending recharges now instead of after their wait
  /// interval.
  void _onSessionChanged() => unawaited(_rescopeToCurrentUser());

  Future<void> _rescopeToCurrentUser() async {
    final userId = await _currentUserId();
    if (_disposed || userId == _scopedUserId) return; // e.g. profile refresh
    AppleIapLog.event('ACCOUNT_CHANGED', {'signedIn': userId != null});
    _scopedUserId = userId;
    _visiblePending = const [];
    _userAttempts = const [];
    _pendingMessage = null;
    if (!_isPurchasing) _phase = AppleIapPurchasePhase.idle;
    notifyListeners();
    final running = _recoveryRun;
    if (running != null) await running;
    if (_disposed) return;
    await recoverPendingTransactions(reason: 'account_changed');
  }

  /// The recharge screen shows messages itself while it is open. Pass the
  /// screen's State as [owner]; the most recently attached screen owns
  /// messages (see [isMessageOwner]).
  ///
  /// Opening a recharge screen never shows an earlier, unrelated payment
  /// result: a message left unshown while no screen was open is dropped,
  /// unless it confirms a credit (the customer has not been told yet). The
  /// wallet history shows every attempt's current state instead.
  void attachScreen([Object? owner]) {
    final message = _pendingMessage;
    if (_screens.isEmpty &&
        !_isPurchasing &&
        message != null &&
        message.type != AppleIapDialogType.success &&
        message.type != AppleIapDialogType.restored) {
      _pendingMessage = null;
    }
    _screens.add(owner ?? Object());
  }

  void detachScreen([Object? owner]) {
    if (_screens.isEmpty) return;
    if (owner == null) {
      _screens.removeLast();
    } else {
      _screens.remove(owner);
    }
    if (_pendingMessage != null && _screens.isNotEmpty) {
      // Let the screen underneath show a message left unshown.
      scheduleMicrotask(() {
        if (!_disposed) notifyListeners();
      });
    }
  }

  /// True when [owner] is the recharge screen that should show messages.
  bool isMessageOwner(Object owner) =>
      _screens.isNotEmpty && identical(_screens.last, owner);

  Future<void> initialize() async {
    if (!_isSupportedPlatform) {
      _isAvailable = false;
      _errorMessage = 'Apple wallet packages are available only on iOS.';
      notifyListeners();
      return;
    }

    await startMonitoring();
    // Opening the wallet / recharge screen re-checks unconfirmed payments
    // now (like resume and reconnect), at most once per throttle window;
    // within it, only the history is refreshed.
    final now = _now();
    final last = _lastScreenOpenRecovery;
    if (last == null || now.difference(last) >= _resumeThrottle) {
      _lastScreenOpenRecovery = now;
      unawaited(recoverPendingTransactions(reason: 'screen_open'));
    } else {
      unawaited(_refreshVisiblePending().then((_) => notifyListeners()));
    }
    if (_initialized) return;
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
        // Shown inline by the recharge screen: opening it never pops up.
        _products = [];
        _errorMessage =
            'Apple purchases are not available on this device right now.';
        return;
      }

      final ProductDetailsResponse response =
          await _iap.queryProductDetails(productIds);
      if (response.error != null) {
        AppleIapLog.event('PRODUCTS_FAILED', {'code': response.error!.code});
        _products = [];
        _errorMessage = 'Unable to load wallet packages. Please try again.';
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
        _errorMessage =
            'Wallet credit packages are not configured for this Apple ID yet.';
      }
    } catch (error) {
      AppleIapLog.event('PRODUCTS_FAILED', {'error': error.runtimeType});
      _errorMessage = 'Unable to load wallet packages. Please check your '
          'connection.';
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
        AppleIapDialogType.notStarted,
        'Sign in required',
        'Please sign in to your Filmytell account before buying wallet credits.',
        notice: 'not_started',
      );
      return;
    }

    // As on Android: while an earlier Apple payment of this account is still
    // being credited, do not take a second payment. Show that recharge's
    // status instead (Check Recharge Status re-checks it).
    final unresolved = (await _store.all())
        .where((record) =>
            (record.ownerUserId == null || record.ownerUserId == userId) &&
            !record.requiresSupport)
        .toList()
      ..sort((a, b) => a.firstSeenAt.compareTo(b.firstSeenAt));
    if (unresolved.isNotEmpty) {
      AppleIapLog.event('PURCHASE_BLOCKED_PREVIOUS_PENDING', {
        'productId': product.id,
        'pending': unresolved.length,
      });
      _isPurchasing = false;
      _activeProductId = null;
      _phase = AppleIapPurchasePhase.verificationPending;
      _setMessage(
        AppleIapDialogType.verificationPending,
        'Previous Recharge Pending',
        'Your previous wallet payment is still being confirmed. Your wallet '
            'will be updated automatically, so you do not need to pay again.',
        reference: unresolved.first.transactionId,
      );
      unawaited(
        recoverPendingTransactions(reason: 'previous_pending', force: true),
      );
      return;
    }

    // Proceed to Pay: record the attempt before anything else can fail, so
    // it is visible (and recoverable) even if the app or network fails next.
    final attempt = await _beginAttempt(userId: userId, product: product);

    // The backend issues the appAccountToken that ties the Apple transaction
    // to this account. Without it the purchase is not started: nothing is
    // charged, and no unattributable transaction is created.
    final String accountToken;
    try {
      accountToken = await _walletService.fetchAppleAccountToken();
      await _store.rememberAccountToken(accountToken, userId);
    } catch (error) {
      AppleIapLog.event('ACCOUNT_TOKEN_FAILED', {
        'productId': product.id,
        'error': error is AppleIapAccountTokenException
            ? error.reason
            : error.runtimeType,
      });
      _isPurchasing = false;
      _activeProductId = null;
      _phase = AppleIapPurchasePhase.failed;
      await _closeAttempt(attempt.localId, AppleRechargeStage.notStarted,
          'account_token_unavailable');
      _setMessage(
        AppleIapDialogType.notStarted,
        'Purchase could not start',
        'We could not prepare your Apple purchase. You have not been '
            'charged. Please check your connection and try again.',
        notice: await _notStartedNotice(error),
      );
      return;
    }

    _purchaseOwnerUserId = userId;
    AppleIapLog.event('PURCHASE_INITIATED', {'productId': product.id});

    try {
      final purchaseParam = PurchaseParam(
        productDetails: product,
        // Forwarded by in_app_purchase_storekit to StoreKit 2 as
        // `.appAccountToken` (it is a UUID).
        applicationUserName: accountToken,
      );
      await _updateAttempt(attempt.localId,
          (a) => a.copyWith(stage: AppleRechargeStage.purchasing));
      final launched = await _iap.buyConsumable(purchaseParam: purchaseParam);
      if (!launched) {
        AppleIapLog.event('PURCHASE_NOT_STARTED', {'productId': product.id});
        _isPurchasing = false;
        _activeProductId = null;
        _phase = AppleIapPurchasePhase.failed;
        await _closeAttempt(
            attempt.localId, AppleRechargeStage.notStarted, 'not_launched');
        _setMessage(
          AppleIapDialogType.notStarted,
          'Purchase could not start',
          'Apple could not start this purchase. Please try again.',
          notice: 'not_started',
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
        // Nothing was charged for this attempt; the earlier payment is
        // listed with its own transaction.
        await _store.removeAttempt(attempt.localId);
        await _refreshVisiblePending();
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
      if (isStoreKitUserCancellation(error)) {
        // StoreKit may throw the cancellation instead of returning a
        // cancelled result: nothing was charged either way.
        AppleIapLog.event('PURCHASE_CANCELLED', {
          'productId': product.id,
          'thrown': true,
        });
        _phase = AppleIapPurchasePhase.cancelled;
        await _closeAttempt(
            attempt.localId, AppleRechargeStage.cancelled, 'storekit_cancelled');
        _setMessage(
          AppleIapDialogType.cancelled,
          'Purchase cancelled',
          'Your purchase was cancelled.',
        );
        return;
      }
      final accountError = isAppleAccountError(error);
      AppleIapLog.event('PURCHASE_START_FAILED', {
        'productId': product.id,
        // Domain and code only: Apple account errors can carry account
        // details in their description.
        'error': storeKitErrorSummary(error),
        'appleAccount': accountError,
      });
      _phase = AppleIapPurchasePhase.failed;
      if (accountError) {
        // Apple could not verify the Apple Account before the purchase:
        // nothing was charged and no transaction exists.
        await _closeAttempt(attempt.localId, AppleRechargeStage.failed,
            'apple_account_verification');
        _setMessage(
          AppleIapDialogType.notStarted,
          'Apple Account Verification Failed',
          "We couldn't verify your Apple Account.",
          notice: 'apple_account_verification',
        );
        return;
      }
      await _closeAttempt(
          attempt.localId, AppleRechargeStage.notStarted, 'start_failed');
      _setMessage(
        AppleIapDialogType.notStarted,
        'Purchase failed',
        'Unable to start Apple purchase. Please try again.',
        notice: 'not_started',
      );
    }
  }

  /// "Restore Purchases" (a manual extra, not the recovery path): wallet
  /// credits are consumables, which Apple does not restore. This re-checks
  /// paid but unconfirmed transactions, then runs StoreKit's restore.
  Future<void> restorePurchases() =>
      checkPendingTransactions(includeStoreKitRestore: true);

  /// "Check Recharge Status" for every pending transaction: re-checks each
  /// one with the backend now, ignoring backoff, and reports the outcome.
  Future<void> checkPendingTransactions({
    bool includeStoreKitRestore = false,
  }) async {
    if (!_isSupportedPlatform || isBusy) return;

    _isRestoring = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final summary = await recoverPendingTransactions(
        reason: 'manual',
        force: true,
      );
      if (includeStoreKitRestore) {
        try {
          await _iap.restorePurchases();
        } catch (error) {
          AppleIapLog.event('RESTORE_FAILED', {'error': error.runtimeType});
        }
      }
      if (summary.credited > 0) return; // success message already delivered
      final visible = _visiblePending;
      if (summary.requiresSupport > 0) {
        final first = visible.where((r) => r.requiresSupport).firstOrNull;
        _setMessage(
          AppleIapDialogType.requiresSupport,
          'Payment Under Review',
          _supportText(),
          reference: first?.transactionId,
          notify: false,
        );
      } else if (summary.pending > 0) {
        _setMessage(
          AppleIapDialogType.verificationPending,
          'Payment Confirmation Pending',
          'Your Apple payment is still being confirmed. We will keep trying '
              'automatically; please do not pay again.',
          reference: visible.firstOrNull?.transactionId,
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

  /// "Check Recharge Status" for one transaction (from the status dialog):
  /// asks the backend now and returns the result without showing it, so the
  /// open dialog can update in place.
  Future<AppleIapUserMessage> checkTransaction(String transactionId) async {
    final running = _recoveryRun;
    if (running != null) await running;
    final record = await _store.get(transactionId);
    if (record == null) {
      if (await _store.isCredited(transactionId)) {
        return _creditedMessage(
          transactionId: transactionId,
          creditedAmount: null,
          alreadyProcessed: false,
          recovered: true,
        );
      }
      return _pendingMessageFor(transactionId);
    }
    final outcome = await _processTransaction(
      transactionId: transactionId,
      productId: record.productId,
      interactive: false,
      showFailures: false,
      quiet: true,
      source: 'manual_check',
    );
    _scheduleRetry(await _store.all());
    return outcome.message ?? _pendingMessageFor(transactionId);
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
          await _updateActiveAttempt(purchase.productID,
              AppleRechargeStage.deferred, 'storekit_pending');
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
          await _updateActiveAttempt(purchase.productID,
              AppleRechargeStage.failed, 'storekit_error');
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
          await _updateActiveAttempt(purchase.productID,
              AppleRechargeStage.cancelled, 'storekit_cancelled');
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
    if (_isLocalStoreKit(_evidenceEnvironment(
        purchase.verificationData.localVerificationData,
        purchase.verificationData.serverVerificationData))) {
      await _ignoreLocalStoreKitTransaction(
        transactionId: transactionId,
        productId: productId,
        interactive: interactive,
      );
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
    final tokenOwner = await _ownerForToken(_appAccountTokenOf(purchase));
    await _store.upsert(
      transactionId: transactionId,
      productId: productId,
      ownerUserId: tokenOwner ?? (interactive ? _purchaseOwnerUserId : null),
      now: _now(),
      environment: _environmentOf(purchase),
    );
    await _linkAttempt(
      transactionId: transactionId,
      productId: productId,
      ownerUserId: tokenOwner ?? (interactive ? _purchaseOwnerUserId : null),
      environment: _environmentOf(purchase),
      interactive: interactive,
    );
    await _processTransaction(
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
    if (running != null) {
      if (!force) return running;
      // A forced pass (manual check, blocked purchase) is never merged into
      // a normal one, which honours backoff: run it once the current ends.
      return running.then(
        (_) => recoverPendingTransactions(reason: reason, force: true),
      );
    }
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

      var unfinishedQueryOk = false;
      if (_isStoreKit2()) {
        try {
          for (final transaction in await _fetchUnfinished()) {
            if (_walletAmountFor(transaction.productId) <= 0) continue;
            if (_isLocalStoreKit(_evidenceEnvironment(
                transaction.jsonRepresentation, transaction.receiptData))) {
              await _ignoreLocalStoreKitTransaction(
                transactionId: transaction.id,
                productId: transaction.productId,
                interactive: false,
              );
              continue;
            }
            AppleIapLog.event('UNFINISHED_FOUND', {
              'transactionId': transaction.id,
              'productId': transaction.productId,
              'environment': _environmentOfJson(transaction.jsonRepresentation),
            });
            _rememberSignedTransaction(transaction.id, transaction.receiptData);
            final owner = await _ownerForToken(transaction.appAccountToken);
            await _store.upsert(
              transactionId: transaction.id,
              productId: transaction.productId,
              ownerUserId: owner,
              now: _now(),
              environment:
                  _environmentOfJson(transaction.jsonRepresentation),
            );
            await _linkAttempt(
              transactionId: transaction.id,
              productId: transaction.productId,
              ownerUserId: owner,
              environment: _environmentOfJson(transaction.jsonRepresentation),
              interactive: false,
            );
          }
          unfinishedQueryOk = true;
        } catch (error) {
          AppleIapLog.event('UNFINISHED_QUERY_FAILED', {
            'error': error.runtimeType,
          });
        }
      }

      final now = _now();
      final retryAll =
        force || reason == 'launch' || reason == 'account_changed';
      final records = await _store.all();
      if (records.isNotEmpty) {
        _phase = AppleIapPurchasePhase.recovering;
        notifyListeners();
      }
      for (final record in records) {
        if (!_isDue(record, now, reason: reason, retryAll: retryAll)) continue;
        final outcome = await _processTransaction(
          transactionId: record.transactionId,
          productId: record.productId,
          interactive: false,
          showFailures: false,
          source: 'recovery_$reason',
        );
        if (outcome.kind == _OutcomeKind.credited && outcome.newCredit) {
          credited++;
        }
      }

      _lastUnfinishedQueryOk = unfinishedQueryOk;
      if (unfinishedQueryOk) await _resolveAttemptsWithoutPayment();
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
    // Rejected, under-review and other-account transactions are re-checked
    // only on launch or on request.
    if (record.waitsForManualCheck) return false;
    if (reason == 'connectivity' ||
        reason == 'resume' ||
        reason == 'screen_open') {
      return true;
    }
    // Bounded: the backoff timer gives up after maxAutomaticAttempts.
    if (record.attempts >= maxAutomaticAttempts) return false;
    final next = record.nextAttemptAt;
    return next == null || !next.isAfter(now);
  }

  void _scheduleRetry(List<AppleIapPendingTransaction> records) {
    _retryTimer?.cancel();
    _retryTimer = null;
    if (!_monitoring || _disposed) return;
    DateTime? earliest;
    for (final record in records) {
      if (record.waitsForManualCheck) continue;
      if (record.attempts >= maxAutomaticAttempts) continue;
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
    _scopedUserId = userId;
    final all = await _store.all();
    _visiblePending = List.unmodifiable(all.where(
      (record) => record.ownerUserId == null || record.ownerUserId == userId,
    ));
    await _syncAttempts(userId, all);
    return _visiblePending;
  }

  // ---------------------------------------------------------------------------
  // Verification and completion
  // ---------------------------------------------------------------------------

  /// Confirms one transaction with the backend and finishes it only when the
  /// backend reports `walletCreditStatus == CREDITED`.
  ///
  /// A transaction delivered by StoreKit with its JWS ([purchase] given) is
  /// sent to `POST api/apple/verify`. A pending one being recovered is looked
  /// up with `GET api/apple-iap/transactions/{id}`; `CREDIT_PENDING` asks for
  /// `POST .../retry`, and an unknown transaction (404) is verified if its
  /// JWS is available. [quiet] returns the message instead of showing it.
  Future<_Outcome> _processTransaction({
    required String transactionId,
    required String productId,
    required bool interactive,
    required bool showFailures,
    required String source,
    PurchaseDetails? purchase,
    bool quiet = false,
  }) async {
    if (await _store.isCredited(transactionId)) {
      // The backend already confirmed this credit but the app stopped before
      // finishing it. Finish without asking for a second credit.
      AppleIapLog.event('ALREADY_CREDITED', {
        'transactionId': transactionId,
        'productId': productId,
        'source': source,
      });
      // A redelivery re-adds the pending record before reaching here: drop
      // it again, or it would be listed (and block recharges) forever.
      await _store.markCredited(transactionId, now: _now());
      await _refreshVisiblePending();
      await _finish(transactionId, productId, purchase);
      if (interactive) {
        _isPurchasing = false;
        _activeProductId = null;
        notifyListeners();
      }
      return _Outcome(
        _OutcomeKind.credited,
        message: _creditedMessage(
          transactionId: transactionId,
          creditedAmount: null,
          alreadyProcessed: true,
          recovered: true,
        ),
      );
    }
    if (!_verificationInProgress.add(transactionId)) {
      return const _Outcome(_OutcomeKind.skipped);
    }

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
        return const _Outcome(_OutcomeKind.deferred);
      }
      if (record.ownerUserId != null && record.ownerUserId != userId) {
        // Never credit a payment to whoever happens to be signed in.
        await _deferForOwner(record, 'owner_mismatch');
        return const _Outcome(_OutcomeKind.deferred);
      }
      if (record.ownerUserId == null) {
        // Purchases whose token this device cannot attribute (older builds
        // without a token, or a reinstall). Bound to the first account that
        // checks them here; the backend still enforces the token's owner
        // (HTTP 403 for another account).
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
          'Confirming Your Payment',
          'Your Apple purchase is being verified securely.',
        );
      } else {
        notifyListeners();
      }

      final result = await _askBackend(
        transactionId: transactionId,
        productId: productId,
        fresh: purchase != null,
        interactive: interactive,
        attempt: record.attempts,
        source: source,
        environment: record.environment,
      );
      AppleIapLog.event('CREDIT_STATUS', {
        'transactionId': transactionId,
        'walletCreditStatus': result.rawStatus ?? '(absent)',
        'status': result.status?.name,
        'paymentStatus': result.paymentStatus ?? '(absent)',
        'duplicate': result.alreadyProcessed,
        'creditedAmount': result.creditedAmount,
        'walletHistoryId': result.walletHistoryId,
      });

      switch (result.status) {
        case AppleIapCreditStatus.credited:
          return await _onCredited(
            record: record,
            result: result,
            purchase: purchase,
            interactive: interactive,
            quiet: quiet,
          );
        case AppleIapCreditStatus.manualReview:
        case AppleIapCreditStatus.notCredited:
        case AppleIapCreditStatus.refunded:
        case AppleIapCreditStatus.revoked:
          // REFUNDED / REVOKED override any earlier credit: never finished
          // as a success here; the backend and support resolve it.
          record = record.copyWith(
            lastFailure: AppleIapFailureKind.underReview,
            // `<status>:<walletCreditStatus>`, e.g. `refunded:NOT_CREDITED`.
            lastReason: '${result.status!.name}:${result.rawStatus ?? ''}',
            clearNextAttempt: true,
          );
          await _store.update(record);
          return await _notCredited(record, interactive, showFailures, quiet);
        case AppleIapCreditStatus.creditPending:
        case AppleIapCreditStatus.unknown:
        case null:
          record = _withBackoff(
            record,
            AppleIapFailureKind.creditPending,
            result.rawStatus ?? 'status_absent',
          );
          await _store.update(record);
          return await _notCredited(record, interactive, showFailures, quiet);
      }
    } catch (error) {
      final failure = _classify(error);
      switch (failure.kind) {
        case AppleIapFailureKind.rejected:
          record = record.copyWith(
            rejections: record.rejections + 1,
            lastFailure: failure.kind,
            lastReason: failure.reason,
            clearNextAttempt: true,
          );
        case AppleIapFailureKind.forbidden:
          // Another account's transaction: never credited here.
          record = record.copyWith(
            lastFailure: failure.kind,
            lastReason: failure.reason,
            clearNextAttempt: true,
          );
        default:
          record = _withBackoff(record, failure.kind, failure.reason);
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
      // Only a lost connection is "interrupted"; a timeout or server error
      // stays "processing" with a could-not-check note (never presented as
      // an internet problem).
      final connectionLost = failure.reason == 'network';
      return _notCredited(record, interactive, showFailures, quiet,
          network: connectionLost,
          notice: failure.kind != AppleIapFailureKind.transient
              ? null
              : connectionLost
                  ? 'no_internet'
                  : 'timeout');
    } finally {
      _verificationInProgress.remove(transactionId);
      _isVerifying = false;
      await _refreshVisiblePending();
      if (!_disposed) notifyListeners();
    }
  }

  /// One backend round for a transaction; see [_processTransaction].
  Future<AppleIapWalletVerificationResult> _askBackend({
    required String transactionId,
    required String productId,
    required bool fresh,
    required bool interactive,
    required int attempt,
    required String source,
    String? environment,
  }) async {
    final signedTransaction = _signedTransactions[transactionId];

    Future<AppleIapWalletVerificationResult> verify() async {
      // The JWS is what the backend verifies; the legacy app receipt is sent
      // only without one (the backend reads `verificationData` as the
      // receipt when no signed evidence is supplied). Refreshing the receipt
      // can show an Apple ID prompt, so it is refreshed only for a live
      // purchase that has no JWS (StoreKit 1).
      String? receipt;
      if (signedTransaction == null) {
        receipt = await _receiptService.loadExistingBase64AppReceipt();
      }
      if (receipt == null && signedTransaction == null && interactive) {
        try {
          receipt = await _receiptService.loadBase64AppReceipt();
        } catch (_) {
          receipt = null;
        }
      }
      if (signedTransaction == null && receipt == null) {
        throw const AppleIapVerificationException(
          'No StoreKit verification data available',
          reason: 'verification_data_unavailable',
          isTransient: true,
        );
      }
      AppleIapLog.event('VERIFY_REQUEST', {
        'transactionId': transactionId,
        'productId': productId,
        'attempt': attempt,
        'source': source,
        'signedTransaction': signedTransaction != null,
        'receipt': receipt != null,
      });
      final result = await _walletService.verifyAppleIapPurchase(
        productId: productId,
        transactionId: transactionId,
        signedTransactionInfo: signedTransaction,
        receiptData: receipt,
      );
      if (result.status != null) return result;
      // No walletCreditStatus in the verify response: ask for it.
      try {
        final status =
            await _walletService.getAppleIapTransactionStatus(transactionId);
        return status.status == null ? result : status;
      } on AppleIapVerificationException catch (error) {
        if (error.isNotFound) return result;
        rethrow;
      }
    }

    if (fresh && (signedTransaction != null || interactive)) {
      return verify();
    }

    AppleIapLog.event('STATUS_REQUEST', {
      'transactionId': transactionId,
      'attempt': attempt,
      'source': source,
    });
    AppleIapWalletVerificationResult result;
    try {
      result = await _walletService.getAppleIapTransactionStatus(transactionId);
    } on AppleIapVerificationException catch (error) {
      if (!error.isNotFound) rethrow;
      // Unknown to the backend: it never received the transaction. Send the
      // signed proof when this device still has it; otherwise the retry
      // route looks the transaction up with Apple (ownership is checked
      // against the account token).
      if (signedTransaction != null) return verify();
      AppleIapLog.event('RETRY_REQUEST', {
        'transactionId': transactionId,
        'attempt': attempt,
        'reason': 'unknown_to_backend',
      });
      return _walletService.retryAppleIapTransaction(
        transactionId,
        environment: environment,
      );
    }
    if (result.status == AppleIapCreditStatus.creditPending) {
      AppleIapLog.event('RETRY_REQUEST', {
        'transactionId': transactionId,
        'attempt': attempt,
      });
      final retried = await _walletService.retryAppleIapTransaction(
        transactionId,
        environment: environment,
      );
      if (retried.status != null) result = retried;
    }
    return result;
  }

  Future<_Outcome> _onCredited({
    required AppleIapPendingTransaction record,
    required AppleIapWalletVerificationResult result,
    required PurchaseDetails? purchase,
    required bool interactive,
    required bool quiet,
  }) async {
    final transactionId = record.transactionId;
    await _store.markCredited(transactionId, now: _now());
    await _markAttemptCredited(
      transactionId,
      creditedAmount: result.creditedAmount,
      walletHistoryId: result.walletHistoryId,
    );
    _signedTransactions.remove(transactionId);
    AppleIapLog.event('WALLET_CREDIT_CONFIRMED', {
      'transactionId': transactionId,
      'productId': record.productId,
    });
    await _finish(transactionId, record.productId, purchase);

    if (interactive) {
      _isPurchasing = false;
      _activeProductId = null;
    }
    _phase = AppleIapPurchasePhase.credited;
    final message = _creditedMessage(
      transactionId: transactionId,
      creditedAmount: result.creditedAmount,
      alreadyProcessed: result.alreadyProcessed,
      recovered: !interactive,
    );
    if (quiet) {
      onWalletCredited?.call();
    } else {
      _deliver(message, interactive: interactive);
    }
    // Counted (and announced) whenever the backend confirms the credit in
    // this call, including `duplicate: true`: this device had not confirmed
    // it yet, so the customer has not been told.
    return _Outcome(
      _OutcomeKind.credited,
      message: message,
      newCredit: true,
    );
  }

  AppleIapPendingTransaction _withBackoff(
    AppleIapPendingTransaction record,
    AppleIapFailureKind kind,
    String reason,
  ) {
    final step = (record.attempts - 1).clamp(0, retryBackoff.length - 1);
    return record.copyWith(
      lastFailure: kind,
      lastReason: reason,
      nextAttemptAt: _now().add(retryBackoff[step]),
    );
  }

  Future<_Outcome> _notCredited(
    AppleIapPendingTransaction record,
    bool interactive,
    bool showFailures,
    bool quiet, {
    bool network = false,
    String? notice,
  }) async {
    if (interactive) {
      _isPurchasing = false;
      _activeProductId = null;
    }
    final review = record.requiresSupport;
    _phase = review
        ? AppleIapPurchasePhase.requiresSupport
        : AppleIapPurchasePhase.verificationPending;
    final message = review
        ? _reviewMessageFor(record.transactionId)
        : _pendingMessageFor(record.transactionId,
            network: network, notice: notice);
    if (showFailures && !quiet) {
      _setMessage(
        message.type,
        message.title,
        message.message,
        reference: message.reference,
        // "Interrupted" already says the connection dropped.
        notice: message.type == AppleIapDialogType.network
            ? null
            : message.notice,
      );
    }
    _scheduleRetry(await _store.all());
    return _Outcome(
      review ? _OutcomeKind.underReview : _OutcomeKind.pending,
      message: message,
    );
  }

  AppleIapUserMessage _creditedMessage({
    required String transactionId,
    required double? creditedAmount,
    required bool alreadyProcessed,
    required bool recovered,
  }) {
    final String title;
    final String text;
    if (alreadyProcessed) {
      // Idempotent replay: say so, rather than announcing a new credit.
      title = 'Payment Already Added';
      text = 'This Apple payment was already added to your wallet. '
          'You have not been charged again.';
    } else {
      title = recovered ? 'Payment Confirmed' : 'Wallet Recharge Successful';
      text = creditedAmount == null
          ? 'Your wallet has been recharged. Your updated balance is shown '
              'in your wallet.'
          : '\u20B9${creditedAmount.toStringAsFixed(2)} has been added '
              'to your wallet.';
    }
    return AppleIapUserMessage(
      type:
          recovered ? AppleIapDialogType.restored : AppleIapDialogType.success,
      title: title,
      message: text,
      // Only what the backend reported; never the pack price.
      creditedAmount: alreadyProcessed ? null : creditedAmount,
      reference: transactionId,
      alreadyProcessed: alreadyProcessed,
    );
  }

  AppleIapUserMessage _pendingMessageFor(
    String transactionId, {
    bool network = false,
    String? notice,
  }) =>
      AppleIapUserMessage(
        notice: notice,
        type: network
            ? AppleIapDialogType.network
            : AppleIapDialogType.verificationPending,
        title: 'Payment Confirmation Pending',
        message: 'Apple has taken your payment, but we could not confirm it '
            'with Filmytell yet. Your wallet will be credited automatically '
            'once it is confirmed; please do not pay again.',
        reference: transactionId,
      );

  AppleIapUserMessage _reviewMessageFor(String transactionId) =>
      AppleIapUserMessage(
        type: AppleIapDialogType.requiresSupport,
        title: 'Payment Under Review',
        message: 'We could not confirm your Apple payment automatically. '
            'Please contact Filmytell support with reference $transactionId. '
            'Please do not pay again for the same pack.',
        reference: transactionId,
      );

  Future<void> _deferForOwner(
    AppleIapPendingTransaction record,
    String reason,
  ) async {
    if (_activeProductId == record.productId) {
      _isPurchasing = false;
      _activeProductId = null;
    }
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
      if (error.isForbidden) {
        return _Failure(AppleIapFailureKind.forbidden, error.reason);
      }
      if (error.isNotFound) {
        return _Failure(AppleIapFailureKind.creditPending, error.reason);
      }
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
    if (interactive || _screens.isNotEmpty) {
      _setMessage(
        message.type,
        message.title,
        message.message,
        creditedAmount: message.creditedAmount,
        reference: message.reference,
        alreadyProcessed: message.alreadyProcessed,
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

  /// The transaction's environment from its JSON, else from the signed
  /// transaction's payload (the JWS middle part).
  String? _evidenceEnvironment(String? json, String? jws) {
    final fromJson = _environmentOfJson(json);
    if (fromJson != null) return fromJson;
    final parts = (jws ?? '').split('.');
    if (parts.length != 3) return null;
    try {
      final payload =
          utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
      return _jsonField(payload, 'environment');
    } catch (_) {
      return null;
    }
  }

  /// A local StoreKit (Xcode) transaction: never sent to the backend, never
  /// recorded as a pending wallet payment, and left as it is in StoreKit
  /// (local testing tools own it). An attempt this session started for it
  /// is closed without any wallet credit.
  Future<void> _ignoreLocalStoreKitTransaction({
    required String transactionId,
    required String productId,
    required bool interactive,
  }) async {
    AppleIapLog.event('LOCAL_STOREKIT_TRANSACTION_IGNORED', {
      'transactionId': transactionId.isEmpty ? '(none)' : transactionId,
      'productId': productId,
    });
    _signedTransactions.remove(transactionId);
    if (!interactive) return;
    final attemptId = _activeAttemptId;
    _isPurchasing = false;
    _activeProductId = null;
    _phase = AppleIapPurchasePhase.idle;
    if (attemptId != null) {
      await _closeAttempt(
          attemptId, AppleRechargeStage.notStarted, 'local_storekit_test');
    }
    _setMessage(
      AppleIapDialogType.notStarted,
      'Local StoreKit test purchase',
      'This purchase was made with a local StoreKit test configuration. It '
          'was not sent to Filmytell and no wallet credit was added.',
      notice: 'local_storekit',
    );
  }

  String? _jsonField(String? json, String field) {
    if (json == null || json.isEmpty) return null;
    try {
      final decoded = jsonDecode(json);
      if (decoded is Map) return decoded[field]?.toString();
    } catch (_) {}
    return null;
  }

  // ---------------------------------------------------------------------------
  // Recharge attempts (wallet history)
  // ---------------------------------------------------------------------------

  Future<AppleRechargeAttempt> _beginAttempt({
    required int userId,
    required ProductDetails product,
  }) async {
    final now = _now();
    final random = Random.secure();
    final suffix = List.generate(
        6, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final attempt = AppleRechargeAttempt(
      localId: 'apl_${now.millisecondsSinceEpoch}_$suffix',
      userId: userId,
      productId: product.id,
      walletAmount: _walletAmountFor(product.id),
      displayPrice: product.price,
      currencyCode: product.currencyCode,
      createdAt: now,
      updatedAt: now,
      stage: AppleRechargeStage.initiated,
      reason: 'initiated',
    );
    await _store.saveAttempt(attempt);
    _activeAttemptId = attempt.localId;
    AppleIapLog.event('ATTEMPT_CREATED', {
      'localId': attempt.localId,
      'productId': product.id,
    });
    await _refreshVisiblePending();
    notifyListeners();
    return attempt;
  }

  Future<void> _updateAttempt(
    String localId,
    AppleRechargeAttempt Function(AppleRechargeAttempt attempt) change,
  ) async {
    final attempt = await _store.attempt(localId);
    if (attempt == null) return;
    await _store.saveAttempt(change(attempt).copyWith(updatedAt: _now()));
    await _refreshVisiblePending();
    if (!_disposed) notifyListeners();
  }

  Future<void> _closeAttempt(
    String localId,
    AppleRechargeStage stage,
    String reason,
  ) async {
    if (_activeAttemptId == localId) _activeAttemptId = null;
    await _updateAttempt(localId, (a) {
      if (a.hasTransaction || a.isClosed) return a; // a payment exists
      return a.copyWith(stage: stage, reason: reason);
    });
    AppleIapLog.event('ATTEMPT_CLOSED', {'localId': localId, 'stage': stage});
  }

  /// A StoreKit result without a transaction (pending, error, cancel) for
  /// the attempt whose sheet this session opened.
  Future<void> _updateActiveAttempt(
    String productId,
    AppleRechargeStage stage,
    String reason,
  ) async {
    final localId = _activeAttemptId;
    if (localId == null) return;
    final attempt = await _store.attempt(localId);
    if (attempt == null ||
        attempt.productId != productId ||
        attempt.hasTransaction) {
      return;
    }
    if (stage != AppleRechargeStage.deferred) _activeAttemptId = null;
    await _updateAttempt(
        localId, (a) => a.copyWith(stage: stage, reason: reason));
  }

  /// Ties a paid Apple transaction to its attempt: the attempt whose sheet
  /// this session opened, else the owner's latest open attempt for the same
  /// product. A transaction without one gets its own attempt in
  /// [_syncAttempts].
  Future<void> _linkAttempt({
    required String transactionId,
    required String productId,
    required int? ownerUserId,
    required String? environment,
    required bool interactive,
  }) async {
    if (await _store.attemptForTransaction(transactionId) != null) return;
    AppleRechargeAttempt? target;
    final activeId = _activeAttemptId;
    if (interactive && activeId != null) {
      final active = await _store.attempt(activeId);
      if (active != null &&
          active.productId == productId &&
          !active.hasTransaction) {
        target = active;
      }
    }
    if (target == null && ownerUserId != null) {
      for (final attempt in await _store.attempts()) {
        if (attempt.userId == ownerUserId &&
            attempt.productId == productId &&
            !attempt.hasTransaction &&
            (attempt.stage == AppleRechargeStage.initiated ||
                attempt.stage == AppleRechargeStage.purchasing ||
                attempt.stage == AppleRechargeStage.deferred)) {
          target = attempt;
          break;
        }
      }
    }
    if (target == null) return;
    if (_activeAttemptId == target.localId) _activeAttemptId = null;
    await _store.saveAttempt(target.copyWith(
      stage: AppleRechargeStage.paid,
      transactionId: transactionId,
      environment: environment,
      updatedAt: _now(),
      reason: 'apple_paid',
    ));
    AppleIapLog.event('ATTEMPT_LINKED', {
      'localId': target.localId,
      'transactionId': transactionId,
    });
  }

  Future<void> _markAttemptCredited(
    String transactionId, {
    double? creditedAmount,
    int? walletHistoryId,
  }) async {
    final attempt = await _store.attemptForTransaction(transactionId);
    if (attempt == null) return;
    await _store.saveAttempt(attempt.copyWith(
      stage: AppleRechargeStage.credited,
      creditedAmount: creditedAmount,
      walletHistoryId: walletHistoryId,
      updatedAt: _now(),
      reason: 'credited',
    ));
  }

  /// After a successful `Transaction.unfinished` query, an attempt that
  /// never received an Apple transaction has no payment: wallet purchases
  /// are never finished before their credit, so a completed payment would
  /// have been in that list. Closed as "not started" (nothing charged).
  Future<void> _resolveAttemptsWithoutPayment() async {
    for (final attempt in await _store.attempts()) {
      if (attempt.hasTransaction) continue;
      if (attempt.stage != AppleRechargeStage.initiated &&
          attempt.stage != AppleRechargeStage.purchasing) {
        continue;
      }
      if (_isPurchasing && attempt.localId == _activeAttemptId) continue;
      await _store.saveAttempt(attempt.copyWith(
        stage: AppleRechargeStage.notStarted,
        updatedAt: _now(),
        reason: 'no_storekit_transaction',
      ));
      AppleIapLog.event('ATTEMPT_NO_PAYMENT', {'localId': attempt.localId});
    }
  }

  static bool _isRefundClosed(AppleIapPendingTransaction record) {
    final reason = record.lastReason ?? '';
    return (reason.startsWith('refunded:') || reason.startsWith('revoked:')) &&
        reason.endsWith(':NOT_CREDITED');
  }

  /// Mirrors each linked attempt's stage from its transaction, gives every
  /// owned pending transaction an attempt, prunes old closed attempts, and
  /// scopes the visible history to [userId].
  Future<void> _syncAttempts(
    int? userId,
    List<AppleIapPendingTransaction> pending,
  ) async {
    final now = _now();
    final byTransaction = {
      for (final record in pending) record.transactionId: record,
    };
    var attempts = await _store.attempts();
    final linked = {
      for (final attempt in attempts)
        if (attempt.hasTransaction) attempt.transactionId!,
    };
    for (final record in pending) {
      final owner = record.ownerUserId;
      if (owner == null || linked.contains(record.transactionId)) continue;
      await _store.saveAttempt(AppleRechargeAttempt(
        localId: 'apl_tx_${record.transactionId}',
        userId: owner,
        productId: record.productId,
        walletAmount: _walletAmountFor(record.productId),
        createdAt: record.firstSeenAt,
        updatedAt: now,
        stage: AppleRechargeStage.paid,
        transactionId: record.transactionId,
        environment: record.environment,
        reason: 'recovered',
      ));
    }
    attempts = await _store.attempts();
    for (final attempt in attempts) {
      if (attempt.isClosed) {
        final keepFor = attempt.stage == AppleRechargeStage.credited
            ? closedCreditedRetention
            : closedHistoryRetention;
        if (now.difference(attempt.updatedAt) > keepFor) {
          await _store.removeAttempt(attempt.localId);
        }
        continue;
      }
      final transactionId = attempt.transactionId;
      if (transactionId == null) continue;
      AppleRechargeStage? stage;
      if (await _store.isCredited(transactionId)) {
        stage = AppleRechargeStage.credited;
      } else {
        final record = byTransaction[transactionId];
        if (record != null) {
          stage = !record.requiresSupport
              ? AppleRechargeStage.paid
              : _isRefundClosed(record)
                  ? AppleRechargeStage.refunded
                  : AppleRechargeStage.underReview;
        }
      }
      if (stage != null && stage != attempt.stage) {
        await _store.saveAttempt(attempt.copyWith(
          stage: stage,
          updatedAt: now,
          reason: stage.name,
        ));
      }
    }
    _userAttempts = userId == null
        ? const []
        : List.unmodifiable(
            (await _store.attempts()).where((a) => a.userId == userId));
  }

  /// "Check Payment Status" for one recharge attempt: only that attempt is
  /// checked, concurrent taps share one request, and a new purchase is
  /// never started. Returns null when there is nothing to report (another
  /// account is now signed in, or the attempt is gone).
  Future<AppleIapUserMessage?> checkAttempt(String localId) {
    final running = _attemptChecks[localId];
    if (running != null) return running;
    final check = _checkAttempt(localId).whenComplete(() {
      _attemptChecks.remove(localId);
      if (!_disposed) notifyListeners();
    });
    _attemptChecks[localId] = check;
    notifyListeners();
    return check;
  }

  Future<AppleIapUserMessage?> _checkAttempt(String localId) async {
    final userId = await _currentUserId();
    var attempt = await _store.attempt(localId);
    if (attempt == null || userId == null || attempt.userId != userId) {
      return null;
    }
    if (!await _isOnline()) {
      final transactionId = attempt.transactionId;
      return transactionId != null
          ? _pendingMessageFor(transactionId, notice: 'no_internet')
          : _interruptedMessage(attempt.localId, notice: 'no_internet');
    }
    await _store.saveAttempt(attempt.copyWith(
      lastCheckedAt: _now(),
      checks: attempt.checks + 1,
    ));
    AppleIapLog.event('ATTEMPT_CHECK', {
      'localId': localId,
      'transactionId': attempt.transactionId ?? '(none)',
    });

    if (!attempt.hasTransaction) {
      // No Apple transaction ID: ask StoreKit first (never the status API
      // with an empty ID). A paid purchase is linked by this recovery.
      await recoverPendingTransactions(reason: 'manual', force: true);
      attempt = await _store.attempt(localId);
      if (attempt == null) return null;
      if (!attempt.hasTransaction) {
        if (attempt.stage == AppleRechargeStage.deferred) {
          return const AppleIapUserMessage(
            type: AppleIapDialogType.pending,
            title: 'Purchase pending',
            message: 'Apple is still processing this purchase. Your wallet '
                'will be credited once Apple approves it.',
          );
        }
        if (attempt.stage == AppleRechargeStage.notStarted &&
            _lastUnfinishedQueryOk) {
          return const AppleIapUserMessage(
            type: AppleIapDialogType.cancelled,
            title: 'Payment not completed',
            message: 'No completed Apple payment was found for this recharge.',
            notice: 'no_payment_found',
          );
        }
        return _interruptedMessage(attempt.localId, notice: 'timeout');
      }
    }
    final message = await checkTransaction(attempt.transactionId!);
    await _refreshVisiblePending();
    return message;
  }

  /// A StoreKit purchase error raised by Apple Account authentication
  /// (Apple's "Verification Failed" sign-in), before any transaction exists.
  /// The plugin passes the native error's description as the code.
  @visibleForTesting
  static bool isAppleAccountError(Object error) {
    if (error is! PlatformException) return false;
    final text = '${error.code} ${error.message} ${error.details}';
    return RegExp(
      r'AKAuthenticationError|AMSErrorDomain Code=6\b|'
      r'Authentication ?Failed|authenticationFailed',
      caseSensitive: false,
    ).hasMatch(text);
  }

  /// StoreKit reported the customer's cancellation as an error
  /// (`StoreKitError.userCancelled` / `SKErrorPaymentCancelled`).
  @visibleForTesting
  static bool isStoreKitUserCancellation(Object error) {
    if (error is! PlatformException) return false;
    final text = '${error.code} ${error.message}';
    return text.contains('userCancelled') ||
        RegExp(r'SKErrorDomain Code=2\b').hasMatch(text);
  }

  /// `Domain/Code` of a StoreKit error for logs (never its description).
  @visibleForTesting
  static String storeKitErrorSummary(Object error) {
    if (error is! PlatformException) return error.runtimeType.toString();
    final text = '${error.code} ${error.message}';
    final match =
        RegExp(r'Error Domain=([A-Za-z0-9_.]+) Code=(-?\d+)').firstMatch(text);
    if (match != null) return '${match[1]}/${match[2]}';
    final code = error.code;
    return code.length <= 40 && !code.contains(' ') ? code : 'PlatformException';
  }

  /// Why a purchase could not start (nothing was charged), for the
  /// customer message: offline, the payment service unreachable or
  /// failing, or another reason.
  Future<String> _notStartedNotice(Object error) async {
    if (!await _isOnline()) return 'offline_before_payment';
    final reason = error is AppleIapAccountTokenException ? error.reason : '';
    final status = int.tryParse(reason.replaceFirst('http_', '')) ?? 0;
    if (error is TimeoutException ||
        error is SocketException ||
        error is http.ClientException ||
        status >= 500 ||
        status == 408 ||
        status == 429) {
      return 'service_unavailable';
    }
    return 'not_started';
  }

  AppleIapUserMessage _interruptedMessage(String localId, {String? notice}) =>
      AppleIapUserMessage(
        type: AppleIapDialogType.network,
        title: 'Payment Interrupted',
        message: 'Your recharge was interrupted. It is saved and will be '
            'checked again.',
        reference: localId,
        notice: notice,
      );

  /// Dismisses an attempt that never received an Apple transaction (for
  /// example the app closed on the Apple sheet). A late Apple payment is
  /// still delivered by StoreKit and gets its own history entry.
  Future<void> dismissAttempt(String localId) async {
    final userId = await _currentUserId();
    final attempt = await _store.attempt(localId);
    if (attempt == null || attempt.userId != userId) return;
    if (attempt.hasTransaction || attempt.isClosed) return;
    if (_attemptBusy(attempt)) return;
    await _closeAttempt(
        localId, AppleRechargeStage.cancelled, 'dismissed_not_started');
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
    double? creditedAmount,
    String? reference,
    bool alreadyProcessed = false,
    String? notice,
  }) {
    _pendingMessage = AppleIapUserMessage(
      type: type,
      title: title,
      message: message,
      creditedAmount: creditedAmount,
      reference: reference,
      alreadyProcessed: alreadyProcessed,
      notice: notice,
    );
    _errorMessage = type == AppleIapDialogType.success ||
            type == AppleIapDialogType.pending ||
            type == AppleIapDialogType.restored ||
            type == AppleIapDialogType.verification ||
            type == AppleIapDialogType.verificationPending ||
            type == AppleIapDialogType.network ||
            type == AppleIapDialogType.requiresSupport
        ? null
        : message;
    if (notify && !_disposed) notifyListeners();
  }

  /// Async work (recovery, checks) can finish after [dispose]: never notify
  /// a disposed notifier.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    _connectivitySubscription?.cancel();
    _purchaseSubscription?.cancel();
    if (_monitoring) {
      WidgetsBinding.instance.removeObserver(this);
      _sessionChanges.removeListener(_onSessionChanged);
    }
    super.dispose();
  }
}

enum _OutcomeKind { credited, pending, underReview, deferred, skipped }

class _Outcome {
  const _Outcome(this.kind, {this.message, this.newCredit = false});

  final _OutcomeKind kind;
  final AppleIapUserMessage? message;

  /// The backend confirmed the credit in this call (it was announced), as
  /// opposed to a credit this device had already recorded.
  final bool newCredit;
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

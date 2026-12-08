import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/payment/models/payment_gateway_type.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';
import 'package:ott/app/core/payment/razorpay/wallet_api_debug_log.dart';
import 'package:ott/app/core/utils/app_l10n.dart';
import 'package:ott/app/core/utils/movie_wallet_purchase_log.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';

/// Android and web wallet-recharge verification that survives interruptions.
///
/// Razorpay captures the money independently of the app, but the Filmytell
/// wallet is credited only by the backend's POST /api/razorpay/verify-payment.
/// This file makes that call recoverable on Android:
///
/// * the Razorpay order is recorded before checkout opens, and the payment
///   details are persisted (SharedPreferences) as soon as the SDK reports
///   success, before verification starts;
/// * verification has an explicit timeout and bounded retries of recoverable
///   failures only, always with the identical request body;
/// * unresolved payments are retried on app start and on resume for the same
///   signed-in user, and removed only after the backend confirms them.
///
/// A recharge counts as successful only when recharge-status reports
/// `walletCreditStatus == CREDITED` for this order (and payment). iOS uses
/// Apple In-App Purchase and never reaches this code.

const _logPrefix = '[WALLET_RECHARGE]';

void _log(String message) =>
    MovieWalletPurchaseLog.info(message, prefix: _logPrefix);

/// Masks a Razorpay identifier for logs (keeps the last 6 characters).
String maskRazorpayId(String? id) {
  final value = id?.trim() ?? '';
  if (value.isEmpty) return '<none>';
  if (value.length <= 6) return '***';
  return '***${value.substring(value.length - 6)}';
}

enum PendingVerificationState {
  /// Proceed to Pay was pressed; no Razorpay order exists yet.
  initiated,

  /// Checkout opened for this order; no SDK result received yet.
  awaitingCallback,

  /// Razorpay reported success; backend verification not yet confirmed.
  pending,

  /// The backend rejected verification (for example an invalid signature).
  rejected,

  /// The outcome cannot be resolved by retrying; support/reconciliation
  /// is required. Never retried automatically.
  needsReconciliation,

  /// Definitively failed with no captured payment (kept for history).
  failed,

  /// Cancelled by the user, or never started (kept for history).
  cancelled,

  /// The backend confirmed `walletCreditStatus == CREDITED`.
  credited,

  /// The backend reports the payment as refunded.
  refunded,
}

/// One wallet recharge attempt, from Proceed to Pay until it is resolved.
/// The same record (same [localId]) is used for the whole lifecycle.
@immutable
class PendingRazorpayVerification {
  PendingRazorpayVerification({
    String? localId,
    required this.orderId,
    required this.amountPaise,
    required this.userId,
    required this.plan,
    required this.createdAt,
    required this.state,
    this.paymentId,
    this.signature,
    this.attempts = 0,
    this.lastOutcome,
    this.attemptRef,
    this.currency = 'INR',
    DateTime? updatedAt,
    this.lastCheckedAt,
    this.walletHistoryId,
    this.creditedAmount,
  })  : localId = (localId?.isNotEmpty ?? false) ? localId! : 'order:$orderId',
        updatedAt = updatedAt ?? createdAt;

  /// Stable local identifier for this attempt.
  final String localId;

  /// Razorpay order ID; empty until the backend has created the order.
  final String orderId;
  final String? paymentId;

  /// Needed to repeat POST verify-payment exactly; never logged and never
  /// written to SharedPreferences (kept in secure storage).
  final String? signature;

  /// Amount of the attempt in integer paise (the order amount once known).
  final int amountPaise;
  final int userId;
  final int plan;
  final DateTime createdAt;
  final PendingVerificationState state;
  final int attempts;
  final String? lastOutcome;

  /// Idempotency reference sent with create-order for this attempt.
  final String? attemptRef;
  final String currency;
  final DateTime updatedAt;
  final DateTime? lastCheckedAt;

  /// Backend wallet history entry for the credit (from recharge-status).
  final String? walletHistoryId;

  /// Rupees the backend credited (only when [state] is credited).
  final double? creditedAmount;

  bool get hasOrder => orderId.isNotEmpty;

  /// The attempt is finished (no further automatic checks).
  bool get isClosed =>
      state == PendingVerificationState.failed ||
      state == PendingVerificationState.cancelled ||
      state == PendingVerificationState.credited ||
      state == PendingVerificationState.refunded;

  bool get canVerify =>
      state == PendingVerificationState.pending &&
      hasOrder &&
      (paymentId?.isNotEmpty ?? false) &&
      (signature?.isNotEmpty ?? false) &&
      amountPaise > 0;

  /// The existing verify-payment request contract (field names unchanged).
  /// Built from stored values only, so every retry sends the same body.
  Map<String, dynamic> verifyBody() => {
        'amount': amountPaise / 100,
        'plan': plan,
        'razorPayOrderId': orderId,
        'signature': signature,
        'transactionId': paymentId,
        'userId': userId,
      };

  PendingRazorpayVerification copyWith({
    String? orderId,
    int? amountPaise,
    String? paymentId,
    String? signature,
    PendingVerificationState? state,
    int? attempts,
    String? lastOutcome,
    String? currency,
    DateTime? lastCheckedAt,
    String? walletHistoryId,
    double? creditedAmount,
  }) =>
      PendingRazorpayVerification(
        localId: localId,
        orderId: orderId ?? this.orderId,
        amountPaise: amountPaise ?? this.amountPaise,
        userId: userId,
        plan: plan,
        createdAt: createdAt,
        paymentId: paymentId ?? this.paymentId,
        signature: signature ?? this.signature,
        state: state ?? this.state,
        attempts: attempts ?? this.attempts,
        lastOutcome: lastOutcome ?? this.lastOutcome,
        attemptRef: attemptRef,
        currency: currency ?? this.currency,
        updatedAt: DateTime.now().toUtc(),
        lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
        walletHistoryId: walletHistoryId ?? this.walletHistoryId,
        creditedAmount: creditedAmount ?? this.creditedAmount,
      );

  /// Persisted form. The signature is deliberately excluded.
  Map<String, dynamic> toJson() => {
        'localId': localId,
        'orderId': orderId,
        'paymentId': paymentId,
        'amountPaise': amountPaise,
        'userId': userId,
        'plan': plan,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'state': state.name,
        'attempts': attempts,
        'lastOutcome': lastOutcome,
        'attemptRef': attemptRef,
        'currency': currency,
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'lastCheckedAt': lastCheckedAt?.toUtc().toIso8601String(),
        'walletHistoryId': walletHistoryId,
        'creditedAmount': creditedAmount,
      };

  static PendingRazorpayVerification? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final orderId = raw['orderId']?.toString() ?? '';
    final localId = raw['localId']?.toString() ?? '';
    final amount = raw['amountPaise'];
    final userId = raw['userId'];
    final createdAt = DateTime.tryParse(raw['createdAt']?.toString() ?? '');
    final state = PendingVerificationState.values
        .where((value) => value.name == raw['state'])
        .firstOrNull;
    if ((orderId.isEmpty && localId.isEmpty) ||
        amount is! int ||
        userId is! int ||
        createdAt == null ||
        state == null) {
      return null;
    }
    final credited = raw['creditedAmount'];
    return PendingRazorpayVerification(
      localId: localId,
      orderId: orderId,
      paymentId: raw['paymentId']?.toString(),
      // Records written by older app versions kept the signature here; it is
      // moved to secure storage on the next write.
      signature: raw['signature']?.toString(),
      amountPaise: amount,
      userId: userId,
      plan: raw['plan'] is int ? raw['plan'] as int : 0,
      createdAt: createdAt.toUtc(),
      state: state,
      attempts: raw['attempts'] is int ? raw['attempts'] as int : 0,
      lastOutcome: raw['lastOutcome']?.toString(),
      attemptRef: raw['attemptRef']?.toString(),
      currency: raw['currency']?.toString() ?? 'INR',
      updatedAt: DateTime.tryParse(raw['updatedAt']?.toString() ?? '')?.toUtc(),
      lastCheckedAt:
          DateTime.tryParse(raw['lastCheckedAt']?.toString() ?? '')?.toUtc(),
      walletHistoryId: raw['walletHistoryId']?.toString(),
      creditedAmount: credited is num ? credited.toDouble() : null,
    );
  }
}

/// Keeps payment signatures out of SharedPreferences (Android Keystore /
/// iOS Keychain; WebCrypto-encrypted storage on web). Falls back to memory
/// for the session if secure storage is unavailable.
class RazorpaySignatureVault {
  RazorpaySignatureVault({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  final Map<String, String> _memory = {};

  static String _key(String localId) => 'rzp_wallet_sig_$localId';

  Future<String?> read(String localId) async {
    final cached = _memory[localId];
    if (cached != null) return cached;
    try {
      return await _storage.read(key: _key(localId));
    } catch (_) {
      return null;
    }
  }

  Future<void> write(String localId, String signature) async {
    _memory[localId] = signature;
    try {
      await _storage.write(key: _key(localId), value: signature);
    } catch (_) {}
  }

  Future<void> delete(String localId) async {
    _memory.remove(localId);
    try {
      await _storage.delete(key: _key(localId));
    } catch (_) {}
  }
}

/// Local persistence (app-private SharedPreferences, the app's existing
/// store) of every recharge attempt, keyed by [PendingRazorpayVerification.
/// localId]; writes are serialized. Signatures live in [RazorpaySignatureVault].
class PendingRazorpayVerificationStore {
  PendingRazorpayVerificationStore({RazorpaySignatureVault? vault})
      : _vault = vault ?? RazorpaySignatureVault();

  static const storageKey = 'pending_razorpay_wallet_verifications_v1';

  final RazorpaySignatureVault _vault;

  /// Called after every successful write (the wallet page listens).
  VoidCallback? onChanged;

  Future<void> _writeChain = Future<void>.value();

  Future<List<PendingRazorpayVerification>> loadAll() async {
    await _writeChain;
    return _loadUnchained(await SharedPreferences.getInstance());
  }

  /// By Razorpay order ID (records without an order never match).
  Future<PendingRazorpayVerification?> find(String orderId) async =>
      orderId.isEmpty
          ? null
          : (await loadAll()).where((r) => r.orderId == orderId).firstOrNull;

  Future<PendingRazorpayVerification?> findLocal(String localId) async =>
      (await loadAll()).where((r) => r.localId == localId).firstOrNull;

  /// Inserts or replaces the record with the same local ID (or, for records
  /// created before local IDs existed, the same order ID).
  Future<void> upsert(PendingRazorpayVerification record) => _mutate((records) {
        records.removeWhere((r) => _same(r, record));
        records.add(record);
      });

  /// Removes by local ID or Razorpay order ID.
  Future<void> remove(String id) => _mutate((records) => records
      .removeWhere((r) => r.localId == id || (r.hasOrder && r.orderId == id)));

  static bool _same(
          PendingRazorpayVerification a, PendingRazorpayVerification b) =>
      a.localId == b.localId || (a.hasOrder && a.orderId == b.orderId);

  Future<void> _mutate(
    void Function(List<PendingRazorpayVerification> records) change,
  ) {
    final next = _writeChain.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      final records = await _loadUnchained(prefs);
      final before = {for (final r in records) r.localId};
      change(records);
      final after = {for (final r in records) r.localId};
      for (final record in records) {
        final signature = record.signature;
        if (signature != null && signature.isNotEmpty) {
          await _vault.write(record.localId, signature);
        }
      }
      for (final removed in before.difference(after)) {
        await _vault.delete(removed);
      }
      await prefs.setString(
        storageKey,
        jsonEncode(records.map((r) => r.toJson()).toList()),
      );
      onChanged?.call();
    });
    _writeChain = next.catchError((_) {});
    return next;
  }

  Future<List<PendingRazorpayVerification>> _loadUnchained(
    SharedPreferences prefs,
  ) async {
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      final records = decoded
          .map(PendingRazorpayVerification.fromJson)
          .whereType<PendingRazorpayVerification>()
          .toList();
      for (var i = 0; i < records.length; i++) {
        final record = records[i];
        if (record.signature == null || record.signature!.isEmpty) {
          final signature = await _vault.read(record.localId);
          if (signature != null) {
            records[i] = PendingRazorpayVerification(
              localId: record.localId,
              orderId: record.orderId,
              paymentId: record.paymentId,
              signature: signature,
              amountPaise: record.amountPaise,
              userId: record.userId,
              plan: record.plan,
              createdAt: record.createdAt,
              state: record.state,
              attempts: record.attempts,
              lastOutcome: record.lastOutcome,
              attemptRef: record.attemptRef,
              currency: record.currency,
              updatedAt: record.updatedAt,
              lastCheckedAt: record.lastCheckedAt,
              walletHistoryId: record.walletHistoryId,
              creditedAmount: record.creditedAmount,
            );
          }
        }
      }
      return records;
    } catch (_) {
      return [];
    }
  }
}

enum RazorpayVerificationStatus {
  verified,
  timeout,
  network,
  server,
  unauthenticated,

  /// Backend confirmed verification failed (for example invalid signature).
  rejected,

  /// A non-retryable response whose meaning is not confirmed by the contract.
  unresolved,
}

@immutable
class RazorpayVerificationOutcome {
  const RazorpayVerificationOutcome(
    this.status, {
    this.httpStatus,
    this.message,
    this.creditedAmount,
  });

  final RazorpayVerificationStatus status;
  final int? httpStatus;
  final String? message;

  /// Rupees credited, from recharge-status (verified outcomes only).
  final double? creditedAmount;

  bool get isRetryable =>
      status == RazorpayVerificationStatus.timeout ||
      status == RazorpayVerificationStatus.network ||
      status == RazorpayVerificationStatus.server;
}

typedef VerifyPaymentTransport = Future<http.Response> Function(
  Map<String, dynamic> body,
);

/// GET /api/razorpay/recharge-status?orderId=... for the signed-in owner.
typedef RechargeStatusTransport = Future<http.Response> Function(
  String orderId,
);

/// POST /api/razorpay/recharge-status?orderId=... (reconcile with Razorpay).
typedef RechargeReconcileTransport = Future<http.Response> Function(
  String orderId,
);

/// Server-side state of a wallet recharge order, read from
/// `data.walletCreditStatus` / `data.paymentStatus`.
enum RechargeCreditStatus {
  /// `walletCreditStatus == CREDITED`: the wallet holds this payment.
  credited,

  /// Known to the backend but not credited yet.
  pending,

  /// An older order the backend has flagged for support review.
  legacyReview,

  /// The payment attempt failed, was cancelled or refunded.
  failed,

  /// No usable answer (network, 404, older backend without the endpoint).
  unknown,
}

/// `lastOutcome` of an order whose SDK callback never arrived but whose
/// payment the backend reports as authorized/captured (money taken).
const paymentReceivedAwaitingCredit = 'payment_received_awaiting_credit';

/// `lastOutcome` of an order whose Razorpay Checkout reported cancellation
/// or an error. Not a financial outcome: the customer may already have paid
/// (closed Checkout before verification), so it stays Processing until the
/// backend answers.
const checkoutClosedOutcome = 'checkout_closed';

/// `lastOutcome` of an attempt whose order creation timed out or lost the
/// connection: the order may exist, but checkout never opened.
const orderInterruptedOutcome = 'order_interrupted';

/// One recharge-status answer with the raw values used for diagnostics.
@immutable
class RechargeStatusSnapshot {
  const RechargeStatusSnapshot(
    this.status, {
    this.httpStatus,
    this.walletCreditStatus,
    this.paymentStatus,
    this.body,
    this.paymentId,
    this.creditedAmount,
    this.creditedAt,
    this.walletHistoryId,
    this.failure,
    this.retryAfter,
  });

  final RechargeCreditStatus status;
  final int? httpStatus;
  final String? walletCreditStatus;
  final String? paymentStatus;
  final String? body;

  /// Razorpay payment ID the backend linked to the order, when reported.
  final String? paymentId;

  /// Rupees the backend credited for this order (only when CREDITED).
  final double? creditedAmount;
  final String? creditedAt;
  final String? walletHistoryId;

  /// No answer: `timeout` or `network`.
  final String? failure;

  /// From a 429 response's Retry-After header.
  final Duration? retryAfter;

  bool get paymentRefunded => paymentStatus?.toUpperCase() == 'REFUNDED';

  /// Razorpay has the money (authorized or captured) for this order.
  bool get paymentReceived {
    final payment = paymentStatus?.toUpperCase();
    return payment == 'AUTHORIZED' ||
        payment == 'CAPTURED' ||
        payment == 'PAID';
  }
}

/// How a pending recharge is shown to its owner on the wallet page.
enum PendingRechargeDisplay {
  /// Money may have been taken; the credit is being confirmed.
  confirming,

  /// Needs manual verification (rejected, LEGACY_REVIEW, mismatch).
  underReview,

  /// Unresolved for longer than the support window: offer support.
  needsSupport,
}

@immutable
class PendingRechargeView {
  const PendingRechargeView({
    required this.orderId,
    required this.amountRupees,
    required this.createdAt,
    required this.display,
    this.paymentId,
  });

  final String orderId;
  final String? paymentId;
  final double amountRupees;
  final DateTime createdAt;
  final PendingRechargeDisplay display;

  /// Reference shown to the customer and support: the payment ID when
  /// known, otherwise the order ID.
  String get reference =>
      (paymentId?.isNotEmpty ?? false) ? paymentId! : orderId;
}

/// Consistent user-facing recharge statuses.
enum RechargeUiStatus {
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

/// One local attempt as shown in the wallet transaction history.
@immutable
class RechargeHistoryItem {
  const RechargeHistoryItem({
    required this.record,
    required this.status,
    required this.busy,
    required this.needsSupport,
  });

  final PendingRazorpayVerification record;
  final RechargeUiStatus status;
  final bool busy;

  /// Unresolved for longer than the support window.
  final bool needsSupport;

  String get localId => record.localId;
  double get amountRupees => record.amountPaise / 100;

  /// Payment ID, else order ID, else the local attempt ID.
  String get reference => (record.paymentId?.isNotEmpty ?? false)
      ? record.paymentId!
      : record.hasOrder
          ? record.orderId
          : record.localId;

  /// A status check makes sense (there is an order to look up).
  bool get canCheckStatus =>
      record.hasOrder && status != RechargeUiStatus.successful;

  /// No order was ever created: the attempt can be dismissed safely.
  bool get canDismiss => !record.hasOrder && !record.isClosed;
}

class _VerifyAttempt {
  const _VerifyAttempt(this.outcome, this.response);

  final RazorpayVerificationOutcome outcome;
  final http.Response? response;
}

class RazorpayWalletVerificationService with WidgetsBindingObserver {
  RazorpayWalletVerificationService({
    PendingRazorpayVerificationStore? store,
    VerifyPaymentTransport? transport,
    RechargeStatusTransport? statusTransport,
    RechargeReconcileTransport? reconcileTransport,
    Future<int?> Function()? currentUserId,
    Future<bool> Function()? hasAuthToken,
    Future<Map<String, String>> Function()? diagnosticHeaders,
    this.requestTimeout = const Duration(seconds: 15),
    this.retryDelays = const [
      Duration(seconds: 2),
      Duration(seconds: 4),
    ],
    this.recoveryAttempts = 2,
    this.maxPendingAge = const Duration(days: 7),
    this.followUpDelays = const [
      Duration(seconds: 15),
      Duration(minutes: 1),
      Duration(minutes: 5),
      Duration(minutes: 15),
    ],
    this.manualCheckCooldown = const Duration(seconds: 10),
    Future<bool> Function()? isOnline,
    this.reconcileBackoff = const [
      Duration(minutes: 1),
      Duration(minutes: 5),
      Duration(minutes: 15),
      Duration(hours: 1),
      Duration(hours: 6),
    ],
    this.supportAfter = const Duration(hours: 24),
    DateTime Function()? clock,
  })  : _store = store ?? PendingRazorpayVerificationStore(),
        _transport = transport,
        _statusTransport = statusTransport,
        _reconcileTransport = reconcileTransport,
        _now = clock ?? DateTime.now,
        _isOnline = isOnline ?? _defaultIsOnline,
        _currentUserId = currentUserId ?? _defaultUserId,
        _hasAuthToken = hasAuthToken ?? _defaultHasToken,
        _diagnosticHeaders = diagnosticHeaders ?? _defaultDiagnosticHeaders {
    _store.onChanged = () => changes.value++;
  }

  static final RazorpayWalletVerificationService instance =
      RazorpayWalletVerificationService();

  /// Android and web use this recoverable Razorpay flow. iOS uses Apple
  /// In-App Purchase.
  static bool get isSupportedPlatform =>
      debugPlatformOverride ??
      (kIsWeb || defaultTargetPlatform == TargetPlatform.android);

  @visibleForTesting
  static bool? debugPlatformOverride;

  final PendingRazorpayVerificationStore _store;
  final VerifyPaymentTransport? _transport;
  final RechargeStatusTransport? _statusTransport;
  final RechargeReconcileTransport? _reconcileTransport;
  final DateTime Function() _now;
  final Future<int?> Function() _currentUserId;
  final Future<bool> Function() _hasAuthToken;
  final Duration requestTimeout;

  /// Waits between attempts; attempts = retryDelays.length + 1.
  final List<Duration> retryDelays;

  /// Attempts per recovery trigger (app start / resume), each bounded.
  final int recoveryAttempts;
  final Duration maxPendingAge;

  /// While the app is in the foreground, extra recovery runs scheduled
  /// after a payment is left pending (only once [startRecovery] is active).
  final List<Duration> followUpDelays;

  /// Minimum wait between automatic reconcile requests for one order
  /// (bounded: the last value repeats). A manual check ignores it.
  final List<Duration> reconcileBackoff;

  /// After this long unresolved, the customer is offered support.
  final Duration supportAfter;

  /// After a manual check that is still pending, the next manual check of
  /// the same attempt waits this long.
  final Duration manualCheckCooldown;

  final Future<bool> Function() _isOnline;

  /// Credited attempts stay in local history this long (the backend wallet
  /// history is the lasting record).
  static const closedCreditedRetention = Duration(days: 1);

  /// Failed / cancelled attempts stay in local history this long.
  static const closedHistoryRetention = Duration(days: 7);

  /// Attempts that never got an order are closed as "not started" after this.
  static const unstartedAttemptExpiry = Duration(hours: 24);

  /// Checkout expires after 15 minutes; an order still CREATED after this
  /// was abandoned.
  static const abandonedCheckoutAfter = Duration(minutes: 30);

  /// Attempts with an operation in progress (order creation, checkout,
  /// verification or a status check).
  final Set<String> _busy = {};
  final Map<String, Future<PaymentResult>> _checksInFlight = {};
  final Map<String, DateTime> _cooldownUntil = {};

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

  /// Device connectivity through the same bounded check used for status
  /// checks (unknown counts as online). Used only to word a message after a
  /// request already failed; it is never an extra request before an API call.
  Future<bool> isDeviceOnline() => _isOnline();

  bool isBusy(String localId) => _busy.contains(localId);

  void _setBusy(String localId, bool busy) {
    final changed = busy ? _busy.add(localId) : _busy.remove(localId);
    if (changed) changes.value++;
  }

  Future<void> _clearBusyForOrder(String orderId) async {
    final record = await _store.find(orderId);
    if (record != null) _setBusy(record.localId, false);
  }

  /// Records a confirmed credit on the attempt (kept in local history until
  /// the backend history shows it, then pruned).
  Future<void> _markCredited(
    String orderId,
    RechargeStatusSnapshot snapshot,
  ) async {
    _reconcileSchedule.remove(orderId);
    final record = await _store.find(orderId);
    if (record == null) return;
    _setBusy(record.localId, false);
    await _store.upsert(record.copyWith(
      state: PendingVerificationState.credited,
      lastOutcome: 'credited',
      creditedAmount: snapshot.creditedAmount,
      walletHistoryId: snapshot.walletHistoryId,
      lastCheckedAt: _now().toUtc(),
    ));
  }

  /// Incremented whenever the pending list changes.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  /// Set when the backend has no POST recharge-status (404/405): recovery
  /// then uses GET only, without asking again this session.
  bool _reconcileUnsupported = false;
  final Map<String, ({int attempts, DateTime next})> _reconcileSchedule = {};

  final Future<Map<String, String>> Function() _diagnosticHeaders;

  final Map<String, Future<RazorpayVerificationOutcome>> _inFlight = {};
  Future<int>? _recovery;
  bool _observing = false;
  VoidCallback? _onRecovered;
  StreamSubscription<List<ConnectivityResult>>? _connectivity;
  final List<Timer> _followUps = [];

  PendingRazorpayVerificationStore get store => _store;

  static Future<int?> _defaultUserId() async =>
      (await LocalSharePreferences.localSharePreferences.getUser())?.id;

  static Future<Map<String, String>> _defaultDiagnosticHeaders() =>
      ApiHelper().headersForDiagnostics();

  /// Request headers for the debug console only (sanitized when printed).
  Future<Map<String, String>> _headersForLog() async {
    if (!kDebugMode) return const {};
    try {
      return await _diagnosticHeaders();
    } catch (_) {
      return const {};
    }
  }

  static Future<bool> _defaultHasToken() async {
    final token =
        await LocalSharePreferences.localSharePreferences.getAuthToken();
    return token != null && token.trim().isNotEmpty;
  }

  Future<http.Response> _send(Map<String, dynamic> body) {
    final transport = _transport;
    if (transport != null) return transport(body);
    return ApiHelper()
        .postApiWithBody(ApiConstant.verifyWalletPayment, body)
        .then((response) => response as http.Response);
  }

  Future<http.Response> _sendStatus(String orderId) {
    final transport = _statusTransport;
    if (transport != null) return transport(orderId);
    return ApiHelper()
        .getApi(ApiConstant.walletRechargeStatus(orderId))
        .then((response) => response as http.Response);
  }

  Future<http.Response> _sendReconcile(String orderId) {
    final transport = _reconcileTransport;
    if (transport != null) return transport(orderId);
    return ApiHelper().postApiWithBody(
        ApiConstant.walletRechargeStatus(orderId),
        const {}).then((response) => response as http.Response);
  }

  /// Reads the backend's credit status for [orderId]. Never throws; any
  /// failure (including an older backend without the endpoint) is
  /// [RechargeCreditStatus.unknown].
  Future<RechargeCreditStatus> fetchRechargeStatus(String orderId) async =>
      (await fetchRechargeSnapshot(orderId)).status;

  /// [fetchRechargeStatus] with the raw `walletCreditStatus` /
  /// `paymentStatus` values. Never throws.
  Future<RechargeStatusSnapshot> fetchRechargeSnapshot(String orderId) =>
      _statusRequest(orderId, reconcile: false);

  /// POST recharge-status: asks the backend to reconcile [orderId] with
  /// Razorpay (and credit it if captured), then returns its state. Falls back
  /// to GET when the backend does not offer the POST. Never throws.
  Future<RechargeStatusSnapshot> reconcileOrder(String orderId) async {
    if (_reconcileUnsupported) return fetchRechargeSnapshot(orderId);
    final snapshot = await _statusRequest(orderId, reconcile: true);
    if (snapshot.httpStatus == 404 || snapshot.httpStatus == 405) {
      // 404 may also mean "order not found"; GET answers that definitively.
      final viaGet = await fetchRechargeSnapshot(orderId);
      if (snapshot.httpStatus == 405 || viaGet.httpStatus != 404) {
        _reconcileUnsupported = true;
        _log('RECONCILE_UNSUPPORTED http=${snapshot.httpStatus}; using GET');
      }
      return viaGet;
    }
    return snapshot;
  }

  Future<RechargeStatusSnapshot> _statusRequest(
    String orderId, {
    required bool reconcile,
  }) async {
    final url = ApiConstant.walletRechargeStatus(orderId);
    final method = reconcile ? 'POST' : 'GET';
    final apiName = reconcile ? 'Recharge reconcile' : 'Recharge status';
    final requestedAt = DateTime.now();
    final headers = await _headersForLog();
    final stopwatch = Stopwatch()..start();
    try {
      final response =
          await (reconcile ? _sendReconcile(orderId) : _sendStatus(orderId))
              .timeout(requestTimeout);
      final data = _dataOf(response.body);
      var status = classifyRechargeStatus(response.statusCode, response.body);
      final reportedOrder = data?['orderId']?.toString();
      if (reportedOrder != null &&
          reportedOrder.isNotEmpty &&
          reportedOrder != orderId) {
        // Never accept a status that belongs to another order.
        _log('STATUS_ORDER_MISMATCH order=${maskRazorpayId(orderId)} '
            'reported=${maskRazorpayId(reportedOrder)}');
        status = RechargeCreditStatus.unknown;
      }
      final snapshot = RechargeStatusSnapshot(
        status,
        httpStatus: response.statusCode,
        walletCreditStatus: data?['walletCreditStatus']?.toString(),
        paymentStatus: data?['paymentStatus']?.toString(),
        body: response.body,
        paymentId: data?['paymentId']?.toString(),
        creditedAmount: _asDouble(data?['creditedAmount']),
        creditedAt: data?['creditedAt']?.toString(),
        walletHistoryId: data?['walletHistoryId']?.toString(),
        retryAfter: response.statusCode == 429
            ? Duration(
                seconds:
                    int.tryParse(response.headers['retry-after'] ?? '') ?? 30)
            : null,
      );
      WalletApiDebugLog.exchange(
        apiName: apiName,
        method: method,
        url: url,
        requestedAt: requestedAt,
        requestHeaders: headers,
        response: response,
        elapsed: stopwatch.elapsed,
        orderId: orderId,
        paymentId: snapshot.paymentId,
        walletCreditStatus: snapshot.walletCreditStatus ?? status.name,
      );
      _log('${reconcile ? 'RECONCILE' : 'STATUS'} '
          'order=${maskRazorpayId(orderId)} '
          'result=${status.name} http=${response.statusCode}');
      return snapshot;
    } catch (error) {
      WalletApiDebugLog.exchange(
        apiName: apiName,
        method: method,
        url: url,
        requestedAt: requestedAt,
        requestHeaders: headers,
        elapsed: stopwatch.elapsed,
        orderId: orderId,
        exception: error,
      );
      _log('${reconcile ? 'RECONCILE' : 'STATUS'} '
          'order=${maskRazorpayId(orderId)} '
          'result=unknown error=${error.runtimeType}');
      return RechargeStatusSnapshot(
        RechargeCreditStatus.unknown,
        failure: error is TimeoutException ? 'timeout' : 'network',
      );
    }
  }

  static double? _asDouble(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }

  /// CREDITED for this order and, when both sides know it, this payment.
  static bool _creditedFor(
    RechargeStatusSnapshot snapshot,
    String? paymentId,
  ) {
    if (snapshot.status != RechargeCreditStatus.credited) return false;
    final reported = snapshot.paymentId;
    if (paymentId == null ||
        paymentId.isEmpty ||
        reported == null ||
        reported.isEmpty) {
      return true;
    }
    return reported == paymentId;
  }

  static Map<String, dynamic>? _dataOf(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic> &&
          decoded['data'] is Map<String, dynamic>) {
        return decoded['data'] as Map<String, dynamic>;
      }
    } catch (_) {}
    return null;
  }

  @visibleForTesting
  static RechargeCreditStatus classifyRechargeStatus(
    int statusCode,
    String body,
  ) {
    if (statusCode < 200 || statusCode >= 300) {
      return RechargeCreditStatus.unknown;
    }
    Map<String, dynamic>? data;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic> &&
          decoded['data'] is Map<String, dynamic>) {
        data = decoded['data'] as Map<String, dynamic>;
      }
    } catch (_) {}
    if (data == null) return RechargeCreditStatus.unknown;
    final credit = data['walletCreditStatus']?.toString().toUpperCase();
    final payment = data['paymentStatus']?.toString().toUpperCase();
    if (credit == 'CREDITED') return RechargeCreditStatus.credited;
    if (credit == 'LEGACY_REVIEW' || payment == 'LEGACY_REVIEW') {
      return RechargeCreditStatus.legacyReview;
    }
    if (payment == 'FAILED' ||
        payment == 'CANCELLED' ||
        payment == 'REFUNDED') {
      return RechargeCreditStatus.failed;
    }
    return RechargeCreditStatus.pending;
  }

  /// User-facing status of one attempt (single mapping for the whole app).
  RechargeUiStatus uiStatusOf(PendingRazorpayVerification record) {
    final busy = _busy.contains(record.localId);
    switch (record.state) {
      case PendingVerificationState.initiated:
        return busy
            ? RechargeUiStatus.processing
            : RechargeUiStatus.interrupted;
      case PendingVerificationState.awaitingCallback:
        if (record.lastOutcome == paymentReceivedAwaitingCredit) {
          return RechargeUiStatus.confirmationPending;
        }
        if (record.lastOutcome == checkoutClosedOutcome) {
          // Checkout closed: unknown until the backend answers.
          return busy
              ? RechargeUiStatus.processing
              : RechargeUiStatus.confirmationPending;
        }
        return busy ? RechargeUiStatus.pending : RechargeUiStatus.interrupted;
      case PendingVerificationState.pending:
        return busy
            ? RechargeUiStatus.processing
            : RechargeUiStatus.confirmationPending;
      case PendingVerificationState.rejected:
      case PendingVerificationState.needsReconciliation:
        return RechargeUiStatus.underReview;
      case PendingVerificationState.failed:
        return RechargeUiStatus.unsuccessful;
      case PendingVerificationState.cancelled:
        return RechargeUiStatus.cancelled;
      case PendingVerificationState.credited:
        return RechargeUiStatus.successful;
      case PendingVerificationState.refunded:
        return RechargeUiStatus.refunded;
    }
  }

  /// The signed-in user's local recharge attempts, newest first, for the
  /// wallet transaction history. Never includes another user's attempts.
  Future<List<RechargeHistoryItem>> historyFor(int userId) async {
    if (!isSupportedPlatform) return const [];
    final now = _now().toUtc();
    final items = [
      for (final record in await _store.loadAll())
        if (record.userId == userId)
          RechargeHistoryItem(
            record: record,
            status: uiStatusOf(record),
            busy: _busy.contains(record.localId),
            needsSupport: !record.isClosed &&
                now.difference(record.createdAt) > supportAfter,
          ),
    ]..sort((a, b) => b.record.createdAt.compareTo(a.record.createdAt));
    return items;
  }

  /// Proceed to Pay: records the attempt immediately, before the order is
  /// requested, so it is visible (and recoverable) even if the network or
  /// the app fails next. [attemptRef] is sent as create-order's
  /// idempotencyKey.
  Future<PendingRazorpayVerification> beginAttempt({
    required int userId,
    required int amountPaise,
    required int plan,
  }) async {
    final now = _now().toUtc();
    final random = Random.secure();
    final suffix = List.generate(
        8, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final localId = 'rcg_${now.millisecondsSinceEpoch}_$suffix';
    final record = PendingRazorpayVerification(
      localId: localId,
      orderId: '',
      amountPaise: amountPaise,
      userId: userId,
      plan: plan,
      createdAt: now,
      state: PendingVerificationState.initiated,
      attemptRef: localId,
      lastOutcome: 'initiated',
    );
    if (isSupportedPlatform) await _store.upsert(record);
    _setBusy(localId, true);
    _log('ATTEMPT_CREATED local=$localId amountPaise=$amountPaise');
    return record;
  }

  /// Order creation for [localId] failed. [ambiguous] (timeout, network,
  /// 5xx) keeps it as Interrupted: the order may or may not exist, but no
  /// checkout was opened, so no money can have been taken.
  Future<void> markOrderFailed(
    String localId, {
    required bool ambiguous,
    String? reason,
  }) async {
    _setBusy(localId, false);
    final record = await _store.findLocal(localId);
    if (record == null || record.hasOrder) return;
    await _store.upsert(record.copyWith(
      state: ambiguous
          ? PendingVerificationState.initiated
          : PendingVerificationState.failed,
      lastOutcome:
          ambiguous ? orderInterruptedOutcome : (reason ?? 'order_failed'),
    ));
    _log('ORDER_FAILED local=$localId ambiguous=$ambiguous');
  }

  /// The user cancelled an attempt that never reached checkout, or
  /// dismissed an interrupted attempt that has no order (nothing was paid).
  Future<void> cancelAttempt(String localId,
      {String reason = 'cancelled'}) async {
    _setBusy(localId, false);
    final record = await _store.findLocal(localId);
    if (record == null ||
        record.hasOrder &&
            !record.isClosed &&
            record.state != PendingVerificationState.awaitingCallback) {
      return; // has a payment or is being verified: never cancel locally
    }
    if (record.isClosed) return;
    await _store.upsert(record.copyWith(
      state: PendingVerificationState.cancelled,
      lastOutcome: reason,
    ));
  }

  /// Removes an attempt that never started (for example blocked because an
  /// earlier payment is still being confirmed). Only records without an
  /// order are ever removed this way.
  Future<void> discardUnstartedAttempt(String localId) async {
    _setBusy(localId, false);
    final record = await _store.findLocal(localId);
    if (record != null && !record.hasOrder) await _store.remove(localId);
  }

  /// Records the order before Razorpay checkout opens, on the attempt's own
  /// record ([localId]) when given, so the same transaction is used for the
  /// whole lifecycle.
  Future<void> recordCheckoutOpened({
    required String orderId,
    required int amountPaise,
    required int userId,
    required int plan,
    String? localId,
    String currency = 'INR',
  }) async {
    if (!isSupportedPlatform || orderId.isEmpty) return;
    final attempt = localId == null ? null : await _store.findLocal(localId);
    if (attempt != null) {
      await _store.upsert(attempt.copyWith(
        orderId: orderId,
        amountPaise: amountPaise,
        currency: currency,
        state: PendingVerificationState.awaitingCallback,
        lastOutcome: 'order_created',
      ));
    } else {
      final existing = await _store.find(orderId);
      if (existing != null) return;
      await _store.upsert(PendingRazorpayVerification(
        orderId: orderId,
        amountPaise: amountPaise,
        userId: userId,
        plan: plan,
        createdAt: DateTime.now().toUtc(),
        state: PendingVerificationState.awaitingCallback,
        currency: currency,
      ));
    }
    _log('CHECKOUT_OPENED order=${maskRazorpayId(orderId)} '
        'amountPaise=$amountPaise');
  }

  /// Razorpay reported cancellation or an error for the order. This is NOT
  /// a financial outcome (the customer may have paid and closed Checkout
  /// before verification), so the attempt stays open as Processing; only
  /// [resolveClosedCheckout], recovery or a status check decides it from the
  /// backend. Records past Checkout (payment persisted, credited, closed) are
  /// never touched, so a late callback cannot overwrite them.
  Future<void> recordCheckoutClosed(
    String? orderId, {
    String? reason,
    bool cancelled = false,
  }) async {
    if (!isSupportedPlatform || orderId == null || orderId.isEmpty) return;
    final existing = await _store.find(orderId);
    if (existing?.state == PendingVerificationState.awaitingCallback &&
        existing!.lastOutcome != paymentReceivedAwaitingCredit) {
      await _store.upsert(existing.copyWith(lastOutcome: checkoutClosedOutcome));
    }
    _log('CHECKOUT_CLOSED order=${maskRazorpayId(orderId)} '
        'sdk=${reason ?? (cancelled ? 'cancelled' : 'failed')} state=processing');
  }

  /// Decides a Checkout that Razorpay reported as cancelled/failed from the
  /// backend's answer for the original order (GET recharge-status, then the
  /// POST reconciliation when Razorpay has the money):
  /// - CREDITED → success (credited amount from the backend);
  /// - payment authorized/captured → Processing (reconciled automatically);
  /// - backend CANCELLED / FAILED / REFUNDED without a payment → that
  ///   terminal status;
  /// - unpaid, pending, unknown or no answer → stays Processing. An unpaid
  ///   order right after Checkout closed is not proof that no payment can
  ///   still arrive; recovery closes it with the existing rules
  ///   ([abandonedCheckoutAfter]).
  /// Never creates an order, never opens Checkout, never credits locally.
  Future<PaymentResult> resolveClosedCheckout(
    String orderId, {
    bool cancelled = false,
  }) async {
    final record =
        isSupportedPlatform && orderId.isNotEmpty ? await _store.find(orderId) : null;
    if (record == null) {
      // Nothing recoverable was recorded: report the SDK outcome as before.
      return PaymentResult(
        success: false,
        cancelled: cancelled,
        message: cancelled
            ? PaymentResult.defaultCancelledMessage
            : appL10n().sysPaymentCancelledOrFailed,
        orderId: orderId.isEmpty ? null : orderId,
        gateway: PaymentGatewayType.razorpay,
      );
    }
    _setBusy(record.localId, true);
    try {
      var snapshot = await fetchRechargeSnapshot(orderId);
      var current = await _store.find(orderId) ?? record;
      if (current.state != PendingVerificationState.awaitingCallback) {
        // A success callback, webhook recovery or a check already moved it
        // on: that newer, backend-backed state wins.
        return _resultForRecord(current);
      }
      if (!_creditedFor(snapshot, current.paymentId) &&
          snapshot.paymentReceived) {
        snapshot = await reconcileOrder(orderId);
        current = await _store.find(orderId) ?? current;
        if (current.state != PendingVerificationState.awaitingCallback) {
          return _resultForRecord(current);
        }
      }
      final now = _now().toUtc();
      final answered = snapshot.failure == null && snapshot.httpStatus != null;
      _log('CLOSED_CHECKOUT_STATUS order=${maskRazorpayId(orderId)} '
          'http=${snapshot.httpStatus ?? '-'} '
          'payment=${snapshot.paymentStatus ?? '-'} '
          'credit=${snapshot.walletCreditStatus ?? '-'}');
      if (_creditedFor(snapshot, current.paymentId)) {
        await _markCredited(orderId, snapshot);
        return _resultForRecord(await _store.find(orderId) ?? current);
      }
      if (snapshot.paymentReceived) {
        await _store.upsert(current.copyWith(
          lastOutcome: paymentReceivedAwaitingCredit,
          lastCheckedAt: now,
        ));
        _scheduleFollowUps();
        return _pendingResult(orderId, snapshot.paymentId ?? current.paymentId,
            localId: current.localId);
      }
      final payment = snapshot.paymentStatus?.toUpperCase();
      if (snapshot.status == RechargeCreditStatus.failed) {
        // The backend itself reports the order's final, unpaid outcome.
        final state = payment == 'REFUNDED'
            ? PendingVerificationState.refunded
            : payment == 'CANCELLED'
                ? PendingVerificationState.cancelled
                : PendingVerificationState.failed;
        await _store.upsert(current.copyWith(
          state: state,
          lastOutcome: 'status_${(payment ?? 'failed').toLowerCase()}',
          lastCheckedAt: now,
        ));
        return state == PendingVerificationState.cancelled
            ? PaymentResult(
                success: false,
                cancelled: true,
                message: PaymentResult.defaultCancelledMessage,
                orderId: orderId,
                localId: current.localId,
                gateway: PaymentGatewayType.razorpay,
              )
            : PaymentResult(
                success: false,
                message: appL10n().sysPaymentCancelledOrFailed,
                orderId: orderId,
                localId: current.localId,
                gateway: PaymentGatewayType.razorpay,
              );
      }
      // Unpaid / pending / unknown / no answer: keep it Processing.
      await _store.upsert(current.copyWith(
        lastOutcome: checkoutClosedOutcome,
        lastCheckedAt: answered ? now : current.lastCheckedAt,
      ));
      _scheduleFollowUps();
      return _pendingResult(orderId, current.paymentId,
          localId: current.localId,
          notice: snapshot.failure == 'timeout' ? 'timeout' : null);
    } finally {
      _setBusy(record.localId, false);
    }
  }

  /// Handles the Razorpay success callback: persists the payment, then
  /// verifies it with bounded retries. Never reports success without an
  /// authoritative backend confirmation.
  Future<PaymentResult> verifyCheckoutSuccess({
    required String? callbackOrderId,
    required String? paymentId,
    required String? signature,
    required String expectedOrderId,
    required int amountPaise,
    required int userId,
    required int plan,
  }) async {
    try {
      return await _verifyCheckoutSuccess(
        callbackOrderId: callbackOrderId,
        paymentId: paymentId,
        signature: signature,
        expectedOrderId: expectedOrderId,
        amountPaise: amountPaise,
        userId: userId,
        plan: plan,
      );
    } finally {
      await _clearBusyForOrder(expectedOrderId);
      if (callbackOrderId != null && callbackOrderId != expectedOrderId) {
        await _clearBusyForOrder(callbackOrderId);
      }
    }
  }

  Future<PaymentResult> _verifyCheckoutSuccess({
    required String? callbackOrderId,
    required String? paymentId,
    required String? signature,
    required String expectedOrderId,
    required int amountPaise,
    required int userId,
    required int plan,
  }) async {
    _log('CALLBACK_SUCCESS order=${maskRazorpayId(callbackOrderId)} '
        'payment=${maskRazorpayId(paymentId)}');
    final reference = paymentId ?? callbackOrderId ?? expectedOrderId;

    if (paymentId == null ||
        paymentId.isEmpty ||
        signature == null ||
        signature.isEmpty ||
        callbackOrderId == null ||
        callbackOrderId.isEmpty ||
        callbackOrderId != expectedOrderId ||
        amountPaise <= 0) {
      // Charged (a payment ID exists) but it cannot be safely verified
      // against the order that was opened: keep it for reconciliation.
      _log(
          'CALLBACK_INCOMPLETE_OR_MISMATCH order=${maskRazorpayId(callbackOrderId)} '
          'expected=${maskRazorpayId(expectedOrderId)} '
          'hasPayment=${paymentId?.isNotEmpty == true} '
          'hasSignature=${signature?.isNotEmpty == true}');
      if (paymentId != null && paymentId.isNotEmpty) {
        final opened = await _store.find(expectedOrderId);
        await _store.upsert(PendingRazorpayVerification(
          localId: opened?.localId,
          orderId: callbackOrderId?.isNotEmpty == true
              ? callbackOrderId!
              : expectedOrderId,
          paymentId: paymentId,
          signature: signature,
          amountPaise: amountPaise,
          userId: userId,
          plan: plan,
          createdAt: DateTime.now().toUtc(),
          state: PendingVerificationState.needsReconciliation,
          lastOutcome: 'callback_mismatch',
        ));
        return _needsSupportResult(reference, callbackOrderId, paymentId);
      }
      return PaymentResult(
        success: false,
        message: appL10n().sysPaymentVerificationDataIncomplete,
        gateway: PaymentGatewayType.razorpay,
      );
    }

    final previous = await _store.find(callbackOrderId);
    final record = PendingRazorpayVerification(
      localId: previous?.localId,
      attemptRef: previous?.attemptRef,
      currency: previous?.currency ?? 'INR',
      orderId: callbackOrderId,
      paymentId: paymentId,
      signature: signature,
      amountPaise: amountPaise,
      userId: userId,
      plan: plan,
      createdAt: previous?.createdAt ?? DateTime.now().toUtc(),
      state: PendingVerificationState.pending,
      attempts: previous?.paymentId == paymentId ? previous!.attempts : 0,
    );
    await _store.upsert(record);
    _log('PAYMENT_PERSISTED order=${maskRazorpayId(callbackOrderId)} '
        'payment=${maskRazorpayId(paymentId)} amountPaise=$amountPaise');

    final outcome = await _verifyOnce(record, retryDelays);
    if (outcome.isRetryable && outcome.message != _verifiedNotCredited) {
      final snapshot = await fetchRechargeSnapshot(callbackOrderId);
      if (_creditedFor(snapshot, paymentId)) {
        // The verify response was lost or capture was pending, but the
        // backend (callback, webhook or reconciliation) has credited it.
        await _markCredited(callbackOrderId, snapshot);
        _log('FINAL credited_by_status '
            'order=${maskRazorpayId(callbackOrderId)}');
        return _resultFor(
          RazorpayVerificationOutcome(
            RazorpayVerificationStatus.verified,
            creditedAmount: snapshot.creditedAmount,
          ),
          callbackOrderId,
          paymentId,
        );
      }
    }
    if (outcome.isRetryable ||
        outcome.status == RazorpayVerificationStatus.unauthenticated) {
      _scheduleFollowUps();
    }
    return _resultFor(outcome, callbackOrderId, paymentId);
  }

  /// The signed-in user's payment that Razorpay has taken but the backend
  /// has not credited yet, after one recovery pass. A new recharge must not
  /// be started while this is non-null, or the user would pay twice.
  /// Records that need support (rejected / reconciliation) do not block.
  Future<PendingRazorpayVerification?> unresolvedPaymentFor(int userId) async {
    if (!isSupportedPlatform) return null;
    try {
      await _recoverAndNotify().timeout(const Duration(seconds: 20));
    } catch (_) {}
    for (final record in await _store.loadAll()) {
      if (record.userId != userId) continue;
      final moneyTaken = record.state == PendingVerificationState.pending ||
          (record.state == PendingVerificationState.awaitingCallback &&
              record.lastOutcome == paymentReceivedAwaitingCredit);
      if (moneyTaken) {
        _log('UNRESOLVED_PAYMENT order=${maskRazorpayId(record.orderId)} '
            'state=${record.state.name}; new recharge blocked');
        return record;
      }
    }
    return null;
  }

  /// The signed-in user's unresolved recharges, oldest first. Checkouts
  /// opened without any sign of a payment are not listed.
  Future<List<PendingRechargeView>> pendingFor(int userId) async {
    if (!isSupportedPlatform) return const [];
    final now = DateTime.now().toUtc();
    final views = <PendingRechargeView>[];
    for (final record in await _store.loadAll()) {
      if (record.userId != userId) continue;
      final moneyMayBeTaken =
          record.state != PendingVerificationState.awaitingCallback ||
              record.lastOutcome == paymentReceivedAwaitingCredit;
      if (!moneyMayBeTaken) continue;
      final review = record.state == PendingVerificationState.rejected ||
          record.state == PendingVerificationState.needsReconciliation;
      views.add(PendingRechargeView(
        orderId: record.orderId,
        paymentId: record.paymentId,
        amountRupees: record.amountPaise / 100,
        createdAt: record.createdAt,
        display: now.difference(record.createdAt) > supportAfter
            ? PendingRechargeDisplay.needsSupport
            : review
                ? PendingRechargeDisplay.underReview
                : PendingRechargeDisplay.confirming,
      ));
    }
    views.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return views;
  }

  /// "Check Payment Status" for one attempt, by its local ID or Razorpay
  /// order ID. Never creates an order or a payment. Concurrent calls for the
  /// same attempt share one check; a still-pending attempt has a short
  /// cooldown. Success only on a confirmed CREDITED for this order.
  Future<PaymentResult> checkRechargeStatus(String id) {
    final running = _checksInFlight[id];
    if (running != null) return running;
    // Block body: returning the removed future from whenComplete would make
    // this check wait for itself.
    final run = _checkOnce(id).whenComplete(() {
      _checksInFlight.remove(id);
    });
    _checksInFlight[id] = run;
    return run;
  }

  Future<PaymentResult> _checkOnce(String id) async {
    final userId = await _currentUserId();
    final record = await _store.findLocal(id) ?? await _store.find(id);
    final orderId = record?.orderId ?? (id.startsWith('rcg_') ? '' : id);
    final localId = record?.localId;
    if (userId == null ||
        !await _hasAuthToken() ||
        (record != null && record.userId != userId)) {
      return _pendingResult(orderId, record?.paymentId, localId: localId);
    }
    if (orderId.isEmpty) {
      // No order was created: nothing to look up, nothing was paid. Never
      // reported as Interrupted (that would repeat the same pop-up forever).
      _log('STATUS_CHECK_SKIPPED local=${localId ?? '-'} reason=no_order_id');
      return PaymentResult(
        success: false,
        notice: 'not_started',
        message: appL10n().payStatusNotStartedMessage,
        localId: localId,
        gateway: PaymentGatewayType.razorpay,
      );
    }
    final until = _cooldownUntil[orderId];
    if (until != null && _now().isBefore(until) && record != null) {
      return _resultForRecord(record, notice: 'cooldown');
    }
    if (!await _isOnline()) {
      return PaymentResult(
        success: false,
        pendingVerification: true,
        notice: 'no_internet',
        message: appL10n().payStatusNoInternetMessage,
        orderId: orderId,
        paymentId: record?.paymentId,
        localId: localId,
        gateway: PaymentGatewayType.razorpay,
      );
    }
    if (localId != null) _setBusy(localId, true);
    try {
      _log('MANUAL_CHECK order=${maskRazorpayId(orderId)}');
      if (record != null && record.canVerify) {
        final outcome = await _verifyOnce(record, const []);
        if (outcome.status == RazorpayVerificationStatus.verified) {
          _onRecovered?.call();
          return await _guardAccount(
              userId, _resultFor(outcome, orderId, record.paymentId!));
        }
      }

      final paymentId = record?.paymentId;
      var snapshot = await fetchRechargeSnapshot(orderId);
      if (!_creditedFor(snapshot, paymentId) && snapshot.failure == null) {
        snapshot = await reconcileOrder(orderId);
      }
      final now = _now().toUtc();
      var current = (localId == null ? null : await _store.findLocal(localId));
      if (current != null) {
        await _store.upsert(current = current.copyWith(lastCheckedAt: now));
      }
      if (snapshot.retryAfter != null) {
        _cooldownUntil[orderId] = _now().add(snapshot.retryAfter!);
      }

      if (_creditedFor(snapshot, paymentId)) {
        await _markCredited(orderId, snapshot);
        _cooldownUntil.remove(orderId);
        _onRecovered?.call();
        return await _guardAccount(
          userId,
          PaymentResult(
            success: true,
            message: appL10n().walletRechargedSuccessfully,
            orderId: orderId,
            paymentId: paymentId ?? snapshot.paymentId,
            localId: localId,
            gateway: PaymentGatewayType.razorpay,
            creditedAmount: snapshot.creditedAmount,
          ),
        );
      }
      if (snapshot.failure != null) {
        // Timeout or connection failure: keep everything, say so.
        return await _guardAccount(
          userId,
          PaymentResult(
            success: false,
            pendingVerification: true,
            notice: snapshot.failure == 'timeout' ? 'timeout' : 'no_internet',
            message: snapshot.failure == 'timeout'
                ? appL10n().payStatusTimeoutMessage
                : appL10n().payStatusNoInternetMessage,
            orderId: orderId,
            paymentId: paymentId,
            localId: localId,
            gateway: PaymentGatewayType.razorpay,
          ),
        );
      }
      if (snapshot.paymentRefunded && current != null) {
        await _store.upsert(current = current.copyWith(
          state: PendingVerificationState.refunded,
          lastOutcome: 'refunded',
        ));
      } else if (snapshot.status == RechargeCreditStatus.legacyReview &&
          current != null) {
        await _store.upsert(current = current.copyWith(
          state: PendingVerificationState.needsReconciliation,
          lastOutcome: 'legacy_review',
        ));
      } else if (snapshot.status == RechargeCreditStatus.failed &&
          !snapshot.paymentReceived &&
          current != null &&
          (current.state == PendingVerificationState.awaitingCallback ||
              current.isClosed)) {
        // The backend reports no payment for this order.
        await _store.upsert(current = current.copyWith(
          state: current.state == PendingVerificationState.cancelled
              ? PendingVerificationState.cancelled
              : PendingVerificationState.failed,
          lastOutcome: 'status_failed',
        ));
      } else if (snapshot.paymentReceived &&
          current != null &&
          (current.state == PendingVerificationState.awaitingCallback ||
              current.state == PendingVerificationState.failed ||
              current.state == PendingVerificationState.cancelled)) {
        // Razorpay has the money but the wallet is not credited yet.
        await _store.upsert(current = current.copyWith(
          state: PendingVerificationState.awaitingCallback,
          lastOutcome: paymentReceivedAwaitingCredit,
        ));
      }
      if (current == null) {
        return await _guardAccount(
            userId,
            snapshot.status == RechargeCreditStatus.failed
                ? PaymentResult(
                    success: false,
                    message: appL10n().sysPaymentCancelledOrFailed,
                    orderId: orderId,
                    gateway: PaymentGatewayType.razorpay,
                  )
                : _pendingResult(orderId, paymentId));
      }
      if (!current.isClosed) {
        _cooldownUntil[orderId] ??= _now().add(manualCheckCooldown);
        _scheduleFollowUps();
      }
      return await _guardAccount(userId, _resultForRecord(current));
    } finally {
      if (localId != null) _setBusy(localId, false);
    }
  }

  /// A check that finished after the user signed out or switched accounts
  /// is not shown to the new account.
  Future<PaymentResult> _guardAccount(int userId, PaymentResult result) async {
    if (await _currentUserId() == userId) return result;
    return PaymentResult(
      success: false,
      notice: 'account_changed',
      message: '',
      gateway: PaymentGatewayType.razorpay,
    );
  }

  /// The current result of an attempt from its stored state.
  PaymentResult _resultForRecord(
    PendingRazorpayVerification record, {
    String? notice,
  }) {
    final status = uiStatusOf(record);
    final reference = record.paymentId ?? record.orderId;
    switch (status) {
      case RechargeUiStatus.successful:
        return PaymentResult(
          success: true,
          message: appL10n().walletRechargedSuccessfully,
          orderId: record.orderId,
          paymentId: record.paymentId,
          localId: record.localId,
          creditedAmount: record.creditedAmount,
          notice: notice,
          gateway: PaymentGatewayType.razorpay,
        );
      case RechargeUiStatus.underReview:
        return PaymentResult(
          success: false,
          pendingVerification: true,
          underReview: true,
          message: appL10n().walletPaymentNeedsSupport(reference),
          orderId: record.orderId,
          paymentId: record.paymentId,
          localId: record.localId,
          notice: notice,
          gateway: PaymentGatewayType.razorpay,
        );
      case RechargeUiStatus.unsuccessful:
      case RechargeUiStatus.refunded:
        return PaymentResult(
          success: false,
          message: appL10n().sysPaymentCancelledOrFailed,
          orderId: record.orderId,
          paymentId: record.paymentId,
          localId: record.localId,
          notice: notice,
          gateway: PaymentGatewayType.razorpay,
        );
      case RechargeUiStatus.cancelled:
        return PaymentResult(
          success: false,
          cancelled: true,
          message: PaymentResult.defaultCancelledMessage,
          orderId: record.orderId,
          localId: record.localId,
          notice: notice,
          gateway: PaymentGatewayType.razorpay,
        );
      case RechargeUiStatus.interrupted:
        if (!record.hasOrder) {
          // Checkout never opened for this attempt: nothing was paid.
          return PaymentResult(
            success: false,
            notice: 'not_started',
            message: appL10n().payStatusNotStartedMessage,
            localId: record.localId,
            gateway: PaymentGatewayType.razorpay,
          );
        }
        if (record.state == PendingVerificationState.awaitingCallback) {
          return PaymentResult(
            success: false,
            interrupted: true,
            message: appL10n().payStatusInterruptedMessage,
            orderId: record.hasOrder ? record.orderId : null,
            localId: record.localId,
            notice: notice,
            gateway: PaymentGatewayType.razorpay,
          );
        }
        return _pendingResult(record.orderId, record.paymentId,
            localId: record.localId, notice: notice);
      case RechargeUiStatus.pending:
      case RechargeUiStatus.processing:
      case RechargeUiStatus.confirmationPending:
        return _pendingResult(record.orderId, record.paymentId,
            localId: record.localId, notice: notice);
    }
  }

  PaymentResult _pendingResult(
    String orderId,
    String? paymentId, {
    String? localId,
    String? notice,
  }) =>
      PaymentResult(
        success: false,
        pendingVerification: true,
        message: appL10n().walletPaymentVerificationPending,
        orderId: orderId.isEmpty ? null : orderId,
        paymentId: paymentId,
        localId: localId,
        notice: notice,
        gateway: PaymentGatewayType.razorpay,
      );

  /// Verifies stored pending payments of the signed-in user. Safe to call
  /// from several lifecycle callbacks: runs once at a time and never
  /// processes the same order concurrently. Returns how many were verified.
  Future<int> recoverPending() {
    if (!isSupportedPlatform) return Future.value(0);
    return _recovery ??= _recover().whenComplete(() => _recovery = null);
  }

  Future<int> _recover() async {
    final userId = await _currentUserId();
    if (userId == null || !await _hasAuthToken()) {
      return 0; // keep records until the right account is signed in
    }
    final now = DateTime.now().toUtc();
    var verified = 0;
    for (final loaded in await _store.loadAll()) {
      var record = loaded;
      final age = now.difference(record.createdAt);
      if (record.userId != userId) continue; // only the signed-in owner
      if (_busy.contains(record.localId)) continue; // in progress on screen

      // Local history housekeeping.
      if (record.isClosed) {
        final keepFor = record.state == PendingVerificationState.credited
            ? closedCreditedRetention
            : closedHistoryRetention;
        if (now.difference(record.updatedAt) > keepFor) {
          await _store.remove(record.localId);
          continue;
        }
        // A failed/cancelled order is checked once more in case the backend
        // still captured it (late capture). Never verified or reordered.
        if (record.hasOrder &&
            record.lastCheckedAt == null &&
            record.state != PendingVerificationState.credited &&
            record.state != PendingVerificationState.refunded) {
          final snapshot = await fetchRechargeSnapshot(record.orderId);
          if (_creditedFor(snapshot, record.paymentId)) {
            await _markCredited(record.orderId, snapshot);
            verified++;
          } else if (snapshot.paymentReceived) {
            await _store.upsert(record.copyWith(
              state: PendingVerificationState.awaitingCallback,
              lastOutcome: paymentReceivedAwaitingCredit,
              lastCheckedAt: now,
            ));
          } else {
            await _store.upsert(record.copyWith(lastCheckedAt: now));
          }
        }
        continue;
      }
      if (!record.hasOrder) {
        // Order never created (or its creation was interrupted): no
        // checkout opened, so nothing can have been paid. There is no
        // backend lookup by attempt reference; close it after a day.
        if (age > unstartedAttemptExpiry) {
          await _store.upsert(record.copyWith(
            state: PendingVerificationState.cancelled,
            lastOutcome: 'not_started',
          ));
        }
        continue;
      }
      if (record.state == PendingVerificationState.awaitingCallback &&
          age > maxPendingAge) {
        // Checkout opened long ago without any sign of payment.
        await _store.upsert(record.copyWith(
          state: PendingVerificationState.cancelled,
          lastOutcome: 'abandoned',
        ));
        continue;
      }
      // A callback verification for this order is already running.
      if (_inFlight.containsKey(record.orderId)) continue;

      if (age <= maxPendingAge) {
        // The backend may already have credited it (webhook, scheduled
        // reconciliation, or a verify response the app never received).
        // This also settles orders whose SDK callback never arrived.
        var snapshot = await fetchRechargeSnapshot(record.orderId);
        record = (await _store.findLocal(record.localId)) ?? record;
        await _store.upsert(record = record.copyWith(lastCheckedAt: now));
        if (record.state == PendingVerificationState.awaitingCallback &&
            !snapshot.paymentReceived &&
            snapshot.status == RechargeCreditStatus.failed) {
          await _store.upsert(record.copyWith(
            state: PendingVerificationState.failed,
            lastOutcome: 'status_failed',
          ));
          continue;
        }
        if (record.state == PendingVerificationState.awaitingCallback &&
            !snapshot.paymentReceived &&
            (snapshot.paymentStatus?.toUpperCase() == 'CREATED') &&
            age > abandonedCheckoutAfter) {
          await _store.upsert(record.copyWith(
            state: PendingVerificationState.cancelled,
            lastOutcome: 'abandoned',
          ));
          continue;
        }
        if (!_creditedFor(snapshot, record.paymentId) &&
            _shouldReconcile(record, snapshot)) {
          snapshot = await _reconcileWithBackoff(record.orderId);
        }
        final status = _creditedFor(snapshot, record.paymentId)
            ? RechargeCreditStatus.credited
            : snapshot.status == RechargeCreditStatus.credited
                ? RechargeCreditStatus.unknown // credited to another payment
                : snapshot.status;
        if (status == RechargeCreditStatus.credited) {
          await _markCredited(record.orderId, snapshot);
          _log(
              'FINAL credited_by_status order=${maskRazorpayId(record.orderId)}');
          verified++;
          continue;
        }
        if (status == RechargeCreditStatus.legacyReview &&
            record.state != PendingVerificationState.needsReconciliation) {
          await _store.upsert(record.copyWith(
            state: PendingVerificationState.needsReconciliation,
            lastOutcome: 'legacy_review',
          ));
          continue;
        }
        if (record.state == PendingVerificationState.awaitingCallback &&
            snapshot.paymentReceived &&
            record.lastOutcome != paymentReceivedAwaitingCredit) {
          // The SDK callback was lost (app closed or killed) but Razorpay
          // has the money: the backend webhook/reconciliation must credit
          // it. Keep the order and block a second payment meanwhile.
          await _store.upsert(
              record.copyWith(lastOutcome: paymentReceivedAwaitingCredit));
          _log('PAYMENT_RECEIVED_NO_CALLBACK '
              'order=${maskRazorpayId(record.orderId)} '
              'paymentStatus=${snapshot.paymentStatus}');
          _reportBackendIssue(
            orderId: record.orderId,
            paymentId: null,
            statusSnapshot: snapshot,
            observedFailure:
                'The app never received the Razorpay success callback (app '
                'closed or killed during checkout). Recharge status reports '
                'paymentStatus=${snapshot.paymentStatus} but '
                'walletCreditStatus=${snapshot.walletCreditStatus ?? '-'}. '
                'The app has no payment signature, so only the backend '
                '(webhook or scheduled reconciliation) can credit it.',
            requiredFix:
                'Confirm the Razorpay wallet webhook (payment.captured / '
                'order.paid) is configured and delivered for this order, and '
                'that the reconciliation job credits captured orders. If it '
                'stays uncredited, check backend logs for this order ID.',
          );
        }
      }

      // No payment ID yet: wait for the backend to report the credit.
      if (!record.canVerify) continue;
      if (age > maxPendingAge) {
        await _store.upsert(record.copyWith(
          state: PendingVerificationState.needsReconciliation,
          lastOutcome: 'expired_local_retry_window',
        ));
        _log('PENDING_EXPIRED order=${maskRazorpayId(record.orderId)}');
        continue;
      }
      _log('RECOVERY_START order=${maskRazorpayId(record.orderId)} '
          'payment=${maskRazorpayId(record.paymentId)} '
          'previousAttempts=${record.attempts}');
      final outcome = await _verifyOnce(
        record,
        retryDelays.take(recoveryAttempts - 1).toList(),
      );
      if (outcome.status == RazorpayVerificationStatus.verified) verified++;
    }
    return verified;
  }

  /// Reconcile only orders with evidence that money may have been taken:
  /// a stored payment ID, a status reporting the payment received, or a
  /// record already flagged for review. Abandoned checkouts are not.
  bool _shouldReconcile(
    PendingRazorpayVerification record,
    RechargeStatusSnapshot snapshot,
  ) {
    if (record.state == PendingVerificationState.awaitingCallback) {
      return snapshot.paymentReceived ||
          record.lastOutcome == paymentReceivedAwaitingCredit;
    }
    return true;
  }

  /// [reconcileOrder] at most once per [reconcileBackoff] step per order.
  Future<RechargeStatusSnapshot> _reconcileWithBackoff(String orderId) async {
    final now = _now();
    final entry = _reconcileSchedule[orderId];
    if (entry != null && now.isBefore(entry.next)) {
      return fetchRechargeSnapshot(orderId);
    }
    final attempts = (entry?.attempts ?? 0) + 1;
    final wait = reconcileBackoff.isEmpty
        ? Duration.zero
        : reconcileBackoff[
            (attempts - 1).clamp(0, reconcileBackoff.length - 1).toInt()];
    _reconcileSchedule[orderId] = (attempts: attempts, next: now.add(wait));
    return reconcileOrder(orderId);
  }

  /// Starts recovery now and on every resume (Android and web).
  /// [onRecovered] runs after at least one payment was verified.
  void startRecovery({VoidCallback? onRecovered}) {
    if (!isSupportedPlatform) return;
    _onRecovered = onRecovered ?? _onRecovered;
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
      try {
        // Internet restored: retry interrupted verifications right away.
        _connectivity = Connectivity().onConnectivityChanged.listen(
          (results) {
            if (results.any((r) => r != ConnectivityResult.none)) {
              unawaited(_recoverAndNotify());
            }
          },
          onError: (_) {},
        );
      } catch (_) {}
    }
    unawaited(_recoverAndNotify());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_recoverAndNotify());
  }

  /// A payment was left pending while the app stays open: retry a few
  /// times in the foreground too (resume / reconnect also trigger it).
  void _scheduleFollowUps() {
    if (!_observing || followUpDelays.isEmpty) return;
    for (final timer in _followUps) {
      timer.cancel();
    }
    _followUps
      ..clear()
      ..addAll(followUpDelays.map(
        (delay) => Timer(delay, () => unawaited(_recoverAndNotify())),
      ));
  }

  @visibleForTesting
  bool get isListeningForConnectivity => _connectivity != null;

  Future<void> _recoverAndNotify() async {
    try {
      final verified = await recoverPending();
      if (verified > 0) {
        _log('RECOVERY_VERIFIED count=$verified; refreshing wallet');
        _onRecovered?.call();
      }
    } catch (error) {
      _log('RECOVERY_ERROR ${error.runtimeType}');
    }
  }

  /// One verification run (initial attempt + [delays].length retries) per
  /// order at a time; concurrent callers share the same run.
  Future<RazorpayVerificationOutcome> _verifyOnce(
    PendingRazorpayVerification record,
    List<Duration> delays,
  ) {
    final running = _inFlight[record.orderId];
    if (running != null) {
      _log('VERIFY_ALREADY_RUNNING order=${maskRazorpayId(record.orderId)}');
      return running;
    }
    final run = _verifyWithRetry(record, delays)
        // Block body: returning the removed future from whenComplete would
        // make this run wait for itself.
        .whenComplete(() {
      _inFlight.remove(record.orderId);
    });
    _inFlight[record.orderId] = run;
    return run;
  }

  Future<RazorpayVerificationOutcome> _verifyWithRetry(
    PendingRazorpayVerification initial,
    List<Duration> delays,
  ) async {
    var record = initial;
    final body = record.verifyBody();
    for (var attempt = 0;; attempt++) {
      _log('VERIFY_REQUEST order=${maskRazorpayId(record.orderId)} '
          'payment=${maskRazorpayId(record.paymentId)} '
          'attempt=${record.attempts + 1}');
      final stopwatch = Stopwatch()..start();
      final result = await _attempt(body, record);
      final outcome = result.outcome;
      final response = result.response;
      _log('VERIFY_RESPONSE order=${maskRazorpayId(record.orderId)} '
          'status=${outcome.status.name} http=${outcome.httpStatus ?? '-'} '
          'elapsedMs=${stopwatch.elapsedMilliseconds}');
      record = record.copyWith(
        attempts: record.attempts + 1,
        lastOutcome: outcome.status.name,
      );

      switch (outcome.status) {
        case RazorpayVerificationStatus.verified:
          // HTTP 200 success means "credited" by contract. Confirm it with
          // recharge-status where the backend supports it, so a verify
          // success without a credit is never shown as a completed recharge.
          final confirm = await fetchRechargeSnapshot(record.orderId);
          if (!_creditedFor(confirm, record.paymentId)) {
            await _store
                .upsert(record.copyWith(lastOutcome: _verifiedNotCredited));
            // Includes "no usable answer" (404, network, other order): a
            // verify success alone never confirms the wallet credit.
            _log(
                'VERIFIED_NOT_CREDITED order=${maskRazorpayId(record.orderId)} '
                'walletCreditStatus=${confirm.walletCreditStatus ?? '-'} '
                'http=${confirm.httpStatus ?? '-'}; kept pending');
            _reportBackendIssue(
              orderId: record.orderId,
              paymentId: record.paymentId,
              requestBody: body,
              response: response,
              statusSnapshot: confirm,
              observedFailure:
                  'verify-payment returned HTTP ${response?.statusCode} with '
                  'success=true, but recharge-status reports '
                  'walletCreditStatus=${confirm.walletCreditStatus ?? '-'} '
                  '(paymentStatus=${confirm.paymentStatus ?? '-'}). The backend '
                  'confirmed the payment without crediting the wallet.',
              requiredFix: 'verify-payment must credit the wallet in the same '
                  'transaction (or return a non-success status). Check the '
                  'backend log for this order: wallet credit transaction, '
                  'rollback, user mapping, and whether the order was created '
                  'with purpose WALLET_RECHARGE.',
            );
            return RazorpayVerificationOutcome(
              RazorpayVerificationStatus.server,
              httpStatus: outcome.httpStatus,
              message: _verifiedNotCredited,
            );
          }
          await _markCredited(record.orderId, confirm);
          _log('FINAL verified order=${maskRazorpayId(record.orderId)} '
              'creditStatus=${confirm.status.name}; recorded as credited');
          return RazorpayVerificationOutcome(
            RazorpayVerificationStatus.verified,
            httpStatus: outcome.httpStatus,
            message: outcome.message,
            creditedAmount: confirm.creditedAmount,
          );
        case RazorpayVerificationStatus.rejected:
          await _store.upsert(
              record.copyWith(state: PendingVerificationState.rejected));
          _log('FINAL rejected order=${maskRazorpayId(record.orderId)}');
          _reportBackendIssue(
            orderId: record.orderId,
            paymentId: record.paymentId,
            requestBody: body,
            response: response,
            observedFailure:
                'verify-payment rejected a payment that Razorpay reported as '
                'successful (HTTP ${outcome.httpStatus}: '
                '${outcome.message ?? '-'}). The app sent the order ID, '
                'payment ID and signature exactly as the Razorpay SDK '
                'returned them.',
            requiredFix:
                'Check the backend log for this order: signature check '
                '(key secret must match the key ID used to create the '
                'order), order ownership / user mapping, and the Razorpay '
                'payment state. Credit or refund via reconciliation.',
          );
          return outcome;
        case RazorpayVerificationStatus.unresolved:
          await _store.upsert(record.copyWith(
              state: PendingVerificationState.needsReconciliation));
          _log(
              'FINAL needs_reconciliation order=${maskRazorpayId(record.orderId)}');
          _reportBackendIssue(
            orderId: record.orderId,
            paymentId: record.paymentId,
            requestBody: body,
            response: response,
            observedFailure:
                'verify-payment returned HTTP ${outcome.httpStatus}, which '
                'the API contract does not define for this call.',
            requiredFix: 'Check the backend log for this order and confirm the '
                'verify-payment response contract (200 / 400 / 401 / 409 / '
                '5xx).',
          );
          return outcome;
        case RazorpayVerificationStatus.unauthenticated:
          // No token-refresh mechanism exists in the app; keep the payment
          // pending until the user is signed in again.
          await _store.upsert(record);
          _log('AUTH_REQUIRED order=${maskRazorpayId(record.orderId)}; '
              'kept pending for retry after sign-in');
          return outcome;
        case RazorpayVerificationStatus.timeout:
        case RazorpayVerificationStatus.network:
        case RazorpayVerificationStatus.server:
          await _store.upsert(record);
          if (attempt >= delays.length) {
            _log('RETRIES_EXHAUSTED order=${maskRazorpayId(record.orderId)}; '
                'kept pending for recovery');
            if (response != null) {
              // The backend answered but did not confirm (409 / 5xx / non-
              // JSON). Network failures and timeouts are client-side.
              _reportBackendIssue(
                orderId: record.orderId,
                paymentId: record.paymentId,
                requestBody: body,
                response: response,
                observedFailure:
                    'verify-payment returned HTTP ${outcome.httpStatus} on '
                    'every attempt (${record.attempts} in total so far). '
                    '${outcome.httpStatus == 409 ? 'Razorpay capture is still pending on the backend.' : 'The backend did not confirm the payment.'} '
                    'The payment is kept and retried on resume, reconnect '
                    'and app restart.',
                requiredFix: outcome.httpStatus == 409
                    ? 'Confirm automatic capture is enabled in Razorpay and '
                        'that the webhook / reconciliation job credits the '
                        'order once captured.'
                    : 'Check the backend log at this time for verify-payment '
                        '(Razorpay API call, database transaction, upstream '
                        'errors).',
              );
            }
            return outcome;
          }
          _log('RETRY_SCHEDULED order=${maskRazorpayId(record.orderId)} '
              'inMs=${delays[attempt].inMilliseconds}');
          await Future<void>.delayed(delays[attempt]);
      }
    }
  }

  Future<_VerifyAttempt> _attempt(
    Map<String, dynamic> body,
    PendingRazorpayVerification record,
  ) async {
    final requestedAt = DateTime.now();
    final headers = await _headersForLog();
    final stopwatch = Stopwatch()..start();
    void logExchange({http.Response? response, Object? error}) =>
        WalletApiDebugLog.exchange(
          apiName: 'Verify payment (wallet credit)',
          method: 'POST',
          url: ApiConstant.verifyWalletPayment,
          requestedAt: requestedAt,
          requestHeaders: headers,
          requestBody: body,
          response: response,
          elapsed: stopwatch.elapsed,
          orderId: record.orderId,
          paymentId: record.paymentId,
          exception: error,
        );

    final http.Response response;
    try {
      response = await _send(body).timeout(requestTimeout);
    } catch (error) {
      logExchange(error: error);
      final status = error is TimeoutException
          ? RazorpayVerificationStatus.timeout
          : RazorpayVerificationStatus.network;
      return _VerifyAttempt(RazorpayVerificationOutcome(status), null);
    }
    logExchange(response: response);
    return _VerifyAttempt(
      classifyResponse(response.statusCode, response.body),
      response,
    );
  }

  static const _verifiedNotCredited = 'verified_not_credited';

  void _reportBackendIssue({
    required String orderId,
    required String? paymentId,
    Map<String, dynamic>? requestBody,
    http.Response? response,
    RechargeStatusSnapshot? statusSnapshot,
    required String observedFailure,
    required String requiredFix,
  }) {
    if (!kDebugMode) return;
    WalletApiDebugLog.backendIssue(
      url: response == null && requestBody == null
          ? ApiConstant.walletRechargeStatus(orderId)
          : ApiConstant.verifyWalletPayment,
      method: response == null && requestBody == null ? 'GET' : 'POST',
      requestHeaders: const {
        'Authorization': 'Bearer [MASKED]',
        'Content-Type': 'application/json',
      },
      requestBody: requestBody,
      statusCode: response?.statusCode ?? statusSnapshot?.httpStatus,
      responseBody: response?.body ?? statusSnapshot?.body,
      orderId: orderId,
      paymentId: paymentId,
      paymentStatus: statusSnapshot?.paymentStatus,
      walletCreditStatus: statusSnapshot?.walletCreditStatus,
      expected: 'verify-payment: HTTP 200 {"success": true, ...} for this '
          'order, and recharge-status: data.walletCreditStatus = "CREDITED".',
      observedFailure: observedFailure,
      requiredFix: requiredFix,
      evidence: [
        'Razorpay SDK reported success'
            '${paymentId == null ? ' was NOT received by the app' : ' with payment ID $paymentId and a signature (masked)'}.',
        'Order ID $orderId was created by the backend for this user with '
            'purpose WALLET_RECHARGE.',
        if (response != null)
          'Last verify-payment response: HTTP ${response.statusCode}.',
        if (statusSnapshot != null)
          'recharge-status: HTTP ${statusSnapshot.httpStatus ?? '-'}, '
              'paymentStatus=${statusSnapshot.paymentStatus ?? '-'}, '
              'walletCreditStatus=${statusSnapshot.walletCreditStatus ?? '-'}.',
        'Backend logs for this order ID are required to confirm the root '
            'cause.',
      ],
    );
  }

  /// Maps a verify-payment response. Only HTTP 2xx with `success == true`
  /// (the existing contract, which also covers an idempotent
  /// "already verified" reply) counts as verified.
  @visibleForTesting
  static RazorpayVerificationOutcome classifyResponse(
    int statusCode,
    String body,
  ) {
    Map<String, dynamic>? map;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) map = decoded;
    } catch (_) {}
    final message = map?['message']?.toString();

    if (statusCode >= 200 && statusCode < 300) {
      if (map == null) {
        // e.g. an HTML page from a proxy: the backend outcome is unknown.
        return RazorpayVerificationOutcome(
          RazorpayVerificationStatus.server,
          httpStatus: statusCode,
        );
      }
      if (map['success'] == true) {
        return RazorpayVerificationOutcome(
          RazorpayVerificationStatus.verified,
          httpStatus: statusCode,
          message: message,
        );
      }
      return RazorpayVerificationOutcome(
        RazorpayVerificationStatus.rejected,
        httpStatus: statusCode,
        message: message,
      );
    }
    if (statusCode == 401) {
      return RazorpayVerificationOutcome(
        RazorpayVerificationStatus.unauthenticated,
        httpStatus: statusCode,
        message: message,
      );
    }
    // 409: the backend saw a valid signature but Razorpay has not captured
    // the payment yet. Keep it pending and retry with the same body.
    if (statusCode == 408 ||
        statusCode == 409 ||
        statusCode == 429 ||
        statusCode >= 500) {
      return RazorpayVerificationOutcome(
        RazorpayVerificationStatus.server,
        httpStatus: statusCode,
        message: message,
      );
    }
    if (statusCode == 400) {
      // The documented response for an invalid signature.
      return RazorpayVerificationOutcome(
        RazorpayVerificationStatus.rejected,
        httpStatus: statusCode,
        message: message,
      );
    }
    return RazorpayVerificationOutcome(
      RazorpayVerificationStatus.unresolved,
      httpStatus: statusCode,
      message: message,
    );
  }

  PaymentResult _resultFor(
    RazorpayVerificationOutcome outcome,
    String orderId,
    String paymentId,
  ) {
    switch (outcome.status) {
      case RazorpayVerificationStatus.verified:
        return PaymentResult(
          success: true,
          message: outcome.message ?? appL10n().sysPaymentVerifiedSuccessfully,
          orderId: orderId,
          paymentId: paymentId,
          gateway: PaymentGatewayType.razorpay,
          creditedAmount: outcome.creditedAmount,
        );
      case RazorpayVerificationStatus.rejected:
      case RazorpayVerificationStatus.unresolved:
        return _needsSupportResult(paymentId, orderId, paymentId);
      case RazorpayVerificationStatus.timeout:
      case RazorpayVerificationStatus.network:
      case RazorpayVerificationStatus.server:
      case RazorpayVerificationStatus.unauthenticated:
        return PaymentResult(
          success: false,
          pendingVerification: true,
          message: appL10n().walletPaymentVerificationPending,
          orderId: orderId,
          paymentId: paymentId,
          gateway: PaymentGatewayType.razorpay,
        );
    }
  }

  PaymentResult _needsSupportResult(
    String reference,
    String? orderId,
    String? paymentId,
  ) =>
      PaymentResult(
        success: false,
        pendingVerification: true,
        underReview: true,
        message: appL10n().walletPaymentNeedsSupport(reference),
        orderId: orderId,
        paymentId: paymentId,
        gateway: PaymentGatewayType.razorpay,
      );
}

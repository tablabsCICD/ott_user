import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/payment/models/payment_gateway_type.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';
import 'package:ott/app/core/utils/app_l10n.dart';
import 'package:ott/app/core/utils/movie_wallet_purchase_log.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';

/// Android wallet-recharge verification that survives interruptions.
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
/// iOS and web keep their existing verification path unchanged.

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
  /// Checkout opened for this order; no SDK result received yet.
  awaitingCallback,

  /// Razorpay reported success; backend verification not yet confirmed.
  pending,

  /// The backend rejected verification (for example an invalid signature).
  rejected,

  /// The outcome cannot be resolved by retrying; support/reconciliation
  /// is required. Never retried automatically.
  needsReconciliation,
}

@immutable
class PendingRazorpayVerification {
  const PendingRazorpayVerification({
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
  });

  final String orderId;
  final String? paymentId;

  /// Needed to repeat POST verify-payment exactly; never logged.
  final String? signature;

  /// Amount of the Razorpay order in integer paise (the amount charged).
  final int amountPaise;
  final int userId;
  final int plan;
  final DateTime createdAt;
  final PendingVerificationState state;
  final int attempts;
  final String? lastOutcome;

  bool get canVerify =>
      state == PendingVerificationState.pending &&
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
    String? paymentId,
    String? signature,
    PendingVerificationState? state,
    int? attempts,
    String? lastOutcome,
  }) =>
      PendingRazorpayVerification(
        orderId: orderId,
        amountPaise: amountPaise,
        userId: userId,
        plan: plan,
        createdAt: createdAt,
        paymentId: paymentId ?? this.paymentId,
        signature: signature ?? this.signature,
        state: state ?? this.state,
        attempts: attempts ?? this.attempts,
        lastOutcome: lastOutcome ?? this.lastOutcome,
      );

  Map<String, dynamic> toJson() => {
        'orderId': orderId,
        'paymentId': paymentId,
        'signature': signature,
        'amountPaise': amountPaise,
        'userId': userId,
        'plan': plan,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'state': state.name,
        'attempts': attempts,
        'lastOutcome': lastOutcome,
      };

  static PendingRazorpayVerification? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final orderId = raw['orderId']?.toString() ?? '';
    final amount = raw['amountPaise'];
    final userId = raw['userId'];
    final createdAt = DateTime.tryParse(raw['createdAt']?.toString() ?? '');
    final state = PendingVerificationState.values
        .where((value) => value.name == raw['state'])
        .firstOrNull;
    if (orderId.isEmpty ||
        amount is! int ||
        userId is! int ||
        createdAt == null ||
        state == null) {
      return null;
    }
    return PendingRazorpayVerification(
      orderId: orderId,
      paymentId: raw['paymentId']?.toString(),
      signature: raw['signature']?.toString(),
      amountPaise: amount,
      userId: userId,
      plan: raw['plan'] is int ? raw['plan'] as int : 0,
      createdAt: createdAt.toUtc(),
      state: state,
      attempts: raw['attempts'] is int ? raw['attempts'] as int : 0,
      lastOutcome: raw['lastOutcome']?.toString(),
    );
  }
}

/// Local persistence (app-private SharedPreferences, the app's existing
/// store). Keyed by Razorpay order ID; writes are serialized.
class PendingRazorpayVerificationStore {
  static const storageKey = 'pending_razorpay_wallet_verifications_v1';

  Future<void> _writeChain = Future<void>.value();

  Future<List<PendingRazorpayVerification>> loadAll() async {
    await _writeChain;
    return _loadUnchained(await SharedPreferences.getInstance());
  }

  Future<PendingRazorpayVerification?> find(String orderId) async =>
      (await loadAll()).where((r) => r.orderId == orderId).firstOrNull;

  Future<void> upsert(PendingRazorpayVerification record) => _mutate((records) {
        records.removeWhere((r) => r.orderId == record.orderId);
        records.add(record);
      });

  Future<void> remove(String orderId) =>
      _mutate((records) => records.removeWhere((r) => r.orderId == orderId));

  Future<void> _mutate(
    void Function(List<PendingRazorpayVerification> records) change,
  ) {
    final next = _writeChain.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      final records = await _loadUnchained(prefs);
      change(records);
      await prefs.setString(
        storageKey,
        jsonEncode(records.map((r) => r.toJson()).toList()),
      );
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
      return decoded
          .map(PendingRazorpayVerification.fromJson)
          .whereType<PendingRazorpayVerification>()
          .toList();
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
  });

  final RazorpayVerificationStatus status;
  final int? httpStatus;
  final String? message;

  bool get isRetryable =>
      status == RazorpayVerificationStatus.timeout ||
      status == RazorpayVerificationStatus.network ||
      status == RazorpayVerificationStatus.server;
}

typedef VerifyPaymentTransport = Future<http.Response> Function(
  Map<String, dynamic> body,
);

class RazorpayWalletVerificationService with WidgetsBindingObserver {
  RazorpayWalletVerificationService({
    PendingRazorpayVerificationStore? store,
    VerifyPaymentTransport? transport,
    Future<int?> Function()? currentUserId,
    Future<bool> Function()? hasAuthToken,
    this.requestTimeout = const Duration(seconds: 15),
    this.retryDelays = const [
      Duration(seconds: 2),
      Duration(seconds: 4),
    ],
    this.recoveryAttempts = 2,
    this.maxPendingAge = const Duration(days: 7),
  })  : _store = store ?? PendingRazorpayVerificationStore(),
        _transport = transport,
        _currentUserId = currentUserId ?? _defaultUserId,
        _hasAuthToken = hasAuthToken ?? _defaultHasToken;

  static final RazorpayWalletVerificationService instance =
      RazorpayWalletVerificationService();

  /// Only the Android app uses this recoverable flow.
  static bool get isSupportedPlatform =>
      debugPlatformOverride ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  @visibleForTesting
  static bool? debugPlatformOverride;

  final PendingRazorpayVerificationStore _store;
  final VerifyPaymentTransport? _transport;
  final Future<int?> Function() _currentUserId;
  final Future<bool> Function() _hasAuthToken;
  final Duration requestTimeout;

  /// Waits between attempts; attempts = retryDelays.length + 1.
  final List<Duration> retryDelays;

  /// Attempts per recovery trigger (app start / resume), each bounded.
  final int recoveryAttempts;
  final Duration maxPendingAge;

  final Map<String, Future<RazorpayVerificationOutcome>> _inFlight = {};
  Future<int>? _recovery;
  bool _observing = false;
  VoidCallback? _onRecovered;

  PendingRazorpayVerificationStore get store => _store;

  static Future<int?> _defaultUserId() async =>
      (await LocalSharePreferences.localSharePreferences.getUser())?.id;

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

  /// Records the order before Razorpay checkout opens, so an order whose
  /// result never reaches the app is still known locally.
  Future<void> recordCheckoutOpened({
    required String orderId,
    required int amountPaise,
    required int userId,
    required int plan,
  }) async {
    if (!isSupportedPlatform || orderId.isEmpty) return;
    final existing = await _store.find(orderId);
    if (existing != null) return;
    await _store.upsert(PendingRazorpayVerification(
      orderId: orderId,
      amountPaise: amountPaise,
      userId: userId,
      plan: plan,
      createdAt: DateTime.now().toUtc(),
      state: PendingVerificationState.awaitingCallback,
    ));
    _log('CHECKOUT_OPENED order=${maskRazorpayId(orderId)} '
        'amountPaise=$amountPaise');
  }

  /// Razorpay reported failure or cancellation for the order: drop the
  /// awaiting record. Records that already hold a payment are kept.
  Future<void> recordCheckoutClosed(String? orderId, {String? reason}) async {
    if (!isSupportedPlatform || orderId == null || orderId.isEmpty) return;
    final existing = await _store.find(orderId);
    if (existing?.state == PendingVerificationState.awaitingCallback) {
      await _store.remove(orderId);
    }
    _log('CHECKOUT_CLOSED order=${maskRazorpayId(orderId)} '
        'reason=${reason ?? 'failed'}');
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
        await _store.upsert(PendingRazorpayVerification(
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
    return _resultFor(outcome, callbackOrderId, paymentId);
  }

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
    for (final record in await _store.loadAll()) {
      final age = now.difference(record.createdAt);
      if (record.state == PendingVerificationState.awaitingCallback) {
        // No payment ID: cannot be verified with existing APIs. Kept for
        // support/diagnostics, then pruned.
        if (age > maxPendingAge) await _store.remove(record.orderId);
        continue;
      }
      if (record.userId != userId || !record.canVerify) continue;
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

  /// Starts recovery now and on every app resume (Android only).
  /// [onRecovered] runs after at least one payment was verified.
  void startRecovery({VoidCallback? onRecovered}) {
    if (!isSupportedPlatform) return;
    _onRecovered = onRecovered ?? _onRecovered;
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    unawaited(_recoverAndNotify());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_recoverAndNotify());
  }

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
      final outcome = await _attempt(body);
      _log('VERIFY_RESPONSE order=${maskRazorpayId(record.orderId)} '
          'status=${outcome.status.name} http=${outcome.httpStatus ?? '-'} '
          'elapsedMs=${stopwatch.elapsedMilliseconds}');
      record = record.copyWith(
        attempts: record.attempts + 1,
        lastOutcome: outcome.status.name,
      );

      switch (outcome.status) {
        case RazorpayVerificationStatus.verified:
          await _store.remove(record.orderId);
          _log('FINAL verified order=${maskRazorpayId(record.orderId)}; '
              'pending record cleared');
          return outcome;
        case RazorpayVerificationStatus.rejected:
          await _store.upsert(
              record.copyWith(state: PendingVerificationState.rejected));
          _log('FINAL rejected order=${maskRazorpayId(record.orderId)}');
          return outcome;
        case RazorpayVerificationStatus.unresolved:
          await _store.upsert(record.copyWith(
              state: PendingVerificationState.needsReconciliation));
          _log(
              'FINAL needs_reconciliation order=${maskRazorpayId(record.orderId)}');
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
            return outcome;
          }
          _log('RETRY_SCHEDULED order=${maskRazorpayId(record.orderId)} '
              'inMs=${delays[attempt].inMilliseconds}');
          await Future<void>.delayed(delays[attempt]);
      }
    }
  }

  Future<RazorpayVerificationOutcome> _attempt(
    Map<String, dynamic> body,
  ) async {
    final http.Response response;
    try {
      response = await _send(body).timeout(requestTimeout);
    } on TimeoutException {
      return const RazorpayVerificationOutcome(
          RazorpayVerificationStatus.timeout);
    } on SocketException {
      return const RazorpayVerificationOutcome(
          RazorpayVerificationStatus.network);
    } on http.ClientException {
      return const RazorpayVerificationOutcome(
          RazorpayVerificationStatus.network);
    } on HandshakeException {
      return const RazorpayVerificationOutcome(
          RazorpayVerificationStatus.network);
    } catch (_) {
      return const RazorpayVerificationOutcome(
          RazorpayVerificationStatus.network);
    }
    return classifyResponse(response.statusCode, response.body);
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
    if (statusCode == 408 || statusCode == 429 || statusCode >= 500) {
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
        message: appL10n().walletPaymentNeedsSupport(reference),
        orderId: orderId,
        paymentId: paymentId,
        gateway: PaymentGatewayType.razorpay,
      );
}

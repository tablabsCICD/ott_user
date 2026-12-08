import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Why the last verification attempt for a transaction did not credit it.
enum AppleIapFailureKind {
  /// Network, timeout, server error or expired session: retried automatically.
  transient,

  /// The backend rejected the transaction: retried on launch and on request,
  /// and flagged for support after [AppleIapPendingTransaction.supportThreshold]
  /// rejections.
  rejected,

  /// No user is signed in, or a different user is signed in.
  waitingForOwner,

  /// The backend accepted the transaction but has not credited the wallet
  /// yet (`CREDIT_PENDING`), or does not know it yet (HTTP 404). Retried
  /// automatically with backoff.
  creditPending,

  /// The backend reports `MANUAL_REVIEW_REQUIRED`, `REFUNDED` or `REVOKED`.
  /// Never finished by the app; re-checked on launch and on request.
  underReview,

  /// The backend says the transaction belongs to a different account
  /// (HTTP 403). Never credited here; re-checked on launch and on request.
  forbidden,
}

/// An Apple transaction that was paid but whose wallet credit has not yet
/// been confirmed by the backend. Holds no receipt or JWS data.
@immutable
class AppleIapPendingTransaction {
  const AppleIapPendingTransaction({
    required this.transactionId,
    required this.productId,
    required this.firstSeenAt,
    this.ownerUserId,
    this.attempts = 0,
    this.rejections = 0,
    this.lastFailure,
    this.lastReason,
    this.nextAttemptAt,
    this.environment,
  });

  /// Rejections after which the transaction is shown as needing support.
  static const int supportThreshold = 3;

  final String transactionId;
  final String productId;
  final DateTime firstSeenAt;

  /// The Filmytell user the payment belongs to; null when unknown.
  final int? ownerUserId;
  final int attempts;
  final int rejections;
  final AppleIapFailureKind? lastFailure;

  /// A short machine reason, such as `timeout` or `http_500`.
  final String? lastReason;
  final DateTime? nextAttemptAt;

  /// Apple's environment for the transaction (`Sandbox` / `Production`),
  /// when StoreKit reported it. Sent to the retry route for a Sandbox
  /// transaction the backend has not seen yet.
  final String? environment;

  /// Shown as "Payment Under Review" with a support option.
  bool get requiresSupport =>
      rejections >= supportThreshold ||
      lastFailure == AppleIapFailureKind.underReview ||
      lastFailure == AppleIapFailureKind.forbidden;

  /// Retried only on launch and on request, never by the backoff timer.
  bool get waitsForManualCheck =>
      lastFailure == AppleIapFailureKind.rejected ||
      lastFailure == AppleIapFailureKind.underReview ||
      lastFailure == AppleIapFailureKind.forbidden;

  AppleIapPendingTransaction copyWith({
    int? ownerUserId,
    int? attempts,
    int? rejections,
    AppleIapFailureKind? lastFailure,
    String? lastReason,
    DateTime? nextAttemptAt,
    bool clearNextAttempt = false,
    String? environment,
  }) =>
      AppleIapPendingTransaction(
        transactionId: transactionId,
        productId: productId,
        firstSeenAt: firstSeenAt,
        ownerUserId: ownerUserId ?? this.ownerUserId,
        attempts: attempts ?? this.attempts,
        rejections: rejections ?? this.rejections,
        lastFailure: lastFailure ?? this.lastFailure,
        lastReason: lastReason ?? this.lastReason,
        nextAttemptAt:
            clearNextAttempt ? null : (nextAttemptAt ?? this.nextAttemptAt),
        environment: environment ?? this.environment,
      );

  Map<String, Object?> toJson() => {
        'transactionId': transactionId,
        'productId': productId,
        'firstSeenAt': firstSeenAt.toIso8601String(),
        'ownerUserId': ownerUserId,
        'attempts': attempts,
        'rejections': rejections,
        'lastFailure': lastFailure?.name,
        'lastReason': lastReason,
        'nextAttemptAt': nextAttemptAt?.toIso8601String(),
        if (environment != null) 'environment': environment,
      };

  static AppleIapPendingTransaction? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['transactionId']?.toString() ?? '';
    final productId = json['productId']?.toString() ?? '';
    if (id.isEmpty || productId.isEmpty) return null;
    AppleIapFailureKind? failure;
    for (final kind in AppleIapFailureKind.values) {
      if (kind.name == json['lastFailure']) failure = kind;
    }
    return AppleIapPendingTransaction(
      transactionId: id,
      productId: productId,
      firstSeenAt: DateTime.tryParse('${json['firstSeenAt']}') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      ownerUserId: (json['ownerUserId'] as num?)?.toInt(),
      attempts: (json['attempts'] as num?)?.toInt() ?? 0,
      rejections: (json['rejections'] as num?)?.toInt() ?? 0,
      lastFailure: failure,
      lastReason: json['lastReason']?.toString(),
      nextAttemptAt: DateTime.tryParse('${json['nextAttemptAt']}'),
      environment: json['environment']?.toString(),
    );
  }
}

/// Where one wallet recharge attempt stands (local record only; the backend
/// ledger is the record of money).
enum AppleRechargeStage {
  /// Buy was pressed; the Apple sheet is being opened.
  initiated,

  /// The Apple purchase sheet was opened; no StoreKit result yet.
  purchasing,

  /// Ask to Buy / deferred: Apple will deliver the result later.
  deferred,

  /// Apple delivered a paid transaction; the wallet credit is not confirmed.
  paid,

  /// The backend confirmed `walletCreditStatus == CREDITED`.
  credited,

  /// The backend needs a manual review (contact support).
  underReview,

  /// Refunded or revoked before any credit (closed, nothing credited).
  refunded,

  /// Cancelled in the Apple sheet, or dismissed by the user.
  cancelled,

  /// StoreKit reported a definitive failure (nothing charged).
  failed,

  /// The purchase never started, or StoreKit has no payment for it.
  notStarted,
}

/// One wallet recharge attempt, from Buy until it is resolved: shown at the
/// top of the wallet transaction history. Never used to change a balance.
@immutable
class AppleRechargeAttempt {
  const AppleRechargeAttempt({
    required this.localId,
    required this.userId,
    required this.productId,
    required this.walletAmount,
    required this.createdAt,
    required this.updatedAt,
    required this.stage,
    this.displayPrice,
    this.currencyCode,
    this.transactionId,
    this.walletHistoryId,
    this.creditedAmount,
    this.environment,
    this.lastCheckedAt,
    this.checks = 0,
    this.reason,
  });

  static const String gateway = 'APPLE_IAP';

  final String localId;
  final int userId;
  final String productId;

  /// The pack's catalog amount (what the customer bought), not a credit.
  final int walletAmount;

  /// Apple's localized price string and currency, when known.
  final String? displayPrice;
  final String? currencyCode;
  final DateTime createdAt;
  final DateTime updatedAt;
  final AppleRechargeStage stage;

  /// Apple transaction ID once StoreKit delivered the transaction.
  final String? transactionId;
  final int? walletHistoryId;

  /// What the backend credited (only when [stage] is credited).
  final double? creditedAmount;
  final String? environment;
  final DateTime? lastCheckedAt;

  /// Manual status checks made for this attempt.
  final int checks;

  /// Short machine reason for the last stage change (for logs).
  final String? reason;

  bool get hasTransaction => transactionId?.isNotEmpty ?? false;

  /// Finished: never checked automatically again.
  bool get isClosed =>
      stage == AppleRechargeStage.credited ||
      stage == AppleRechargeStage.refunded ||
      stage == AppleRechargeStage.cancelled ||
      stage == AppleRechargeStage.failed ||
      stage == AppleRechargeStage.notStarted;

  AppleRechargeAttempt copyWith({
    AppleRechargeStage? stage,
    DateTime? updatedAt,
    String? transactionId,
    int? walletHistoryId,
    double? creditedAmount,
    String? environment,
    DateTime? lastCheckedAt,
    int? checks,
    String? reason,
  }) =>
      AppleRechargeAttempt(
        localId: localId,
        userId: userId,
        productId: productId,
        walletAmount: walletAmount,
        displayPrice: displayPrice,
        currencyCode: currencyCode,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        stage: stage ?? this.stage,
        transactionId: transactionId ?? this.transactionId,
        walletHistoryId: walletHistoryId ?? this.walletHistoryId,
        creditedAmount: creditedAmount ?? this.creditedAmount,
        environment: environment ?? this.environment,
        lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
        checks: checks ?? this.checks,
        reason: reason ?? this.reason,
      );

  Map<String, Object?> toJson() => {
        'localId': localId,
        'userId': userId,
        'productId': productId,
        'walletAmount': walletAmount,
        'displayPrice': displayPrice,
        'currencyCode': currencyCode,
        'gateway': gateway,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'stage': stage.name,
        'transactionId': transactionId,
        'walletHistoryId': walletHistoryId,
        'creditedAmount': creditedAmount,
        'environment': environment,
        'lastCheckedAt': lastCheckedAt?.toIso8601String(),
        'checks': checks,
        'reason': reason,
      };

  static AppleRechargeAttempt? fromJson(Object? json) {
    if (json is! Map) return null;
    final localId = json['localId']?.toString() ?? '';
    final productId = json['productId']?.toString() ?? '';
    final userId = (json['userId'] as num?)?.toInt();
    final createdAt = DateTime.tryParse('${json['createdAt']}');
    if (localId.isEmpty || productId.isEmpty || userId == null) return null;
    if (createdAt == null) return null;
    AppleRechargeStage? stage;
    for (final value in AppleRechargeStage.values) {
      if (value.name == json['stage']) stage = value;
    }
    if (stage == null) return null;
    return AppleRechargeAttempt(
      localId: localId,
      userId: userId,
      productId: productId,
      walletAmount: (json['walletAmount'] as num?)?.toInt() ?? 0,
      displayPrice: json['displayPrice']?.toString(),
      currencyCode: json['currencyCode']?.toString(),
      createdAt: createdAt,
      updatedAt: DateTime.tryParse('${json['updatedAt']}') ?? createdAt,
      stage: stage,
      transactionId: json['transactionId']?.toString(),
      walletHistoryId: (json['walletHistoryId'] as num?)?.toInt(),
      creditedAmount: (json['creditedAmount'] as num?)?.toDouble(),
      environment: json['environment']?.toString(),
      lastCheckedAt: DateTime.tryParse('${json['lastCheckedAt']}'),
      checks: (json['checks'] as num?)?.toInt() ?? 0,
      reason: json['reason']?.toString(),
    );
  }
}

/// Raw key-value persistence, so tests can run without the Keychain.
abstract class AppleIapKeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

class SecureAppleIapKeyValueStore implements AppleIapKeyValueStore {
  SecureAppleIapKeyValueStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.first_unlock_this_device,
              ),
            );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
}

class MemoryAppleIapKeyValueStore implements AppleIapKeyValueStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

/// Local record of transactions awaiting a wallet credit, plus transactions
/// the backend has already credited on this device.
///
/// This is an optimisation and a crash-safety aid only. The backend ledger is
/// the source of truth for whether a transaction has been credited.
class AppleIapPendingStore {
  AppleIapPendingStore({AppleIapKeyValueStore? storage})
      : _storage = storage ?? SecureAppleIapKeyValueStore();

  static const _pendingKey = 'apple_iap_pending_transactions_v1';
  static const _creditedKey = 'apple_iap_credited_transactions_v1';
  static const _tokensKey = 'apple_iap_account_tokens_v1';
  static const _attemptsKey = 'apple_iap_recharge_attempts_v1';
  static const _maxAttempts = 100;
  static const _maxCredited = 200;
  static const _maxTokens = 100;

  final AppleIapKeyValueStore _storage;
  Map<String, AppleIapPendingTransaction>? _pending;
  Map<String, DateTime>? _credited;

  /// Server-issued appAccountToken (lowercase) -> Filmytell user ID.
  Map<String, int>? _tokens;

  /// Local recharge attempts by local ID.
  Map<String, AppleRechargeAttempt>? _attempts;
  Future<void> _queue = Future.value();

  /// Serialises every read-modify-write so concurrent events cannot lose data.
  Future<T> _locked<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<void> _load() async {
    if (_pending != null &&
        _credited != null &&
        _tokens != null &&
        _attempts != null) {
      return;
    }
    _pending = {};
    _credited = {};
    _tokens = {};
    _attempts = {};
    try {
      final rawPending = await _storage.read(_pendingKey);
      if (rawPending != null && rawPending.isNotEmpty) {
        for (final item in jsonDecode(rawPending) as List) {
          final record = AppleIapPendingTransaction.fromJson(item);
          if (record != null) _pending![record.transactionId] = record;
        }
      }
      final rawCredited = await _storage.read(_creditedKey);
      if (rawCredited != null && rawCredited.isNotEmpty) {
        (jsonDecode(rawCredited) as Map).forEach((key, value) {
          final at = DateTime.tryParse('$value');
          if (at != null) _credited!['$key'] = at;
        });
      }
      final rawTokens = await _storage.read(_tokensKey);
      if (rawTokens != null && rawTokens.isNotEmpty) {
        (jsonDecode(rawTokens) as Map).forEach((key, value) {
          final userId = value is num ? value.toInt() : int.tryParse('$value');
          if (userId != null) _tokens!['$key'.toLowerCase()] = userId;
        });
      }
      final rawAttempts = await _storage.read(_attemptsKey);
      if (rawAttempts != null && rawAttempts.isNotEmpty) {
        for (final item in jsonDecode(rawAttempts) as List) {
          final attempt = AppleRechargeAttempt.fromJson(item);
          if (attempt != null) _attempts![attempt.localId] = attempt;
        }
      }
    } catch (_) {
      // Unreadable local state must never block a purchase; StoreKit still
      // redelivers unfinished transactions.
    }
  }

  Future<void> _save() async {
    try {
      await _storage.write(
        _pendingKey,
        jsonEncode(_pending!.values.map((e) => e.toJson()).toList()),
      );
      final credited = _credited!.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      await _storage.write(
        _creditedKey,
        jsonEncode({
          for (final entry in credited.take(_maxCredited))
            entry.key: entry.value.toIso8601String(),
        }),
      );
      await _storage.write(_tokensKey, jsonEncode(_tokens));
      final attempts = _attempts!.values.toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      await _storage.write(
        _attemptsKey,
        jsonEncode([
          for (final attempt in attempts.take(_maxAttempts)) attempt.toJson(),
        ]),
      );
    } catch (_) {}
  }

  Future<List<AppleIapPendingTransaction>> all() => _locked(() async {
        await _load();
        return _pending!.values.toList()
          ..sort((a, b) => a.firstSeenAt.compareTo(b.firstSeenAt));
      });

  Future<AppleIapPendingTransaction?> get(String transactionId) =>
      _locked(() async {
        await _load();
        return _pending![transactionId];
      });

  /// Records a transaction if it is new. An existing owner is never replaced,
  /// so a transaction cannot move to a different account.
  Future<AppleIapPendingTransaction> upsert({
    required String transactionId,
    required String productId,
    int? ownerUserId,
    DateTime? now,
    String? environment,
  }) =>
      _locked(() async {
        await _load();
        final existing = _pending![transactionId];
        if (existing != null) {
          final bindOwner = existing.ownerUserId == null && ownerUserId != null;
          final addEnvironment =
              existing.environment == null && environment != null;
          if (bindOwner || addEnvironment) {
            final updated = existing.copyWith(
              ownerUserId: bindOwner ? ownerUserId : null,
              environment: addEnvironment ? environment : null,
            );
            _pending![transactionId] = updated;
            await _save();
            return updated;
          }
          return existing;
        }
        final created = AppleIapPendingTransaction(
          transactionId: transactionId,
          productId: productId,
          ownerUserId: ownerUserId,
          firstSeenAt: now ?? DateTime.now(),
          environment: environment,
        );
        _pending![transactionId] = created;
        await _save();
        return created;
      });

  Future<void> update(AppleIapPendingTransaction record) => _locked(() async {
        await _load();
        if (!_pending!.containsKey(record.transactionId)) return;
        _pending![record.transactionId] = record;
        await _save();
      });

  /// The backend confirmed the credit: remember it so a redelivery after a
  /// crash can be finished without asking the backend to credit it again.
  Future<void> markCredited(String transactionId, {DateTime? now}) =>
      _locked(() async {
        await _load();
        _pending!.remove(transactionId);
        _credited![transactionId] = now ?? DateTime.now();
        await _save();
      });

  Future<bool> isCredited(String transactionId) => _locked(() async {
        await _load();
        return _credited!.containsKey(transactionId);
      });

  /// Remembers which Filmytell user a server-issued appAccountToken belongs
  /// to, so a transaction delivered later (another launch, after a crash) can
  /// be attributed without asking the backend. A token is never re-assigned.
  Future<void> rememberAccountToken(String token, int userId) =>
      _locked(() async {
        await _load();
        final key = token.trim().toLowerCase();
        if (key.isEmpty || _tokens!.containsKey(key)) return;
        if (_tokens!.length >= _maxTokens) {
          _tokens!.remove(_tokens!.keys.first);
        }
        _tokens![key] = userId;
        await _save();
      });

  /// The user a server-issued token was obtained for on this device, or null.
  Future<int?> userIdForAccountToken(String? token) => _locked(() async {
        await _load();
        final key = token?.trim().toLowerCase() ?? '';
        return key.isEmpty ? null : _tokens![key];
      });

  // ---------------------------------------------------------------------------
  // Recharge attempts (wallet history)
  // ---------------------------------------------------------------------------

  /// Every stored recharge attempt, newest first.
  Future<List<AppleRechargeAttempt>> attempts() => _locked(() async {
        await _load();
        return _attempts!.values.toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      });

  Future<AppleRechargeAttempt?> attempt(String localId) => _locked(() async {
        await _load();
        return _attempts![localId];
      });

  /// The attempt linked to an Apple transaction, or null.
  Future<AppleRechargeAttempt?> attemptForTransaction(String transactionId) =>
      _locked(() async {
        await _load();
        for (final attempt in _attempts!.values) {
          if (attempt.transactionId == transactionId) return attempt;
        }
        return null;
      });

  Future<void> saveAttempt(AppleRechargeAttempt attempt) => _locked(() async {
        await _load();
        _attempts![attempt.localId] = attempt;
        await _save();
      });

  Future<void> removeAttempt(String localId) => _locked(() async {
        await _load();
        if (_attempts!.remove(localId) != null) await _save();
      });
}

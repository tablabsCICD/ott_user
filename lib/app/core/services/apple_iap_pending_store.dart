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

  bool get requiresSupport => rejections >= supportThreshold;

  AppleIapPendingTransaction copyWith({
    int? ownerUserId,
    int? attempts,
    int? rejections,
    AppleIapFailureKind? lastFailure,
    String? lastReason,
    DateTime? nextAttemptAt,
    bool clearNextAttempt = false,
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
  static const _maxCredited = 200;

  final AppleIapKeyValueStore _storage;
  Map<String, AppleIapPendingTransaction>? _pending;
  Map<String, DateTime>? _credited;
  Future<void> _queue = Future.value();

  /// Serialises every read-modify-write so concurrent events cannot lose data.
  Future<T> _locked<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<void> _load() async {
    if (_pending != null && _credited != null) return;
    _pending = {};
    _credited = {};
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
  }) =>
      _locked(() async {
        await _load();
        final existing = _pending![transactionId];
        if (existing != null) {
          if (existing.ownerUserId == null && ownerUserId != null) {
            final bound = existing.copyWith(ownerUserId: ownerUserId);
            _pending![transactionId] = bound;
            await _save();
            return bound;
          }
          return existing;
        }
        final created = AppleIapPendingTransaction(
          transactionId: transactionId,
          productId: productId,
          ownerUserId: ownerUserId,
          firstSeenAt: now ?? DateTime.now(),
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
}

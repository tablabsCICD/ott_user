import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/data/models/response/getWalletAmount.dart';
import 'package:ott/data/models/response/walletHistory.dart';
import 'package:ott/data/models/response/withdrawAmountResponse.dart';
import 'package:ott/data/models/user.dart';
import 'package:ott/app/core/utils/app_l10n.dart';
import 'package:ott/app/core/utils/movie_wallet_purchase_log.dart';

/// Wallet credit state of an Apple transaction, as reported by the backend
/// (`walletCreditStatus`). Only [credited] allows the app to finish the
/// StoreKit transaction.
enum AppleIapCreditStatus {
  credited,
  creditPending,
  manualReview,
  refunded,
  revoked,

  /// `NOT_CREDITED`: a closed purchase with no wallet credit (e.g. refunded
  /// or revoked before credit). Routed to support; never retried.
  notCredited,

  /// A status string the app does not recognise: treated as not credited.
  unknown,
}

class AppleIapWalletVerificationResult {
  const AppleIapWalletVerificationResult({
    required this.message,
    this.status,
    this.rawStatus,
    this.walletBalance,
    this.creditedAmount,
    this.requestedAmount,
    this.transactionId,
    this.alreadyProcessed = false,
    this.paymentStatus,
    this.walletHistoryId,
  });

  /// Null when the response carried no `walletCreditStatus`.
  final AppleIapCreditStatus? status;

  /// The backend's status text, for logs.
  final String? rawStatus;
  final String message;
  final double? walletBalance;

  /// What the backend says it credited; never derived from the pack price.
  final double? creditedAmount;
  final double? requestedAmount;
  final String? transactionId;

  /// The backend had already credited this transaction earlier (idempotent
  /// replay); nothing new was added to the wallet by this call.
  final bool alreadyProcessed;

  /// The backend's `paymentStatus` (`VERIFIED`, `REFUNDED`, ...), for logs.
  final String? paymentStatus;

  /// The wallet-history row of the credit; null until credited.
  final int? walletHistoryId;

  bool get isCredited => status == AppleIapCreditStatus.credited;

  /// Parses a verify / status / retry response body: verify and retry `200`
  /// are a flat object, status `200` and `409` wrap it under `data`.
  ///
  /// Credited only when `walletCreditStatus == CREDITED`, `paymentStatus`
  /// is `VERIFIED` (or absent) and the root `success` is not false. A
  /// `REFUNDED` / `REVOKED` payment status overrides everything, and
  /// `requiresSupport: true` on a not-credited transaction means review.
  static AppleIapWalletVerificationResult fromBody(
    Map<String, dynamic> body, {
    required String fallbackTransactionId,
  }) {
    final data = body['data'] is Map<String, dynamic>
        ? body['data'] as Map<String, dynamic>
        : const <String, dynamic>{};
    dynamic value(String key) => data[key] ?? body[key];

    String? normalized(dynamic raw) {
      final text = raw?.toString().trim().toUpperCase().replaceAll(
                RegExp(r'[\s-]+'),
                '_',
              ) ??
          '';
      return text.isEmpty ? null : text;
    }

    final rawStatus = normalized(value('walletCreditStatus'));
    final paymentStatus = normalized(value('paymentStatus'));
    final otherStatuses = {
      for (final key in const [
        'paymentStatus',
        'status',
        'transactionStatus',
        'appleStatus',
      ])
        normalized(value(key)),
      rawStatus,
    };
    AppleIapCreditStatus? status;
    if (otherStatuses.contains('REVOKED')) {
      status = AppleIapCreditStatus.revoked;
    } else if (otherStatuses.contains('REFUNDED')) {
      status = AppleIapCreditStatus.refunded;
    } else if (rawStatus != null) {
      status = switch (rawStatus) {
        'CREDITED' => AppleIapCreditStatus.credited,
        'CREDIT_PENDING' => AppleIapCreditStatus.creditPending,
        'MANUAL_REVIEW_REQUIRED' => AppleIapCreditStatus.manualReview,
        'NOT_CREDITED' => AppleIapCreditStatus.notCredited,
        _ => AppleIapCreditStatus.unknown,
      };
    }
    if (status == AppleIapCreditStatus.credited &&
        ((paymentStatus != null && paymentStatus != 'VERIFIED') ||
            body['success'] == false)) {
      // Never an active credit: e.g. a 409 view or a review payment state.
      status = AppleIapCreditStatus.manualReview;
    }
    if (status != AppleIapCreditStatus.credited &&
        value('requiresSupport') == true &&
        status != AppleIapCreditStatus.refunded &&
        status != AppleIapCreditStatus.revoked) {
      status = AppleIapCreditStatus.manualReview;
    }

    final transactionId =
        (value('transactionId') ?? value('transaction_id'))?.toString().trim();
    return AppleIapWalletVerificationResult(
      status: status,
      rawStatus: rawStatus,
      message: body['message']?.toString() ?? '',
      walletBalance: _asDouble(value('walletBalance') ?? value('balance')),
      creditedAmount: _asDouble(value('creditedAmount')),
      requestedAmount: _asDouble(value('requestedAmount')),
      transactionId: transactionId == null || transactionId.isEmpty
          ? fallbackTransactionId
          : transactionId,
      // `duplicate` is the backend's name; `alreadyProcessed` kept for
      // compatibility.
      alreadyProcessed:
          value('duplicate') == true || value('alreadyProcessed') == true,
      paymentStatus: paymentStatus,
      walletHistoryId: _asInt(value('walletHistoryId')),
    );
  }
}

/// A failed Apple IAP backend call, classified for retry decisions.
/// [message] may contain backend text and is for logs, not for users.
class AppleIapVerificationException implements Exception {
  const AppleIapVerificationException(
    this.message, {
    required this.reason,
    required this.isTransient,
    this.statusCode,
  });

  final String message;
  final String reason;
  final bool isTransient;
  final int? statusCode;

  /// The transaction belongs to a different Filmytell account.
  bool get isForbidden => statusCode == 403;

  /// The backend does not know this transaction (yet).
  bool get isNotFound => statusCode == 404;

  @override
  String toString() => message;
}

/// `POST api/apple-iap/account-token` failed or returned no valid UUID.
class AppleIapAccountTokenException implements Exception {
  const AppleIapAccountTokenException(this.reason);

  final String reason;

  @override
  String toString() => 'AppleIapAccountTokenException($reason)';
}

final RegExp _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

class WalletService {
  WalletService({
    ApiHelper? apiHelper,
    LocalSharePreferences? preferences,
  })  : _apiHelper = apiHelper ?? ApiHelper(),
        _preferences =
            preferences ?? LocalSharePreferences.localSharePreferences;

  final ApiHelper _apiHelper;
  final LocalSharePreferences _preferences;

  /// Apple IAP request timeouts. A timeout is always temporary: the payment
  /// stays pending and is re-checked (never reported as failed). The status
  /// GET uses [ApiHelper.getApi]'s 10 s timeout.
  static const Duration appleAccountTokenTimeout = Duration(seconds: 15);
  static const Duration appleVerifyTimeout = Duration(seconds: 15);
  static const Duration appleRetryTimeout = Duration(seconds: 15);

  Future<User?> _getUser() => _preferences.getUser();

  Future<GetWalletAmountResponse> getBalance() async {
    final user = await _getUser();
    if (user?.id == null) {
      throw Exception('User not found');
    }

    final response = await _apiHelper
        .getApi(ApiConstant.getWalletBalanceByUserId(user!.id!));
    _throwIfHttpError(response, 'wallet_balance');
    return _parse(
      () => GetWalletAmountResponse.fromJson(
        jsonDecode(response.body) as Map<String, dynamic>,
      ),
      'wallet_balance',
    );
  }

  Future<WalletHistory> getTransactionHistory() async {
    final user = await _getUser();
    if (user?.id == null) {
      throw Exception('User not found');
    }

    // Primary history endpoint, with the older one as a fallback (iOS).
    var response =
        await _apiHelper.getApi(ApiConstant.walletHistory(user!.id!));
    if (response.statusCode != 200) {
      response = await _apiHelper.getApi(ApiConstant.walletHistoryV2(user.id!));
    }
    _throwIfHttpError(response, 'wallet_history');
    return _parse(
      () => WalletHistory.fromJson(
        jsonDecode(response.body) as Map<String, dynamic>,
      ),
      'wallet_history',
    );
  }

  Future<WithdrawAmountresponse> deductAmount({
    required double amount,
    required contentId,
  }) async {
    final user = await _getUser();
    if (user?.id == null) {
      throw Exception('User not found');
    }

    final url =
        ApiConstant.withdrawMoneyFromWallet(user!.id!, amount, contentId);
    final stopwatch = Stopwatch()..start();
    MovieWalletPurchaseLog.request(
      step: 'WALLET_DEDUCT',
      method: 'POST',
      url: url,
      headers: await _apiHelper.headersForDiagnostics(),
    );
    final dynamic response;
    try {
      response = await _apiHelper.postApi(url);
    } catch (error, stackTrace) {
      MovieWalletPurchaseLog.exception(
        step: 'WALLET_DEDUCT',
        error: error,
        stackTrace: stackTrace,
        elapsed: stopwatch.elapsed,
      );
      rethrow;
    }
    MovieWalletPurchaseLog.response(
      step: 'WALLET_DEDUCT',
      statusCode: response.statusCode as int,
      body: response.body.toString(),
      elapsed: stopwatch.elapsed,
    );
    if (response.statusCode != 200) {
      // Keep the backend's own reason (e.g. insufficient balance).
      throw Exception(ApiErrors.extractMessage(response.body.toString()) ??
          'Failed to deduct wallet amount');
    }

    final parsed = WithdrawAmountresponse.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
    if (parsed.success != true) {
      throw Exception(parsed.message ?? 'Wallet deduction failed');
    }

    return parsed;
  }

  // ---------------------------------------------------------------------------
  // Apple In-App Purchase (iOS)
  // ---------------------------------------------------------------------------

  /// `POST api/apple-iap/account-token`: the UUID to pass to StoreKit as
  /// `appAccountToken` for the signed-in user's next purchase.
  Future<String> fetchAppleAccountToken() async {
    final response = await _apiHelper
        .postApiWithBody(ApiConstant.appleIapAccountToken, const {})
        .timeout(appleAccountTokenTimeout);
    final statusCode = response.statusCode as int;
    if (statusCode < 200 || statusCode >= 300) {
      throw AppleIapAccountTokenException('http_$statusCode');
    }
    final body = _decodeBody(response.body as String);
    final data = body['data'] is Map<String, dynamic>
        ? body['data'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final token =
        (data['appAccountToken'] ?? body['appAccountToken'])?.toString().trim();
    if (token == null || !_uuidPattern.hasMatch(token)) {
      throw const AppleIapAccountTokenException('invalid_token');
    }
    return token.toLowerCase();
  }

  /// `POST api/apple/verify`. The backend verifies the StoreKit 2 signed
  /// transaction with Apple and credits the wallet from its own
  /// product-to-amount map: no amount or user ID is sent.
  Future<AppleIapWalletVerificationResult> verifyAppleIapPurchase({
    required String productId,
    required String transactionId,
    String? signedTransactionInfo,
    String? receiptData,
  }) async {
    final response = await _apiHelper.postApiWithBody(
      ApiConstant.appleVerify,
      {
        'platform': 'IOS',
        'productId': productId,
        // Both spellings: the published spec uses `transactionId`, the
        // Swagger DTO (AppleIapWalletPurchaseRequest) `transaction_id`.
        // Always strings: Apple IDs exceed JavaScript's safe integer range.
        'transactionId': transactionId,
        'transaction_id': transactionId,
        // The original StoreKit JWS, never logged or stored.
        if (signedTransactionInfo != null && signedTransactionInfo.isNotEmpty)
          'signedTransactionInfo': signedTransactionInfo,
        // Legacy app receipt: only when already on the device.
        if (receiptData != null && receiptData.isNotEmpty)
          'verificationData': receiptData,
      },
    ).timeout(appleVerifyTimeout);
    return _creditResult(response, transactionId);
  }

  /// `GET api/apple-iap/transactions/{transactionId}`.
  Future<AppleIapWalletVerificationResult> getAppleIapTransactionStatus(
    String transactionId,
  ) async {
    final response = await _apiHelper
        .getApi(ApiConstant.appleIapTransactionStatus(transactionId));
    return _creditResult(response, transactionId);
  }

  /// `POST api/apple-iap/transactions/{transactionId}/retry`: asks the backend
  /// to retry a pending credit, or to look up a transaction it has not seen
  /// (`?environment=Sandbox` only for a Sandbox transaction).
  Future<AppleIapWalletVerificationResult> retryAppleIapTransaction(
    String transactionId, {
    String? environment,
  }) async {
    final response = await _apiHelper
        .postApiWithBody(
          ApiConstant.appleIapTransactionRetry(
            transactionId,
            environment: environment,
          ),
          const {},
        )
        .timeout(appleRetryTimeout);
    return _creditResult(response, transactionId);
  }

  Map<String, dynamic> _decodeBody(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
    } on FormatException {
      // e.g. an HTML error page from a proxy
    }
    return <String, dynamic>{};
  }

  /// Classifies an Apple endpoint response. Network errors (SocketException,
  /// ClientException, TimeoutException) propagate and are retried.
  AppleIapWalletVerificationResult _creditResult(
    dynamic response,
    String transactionId,
  ) {
    final statusCode = response.statusCode as int;
    final body = _decodeBody(response.body as String);
    final data = body['data'];
    if (statusCode == 409 &&
        data is Map<String, dynamic> &&
        data['walletCreditStatus'] != null) {
      // A known transaction without an active credit (closed, refunded,
      // revoked or under review): read its state; never a credit.
      final result = AppleIapWalletVerificationResult.fromBody(
        body,
        fallbackTransactionId: transactionId,
      );
      if (result.transactionId != transactionId) {
        throw AppleIapVerificationException(
          'Apple response was for a different transaction',
          statusCode: statusCode,
          reason: 'transaction_mismatch',
          isTransient: false,
        );
      }
      return result;
    }
    if (statusCode < 200 || statusCode >= 300) {
      // 400: rejected. 403: another account's transaction. 404: unknown to
      // the backend (yet). 401/408/429/5xx: temporary. Other 4xx: rejected.
      final transient = statusCode >= 500 ||
          statusCode == 401 ||
          statusCode == 404 ||
          statusCode == 408 ||
          statusCode == 429;
      throw AppleIapVerificationException(
        body['message']?.toString() ?? 'Apple purchase request failed',
        statusCode: statusCode,
        reason: 'http_$statusCode',
        isTransient: transient,
      );
    }
    final result = AppleIapWalletVerificationResult.fromBody(
      body,
      fallbackTransactionId: transactionId,
    );
    if (result.transactionId != transactionId) {
      throw AppleIapVerificationException(
        'Apple response was for a different transaction',
        statusCode: statusCode,
        reason: 'transaction_mismatch',
        isTransient: false,
      );
    }
    return result;
  }

  /// Non-200 (any status) as an [ApiException] with the backend's message.
  static void _throwIfHttpError(dynamic response, String source) {
    if (response.statusCode != 200) {
      throw ApiException(
        ApiErrors.fromResponse(response as http.Response, source: source) ??
            ApiFailure(
                kind: ApiErrors.kindForStatus(response.statusCode),
                statusCode: response.statusCode),
      );
    }
  }

  /// Malformed or unexpected JSON is an invalid response, not a crash.
  static T _parse<T>(T Function() parse, String source) {
    try {
      return parse();
    } catch (error) {
      throw ApiException(ApiErrors.fromException(
          error is FormatException ? error : FormatException('$error'),
          source: source));
    }
  }

  Future<Map<String, Object>> refreshWalletSnapshot() async {
    try {
      final balanceResponse = await getBalance();
      if (balanceResponse.success != true ||
          balanceResponse.data?.balance == null) {
        // Never replace a known balance with 0 from an unusable answer.
        return {
          'success': false,
          'message': balanceResponse.message ??
              appL10n().apiErrInvalidResponse,
        };
      }
      WalletHistory? historyResponse;
      Object? historyError;

      try {
        historyResponse = await getTransactionHistory();
        if (historyResponse.success != true || historyResponse.data == null) {
          historyError = historyResponse.message ?? 'unusable history';
        }
      } catch (error) {
        historyError = error;
      }

      return {
        'success': true,
        'wallet': balanceResponse.data ?? Wallet(),
        'balance': balanceResponse.data?.balance ?? 0.0,
        'transactions': historyResponse?.data ?? <Transactions>[],
        'historyUpdated': historyError == null,
        'message': historyError == null
            ? appL10n().msgWalletRefreshedSuccessfully
            : appL10n().sysWalletBalanceUpdatedHistoryPending,
      };
    } catch (error) {
      return {
        'success': false,
        'message': ApiException.failureOf(error, source: 'wallet_refresh')
            .message(appL10n()),
      };
    }
  }
}

int? _asInt(dynamic value) {
  if (value == null) return null;
  if (value is num) return value.toInt();
  return int.tryParse(value.toString());
}

double? _asDouble(dynamic value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString());
}

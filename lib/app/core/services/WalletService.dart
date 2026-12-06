import 'dart:convert';

import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/services/wallet_platform.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/data/models/response/addWalletResponse.dart';
import 'package:ott/data/models/response/getWalletAmount.dart';
import 'package:ott/data/models/response/walletHistory.dart';
import 'package:ott/data/models/response/withdrawAmountResponse.dart';
import 'package:ott/data/models/user.dart';
import 'package:ott/app/core/utils/app_l10n.dart';
import 'package:ott/app/core/utils/movie_wallet_purchase_log.dart';

class AppleIapWalletVerificationResult {
  const AppleIapWalletVerificationResult({
    required this.success,
    required this.message,
    this.walletBalance,
    this.creditedAmount,
    this.requestedAmount,
    this.deductionAmount,
    this.deductionPercentage,
    this.deductionReason,
    this.operatingSystem,
    this.paymentGateway,
    this.settlementType,
    this.transactionId,
    this.alreadyProcessed = false,
  });

  final bool success;
  final String message;
  final double? walletBalance;
  final double? creditedAmount;
  final double? requestedAmount;
  final double? deductionAmount;
  final double? deductionPercentage;
  final String? deductionReason;
  final String? operatingSystem;
  final String? paymentGateway;
  final String? settlementType;
  final String? transactionId;

  /// The backend had already credited this transaction earlier (idempotent
  /// replay); nothing new was added to the wallet by this call.
  final bool alreadyProcessed;
}

/// A failed Apple IAP verification call, classified for retry decisions.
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

  @override
  String toString() => message;
}

class WalletService {
  WalletService({
    ApiHelper? apiHelper,
    LocalSharePreferences? preferences,
  })  : _apiHelper = apiHelper ?? ApiHelper(),
        _preferences =
            preferences ?? LocalSharePreferences.localSharePreferences;

  final ApiHelper _apiHelper;
  final LocalSharePreferences _preferences;

  Future<User?> _getUser() => _preferences.getUser();

  Future<GetWalletAmountResponse> getBalance() async {
    final user = await _getUser();
    if (user?.id == null) {
      throw Exception('User not found');
    }

    final response = await _apiHelper
        .getApi(ApiConstant.getWalletBalanceByUserId(user!.id!));
    if (response.statusCode != 200) {
      throw Exception('Failed to fetch wallet balance');
    }

    return GetWalletAmountResponse.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  Future<AddWalletAmountResponse> addWalletAmount(double amount) async {
    if (WalletPlatform.isIOS) {
      throw StateError(
        'Direct wallet recharge is unavailable on iOS. Use Apple In-App Purchase.',
      );
    }

    final user = await _getUser();
    if (user?.id == null) {
      throw Exception('User not found');
    }

    final body = <String, dynamic>{
      'amount': amount,
      'userId': user!.id,
      //"operatingSystem": "IOS"
    };
    final operatingSystem = WalletPlatform.operatingSystem;
    if (operatingSystem != null) {
      //body['operatingSystem'] = operatingSystem;
    }

    final response = await _apiHelper.postApiWithBody(
      ApiConstant.addMoneyToWallet,
      body,
    );
    if (response.statusCode != 200) {
      throw Exception('Failed to add wallet amount');
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('Wallet credit returned an invalid response');
    }

    return AddWalletAmountResponse.fromJson(decoded);
  }

  Future<WalletHistory> getTransactionHistory() async {
    final user = await _getUser();
    if (user?.id == null) {
      throw Exception('User not found');
    }

    var response =
        await _apiHelper.getApi(ApiConstant.walletHistory(user!.id!));
    if (response.statusCode != 200) {
      response = await _apiHelper.getApi(ApiConstant.walletHistoryV2(user.id!));
    }
    if (response.statusCode != 200) {
      throw Exception('Failed to fetch wallet history');
    }

    return WalletHistory.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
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
      throw Exception('Failed to deduct wallet amount');
    }

    final parsed = WithdrawAmountresponse.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
    if (parsed.success != true) {
      throw Exception(parsed.message ?? 'Wallet deduction failed');
    }

    return parsed;
  }

  Future<AppleIapWalletVerificationResult> verifyAppleIapPurchase({
    required String productId,
    required String transactionId,
    required int walletAmount,
    required String receiptData,
    String? signedTransactionInfo,
  }) async {
    final user = await _getUser();
    if (user?.id == null) {
      throw const AppleIapVerificationException(
        'User not found',
        reason: 'no_user',
        isTransient: true,
      );
    }

    // Request contract unchanged. Network errors (SocketException,
    // ClientException, TimeoutException) propagate and are retried.
    final response = await _apiHelper.postApiWithBody(
      ApiConstant.verifyAppleIapPurchase,
      {
        'userId': user!.id,
        'platform': 'IOS',
        'productId': productId,
        'transaction_id': transactionId,
        'verificationData': receiptData,
        // StoreKit 2 signed transaction (JWS) for this purchase, a field of
        // the backend's AppleIapWalletPurchaseRequest. Sent with the receipt,
        // never instead of it, and never logged.
        if (signedTransactionInfo != null && signedTransactionInfo.isNotEmpty)
          'signedTransactionInfo': signedTransactionInfo,
      },
    ).timeout(const Duration(seconds: 30));

    Object? responseBody;
    try {
      responseBody = jsonDecode(response.body);
    } on FormatException {
      responseBody = null; // e.g. an HTML error page from a proxy
    }
    final body = responseBody is Map<String, dynamic>
        ? responseBody
        : <String, dynamic>{};

    final statusCode = response.statusCode as int;
    if (statusCode != 200) {
      // Server errors, throttling and an expired session are temporary: the
      // transaction stays unfinished and is retried. Other 4xx responses are
      // treated as a rejection.
      final transient = statusCode >= 500 ||
          statusCode == 401 ||
          statusCode == 403 ||
          statusCode == 408 ||
          statusCode == 429;
      throw AppleIapVerificationException(
        body['message']?.toString() ?? 'Apple purchase verification failed',
        statusCode: statusCode,
        reason: 'http_$statusCode',
        isTransient: transient,
      );
    }

    final data = body['data'] is Map<String, dynamic>
        ? body['data'] as Map<String, dynamic>
        : <String, dynamic>{};
    // Never interpret an ambiguous 200 response as a verified purchase.
    final success = body['success'] == true || data['success'] == true;
    final creditedAmount =
        _asDouble(body['creditedAmount'] ?? data['creditedAmount']);
    final requestedAmount =
        _asDouble(body['requestedAmount'] ?? data['requestedAmount']) ??
            walletAmount.toDouble();
    final deductionAmount = _asDouble(
          body['deductionAmount'] ?? data['deductionAmount'],
        ) ??
        (creditedAmount == null ? null : requestedAmount - creditedAmount);
    final result = AppleIapWalletVerificationResult(
      success: success,
      message: body['message']?.toString() ??
          (success
              ? 'Wallet credited successfully'
              : 'Apple purchase verification failed'),
      walletBalance: _asDouble(
        body['walletBalance'] ??
            body['balance'] ??
            (body['data'] is Map<String, dynamic>
                ? (body['data'] as Map<String, dynamic>)['balance']
                : null),
      ),
      // Only what the backend reports: it may deduct Apple charges, so the
      // pack price is not assumed to be the credited amount.
      creditedAmount: creditedAmount,
      requestedAmount: requestedAmount,
      deductionAmount: deductionAmount,
      deductionPercentage: _asDouble(
            body['deductionPercentage'] ?? data['deductionPercentage'],
          ) ??
          (deductionAmount == null || requestedAmount <= 0
              ? null
              : (deductionAmount / requestedAmount) * 100),
      deductionReason:
          (body['deductionReason'] ?? data['deductionReason'])?.toString() ??
              'iOS payment gateway charges',
      operatingSystem:
          (body['operatingSystem'] ?? data['operatingSystem'])?.toString() ??
              'IOS',
      paymentGateway:
          (body['paymentGateway'] ?? data['paymentGateway'])?.toString() ??
              'APPLE',
      settlementType:
          (body['settlementType'] ?? data['settlementType'])?.toString() ??
              'MONTHLY',
      transactionId: (body['transactionId'] ??
              body['transaction_id'] ??
              data['transactionId'] ??
              data['transaction_id'] ??
              transactionId)
          .toString(),
      alreadyProcessed: body['alreadyProcessed'] == true ||
          data['alreadyProcessed'] == true,
    );

    if (!result.success) {
      throw AppleIapVerificationException(
        result.message,
        statusCode: statusCode,
        reason: 'not_verified',
        isTransient: false,
      );
    }
    if (result.transactionId != transactionId) {
      throw AppleIapVerificationException(
        'Apple verification returned a different transaction',
        statusCode: statusCode,
        reason: 'transaction_mismatch',
        isTransient: false,
      );
    }

    return result;
  }

  Future<Map<String, Object>> refreshWalletSnapshot() async {
    try {
      final balanceResponse = await getBalance();
      WalletHistory? historyResponse;
      Object? historyError;

      try {
        historyResponse = await getTransactionHistory();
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
        'message': error.toString(),
      };
    }
  }
}

double? _asDouble(dynamic value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString());
}

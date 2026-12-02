import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';

import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/payment/razorpay/wallet_api_debug_log.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/data/models/response/getWalletAmount.dart';
import 'package:ott/data/models/response/walletHistory.dart';
import 'package:ott/data/models/response/withdrawAmountResponse.dart';
import 'package:ott/data/models/user.dart';
import 'package:ott/app/core/utils/app_l10n.dart';
import 'package:ott/app/core/utils/movie_wallet_purchase_log.dart';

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

  /// [ApiHelper.getApi] with a debug-console log of the exchange (debug
  /// builds only; the token is masked). Behaviour is unchanged.
  Future<dynamic> _loggedGet(String apiName, String url) async {
    if (!kDebugMode) return _apiHelper.getApi(url);
    final requestedAt = DateTime.now();
    Map<String, String> headers = const {};
    try {
      headers = await _apiHelper.headersForDiagnostics();
    } catch (_) {}
    final stopwatch = Stopwatch()..start();
    try {
      final response = await _apiHelper.getApi(url);
      WalletApiDebugLog.exchange(
        apiName: apiName,
        method: 'GET',
        url: url,
        requestedAt: requestedAt,
        requestHeaders: headers,
        response: response is http.Response ? response : null,
        elapsed: stopwatch.elapsed,
      );
      return response;
    } catch (error) {
      WalletApiDebugLog.exchange(
        apiName: apiName,
        method: 'GET',
        url: url,
        requestedAt: requestedAt,
        requestHeaders: headers,
        elapsed: stopwatch.elapsed,
        exception: error,
      );
      rethrow;
    }
  }

  Future<GetWalletAmountResponse> getBalance() async {
    final user = await _getUser();
    if (user?.id == null) {
      throw Exception('User not found');
    }

    final response = await _loggedGet(
      'Wallet balance',
      ApiConstant.getWalletBalanceByUserId(user!.id!),
    );
    if (response.statusCode != 200) {
      throw Exception('Failed to fetch wallet balance');
    }

    return GetWalletAmountResponse.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  Future<WalletHistory> getTransactionHistory() async {
    final user = await _getUser();
    if (user?.id == null) {
      throw Exception('User not found');
    }

    final response = await _loggedGet(
      'Transaction history',
      ApiConstant.walletHistory(user!.id!),
    );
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

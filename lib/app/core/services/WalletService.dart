import 'dart:convert';

import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_helper.dart';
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

  Future<WalletHistory> getTransactionHistory() async {
    final user = await _getUser();
    if (user?.id == null) {
      throw Exception('User not found');
    }

    final primaryUrl = ApiConstant.walletHistory(user!.id!);
    final response = await _apiHelper.getApi(primaryUrl);
    if (response.statusCode == 200) {
      return WalletHistory.fromJson(
        jsonDecode(response.body) as Map<String, dynamic>,
      );
    }

    // Fallback if query parameter or alternative route is expected
    final fallbackUrl =
        "${ApiConstant.baseUrl}api/walletHistory/user?userId=${user.id}";
    final fallbackResponse = await _apiHelper.getApi(fallbackUrl);
    if (fallbackResponse.statusCode == 200) {
      return WalletHistory.fromJson(
        jsonDecode(fallbackResponse.body) as Map<String, dynamic>,
      );
    }

    throw Exception('Failed to fetch wallet history (Status: ${response.statusCode})');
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

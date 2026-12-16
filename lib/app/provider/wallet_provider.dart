import 'package:flutter/cupertino.dart';
import 'package:ott/data/models/response/getWalletAmount.dart';
import 'package:ott/data/models/response/walletHistory.dart';

import '../core/services/WalletService.dart';
import 'baseProvider.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/utils/app_l10n.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';

class WalletProvider extends BaseProvider {
  WalletProvider({
    WalletService? walletService,
    List<Duration>? balanceRefreshDelays,
    Future<int?> Function()? currentUserId,
  })  : _walletService = walletService ?? WalletService(),
        _currentUserId = currentUserId ??
            (() async =>
                (await LocalSharePreferences.localSharePreferences.getUser())
                    ?.id),
        _balanceRefreshDelays = balanceRefreshDelays ??
            const [
              Duration(seconds: 2),
              Duration(seconds: 3),
              Duration(seconds: 5),
            ];

  final WalletService _walletService;
  final Future<int?> Function() _currentUserId;

  /// The customer the loaded balance/history belong to. The provider is
  /// app-wide and outlives a logout, so data of another account is dropped
  /// (never shown, never labelled "last updated") when the customer changes.
  int? _dataUserId;

  Future<void> _dropOtherAccountData() async {
    final int? userId;
    try {
      userId = await _currentUserId();
    } catch (_) {
      return;
    }
    if (userId == _dataUserId) return;
    _dataUserId = userId;
    _walletBalance = 0.0;
    _wallet = Wallet();
    _balanceLoaded = false;
    _balanceError = null;
    _transactionHistory = [];
    _filteredTransactionHistory = [];
    _historyLoaded = false;
    _historyError = null;
  }
  final List<Duration> _balanceRefreshDelays;
  double _walletBalance = 0.0;
  List<Transactions> _transactionHistory = [];

  double get walletBalance => _walletBalance;

  // Request state per API (independent: one failing never hides the other).
  bool _isBalanceLoading = false;
  bool _balanceLoaded = false;
  ApiFailure? _balanceError;
  bool _isHistoryLoading = false;
  bool _historyLoaded = false;
  ApiFailure? _historyError;

  /// A balance request is running.
  bool get isBalanceLoading => _isBalanceLoading;

  /// At least one balance response succeeded ([walletBalance] is real).
  bool get balanceLoaded => _balanceLoaded;

  /// Last balance request failed; the previous balance (if any) is kept.
  ApiFailure? get balanceError => _balanceError;

  bool get isHistoryLoading => _isHistoryLoading;

  /// At least one history response succeeded: an empty list is genuine.
  bool get historyLoaded => _historyLoaded;

  /// Last history request failed; previously loaded items are kept.
  ApiFailure? get historyError => _historyError;

  List<Transactions> get transactionHistory => _transactionHistory;

  bool _isAddingBalance = false;
  bool _isDeductingBalance = false;

  bool get isAddingBalance => _isAddingBalance;
  bool get isDeductingBalance => _isDeductingBalance;

  List<Transactions> _filteredTransactionHistory = [];

  List<Transactions> get filteredTransactionHistory =>
      _filteredTransactionHistory;

  TextEditingController amountController = TextEditingController();

  TextEditingController referController = TextEditingController();

  Future<Map<String, Object>> refreshWalletData() async {
    await _dropOtherAccountData();
    final result = await _walletService.refreshWalletSnapshot();
    if (result['success'] == true) {
      _wallet = result['wallet'] as Wallet;
      _walletBalance = (result['balance'] as num).toDouble();
      _balanceLoaded = true;
      _balanceError = null;
      if (result['historyUpdated'] != false) {
        _transactionHistory = List<Transactions>.from(
            result['transactions'] as List<Transactions>);
        _filteredTransactionHistory =
            List<Transactions>.from(_transactionHistory);
        _historyLoaded = true;
        _historyError = null;
      }
      notifyListeners();
      return {
        'success': true,
        'message': result['message']?.toString() ??
            appL10n().msgWalletRefreshedSuccessfully,
      };
    }

    return {
      'success': false,
      'message':
          result['message']?.toString() ?? appL10n().msgFailedToRefreshWallet,
    };
  }

  /// Called after the backend confirmed this recharge's wallet credit
  /// (recharge-status `walletCreditStatus == CREDITED`). Only reloads the
  /// balance and history from the backend: the app never credits the wallet
  /// itself and never infers a credit from a balance change.
  Future<Map<String, Object>> onPaymentVerified() async {
    if (_isAddingBalance) {
      return {'success': false, 'message': appL10n().msgRechargeInProgress};
    }

    _isAddingBalance = true;
    notifyListeners();

    try {
      var result = await refreshWalletData();
      for (final delay in _balanceRefreshDelays) {
        if (result['success'] == true) break;
        await Future.delayed(delay);
        result = await refreshWalletData();
      }
      return {
        // The credit is already confirmed by the backend; a failed refresh
        // only means the balance on screen is not up to date yet.
        'success': true,
        'message': result['success'] == true
            ? appL10n().walletRechargedSuccessfully
            : appL10n().msgWalletBalanceNotUpdatedYet,
      };
    } finally {
      _isAddingBalance = false;
      notifyListeners();
    }
  }

  Future<Map<String, Object>> deductBalance(
      double amount, int contentId) async {
    if (_isDeductingBalance) {
      return {'success': false, 'message': appL10n().msgPaymentInProgress};
    }

    _isDeductingBalance = true;
    notifyListeners();

    try {
      final withdrawAmountresponse = await _walletService.deductAmount(
        amount: amount,
        contentId: contentId,
      );

      _walletBalance =
          withdrawAmountresponse.data?.newBalance ?? _walletBalance;
      await getTransactionHistory();
      notifyListeners();
      return {
        'success': true,
        'message':
            withdrawAmountresponse.message ?? appL10n().msgPaymentSuccessful
      };
    } catch (error) {
      return {
        'success': false,
        'message': _cleanWalletError(error),
      };
    } finally {
      _isDeductingBalance = false;
      notifyListeners();
    }
  }

  String _cleanWalletError(Object error) {
    // Network/parse failures: a classified message, never raw exception text.
    final kind = ApiErrors.kindForException(error);
    if (kind != ApiErrorKind.unexpected) {
      return ApiErrors.fallbackMessage(kind, appL10n());
    }
    final message = error.toString().replaceFirst('Exception: ', '');
    final normalized = message.toLowerCase();
    if (normalized.contains('transactionrequiredexception') ||
        normalized.contains('no entitymanager with actual transaction') ||
        normalized.contains("cannot reliably process 'remove' call") ||
        normalized.contains('nested exception is javax.persistence')) {
      return appL10n().msgWalletPaymentNotCompleted;
    }
    if (message.trim().isEmpty) {
      return appL10n().msgWalletPaymentFailed;
    }
    return message;
  }

  Wallet _wallet = Wallet();
  Wallet get wallet => _wallet;

  Future<Map<String, Object>> getTransactionHistory() async {
    // No notification here: callers may run this during build. The UI
    // treats "not loaded yet and no error" as loading.
    _isHistoryLoading = true;
    try {
      await _dropOtherAccountData();
      final walletHistory = await _walletService.getTransactionHistory();
      // Replace the list only after a usable answer: a failed refresh keeps
      // the history already on screen.
      if (walletHistory.success == true && walletHistory.data != null) {
        _historyError = null;
        _transactionHistory = walletHistory.data!;
        _filteredTransactionHistory = List.from(_transactionHistory);
        _historyLoaded = true;
        return {
          'success': true,
          'message': walletHistory.message ?? '',
        };
      }
      final failure = ApiFailure(
        kind: walletHistory.success == true
            ? ApiErrorKind.invalidResponse
            : ApiErrorKind.businessFailure,
        backendMessage: ApiErrors.safeMessage(walletHistory.message),
      );
      _historyError = failure;
      return {'success': false, 'message': failure.message(appL10n())};
    } catch (error) {
      final failure = ApiException.failureOf(error, source: 'wallet_history');
      _historyError = failure;
      return {'success': false, 'message': failure.message(appL10n())};
    } finally {
      _isHistoryLoading = false;
      notifyListeners();
    }
  }

  Future<Map<String, Object>> getBalance() async {
    _isBalanceLoading = true;
    try {
      await _dropOtherAccountData();
      final response = await _walletService.getBalance();
      final balance = response.data?.balance;
      if (response.success == true && balance != null) {
        _balanceError = null;
        _wallet = response.data!;
        _walletBalance = balance;
        _balanceLoaded = true;
        return {'success': true, 'message': response.message ?? ''};
      }
      // Never show ₹0 for a balance the backend did not return.
      final failure = ApiFailure(
        kind: response.success == true
            ? ApiErrorKind.invalidResponse
            : ApiErrorKind.businessFailure,
        backendMessage: ApiErrors.safeMessage(response.message),
      );
      _balanceError = failure;
      return {'success': false, 'message': failure.message(appL10n())};
    } catch (error) {
      final failure = ApiException.failureOf(error, source: 'wallet_balance');
      _balanceError = failure;
      return {'success': false, 'message': failure.message(appL10n())};
    } finally {
      _isBalanceLoading = false;
      notifyListeners();
    }
  }

  /// Try Again after a failed balance load: shows the loader immediately
  /// (called from a tap, never during build) and repeats only that request.
  Future<Map<String, Object>> retryBalance() {
    _balanceError = null;
    notifyListeners();
    return getBalance();
  }

  /// Try Again after a failed history load (only that request).
  Future<Map<String, Object>> retryHistory() {
    _historyError = null;
    notifyListeners();
    return getTransactionHistory();
  }

  /// Logout (TV: the next person on a shared TV must never see the previous
  /// account's balance or history, not even until the next refresh).
  void clear() {
    _dataUserId = null;
    _walletBalance = 0.0;
    _wallet = Wallet();
    _balanceLoaded = false;
    _balanceError = null;
    _isBalanceLoading = false;
    _transactionHistory = [];
    _filteredTransactionHistory = [];
    _historyLoaded = false;
    _historyError = null;
    _isHistoryLoading = false;
    _isAddingBalance = false;
    _isDeductingBalance = false;
    amountController.clear();
    referController.clear();
    notifyListeners();
  }

  void resetTransactionFilters() {
    _filteredTransactionHistory.clear();
    _filteredTransactionHistory = List.from(_transactionHistory);
    notifyListeners();
  }
}

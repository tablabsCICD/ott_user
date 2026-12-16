import 'package:flutter/cupertino.dart';
import 'package:ott/data/models/response/getWalletAmount.dart';
import 'package:ott/data/models/response/walletHistory.dart';

import '../core/services/WalletService.dart';
import 'baseProvider.dart';
import 'package:ott/app/core/utils/app_l10n.dart';

class WalletProvider extends BaseProvider {
  WalletProvider({
    WalletService? walletService,
    List<Duration>? balanceRefreshDelays,
  })  : _walletService = walletService ?? WalletService(),
        _balanceRefreshDelays = balanceRefreshDelays ??
            const [
              Duration(seconds: 2),
              Duration(seconds: 3),
              Duration(seconds: 5),
            ];

  final WalletService _walletService;
  final List<Duration> _balanceRefreshDelays;
  double _walletBalance = 0.0;
  List<Transactions> _transactionHistory = [];

  double get walletBalance => _walletBalance;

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
    final result = await _walletService.refreshWalletSnapshot();
    if (result['success'] == true) {
      _wallet = result['wallet'] as Wallet;
      _walletBalance = (result['balance'] as num).toDouble();
      if (result['historyUpdated'] != false) {
        _transactionHistory = List<Transactions>.from(
            result['transactions'] as List<Transactions>);
        _filteredTransactionHistory =
            List<Transactions>.from(_transactionHistory);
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
      debugPrint("Error: $error");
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
    try {
      final walletHistory = await _walletService.getTransactionHistory();
      _transactionHistory.clear();
      _filteredTransactionHistory.clear();
      if (walletHistory.success == true) {
        if (walletHistory.data != null) {
          _transactionHistory = walletHistory.data!;
          _filteredTransactionHistory.addAll(_transactionHistory);
          notifyListeners();
          return {'success': true, 'message': walletHistory.message!};
        } else {
          debugPrint("Empty data: ${walletHistory.message}");
          return {
            'success': false,
            'message': walletHistory.message ?? appL10n().msgNoDataReturned
          };
        }
      } else {
        debugPrint("Error: ${walletHistory.message}");
        return {
          'success': false,
          'message': walletHistory.message ?? appL10n().msgErrorInResponse
        };
      }
    } catch (error) {
      debugPrint("Wallet history error: $error");
      return {
        'success': false,
        'message': 'Failed to load transaction history: $error'
      };
    }
  }

  Future<Map<String, Object>> getBalance() async {
    try {
      final balanceResponse = await _walletService.getBalance();
      if (balanceResponse.success == true) {
        if (balanceResponse.data != null) {
          _wallet = balanceResponse.data!;
          _walletBalance = balanceResponse.data!.balance!;
          notifyListeners();
          return {'success': true, 'message': balanceResponse.message!};
        } else {
          debugPrint("Empty data: ${balanceResponse.message}");
          return {
            'success': false,
            'message': balanceResponse.message ?? appL10n().msgNoDataReturned
          };
        }
      } else {
        debugPrint("Error: ${balanceResponse.message}");
        return {
          'success': false,
          'message': balanceResponse.message ?? appL10n().msgErrorInResponse
        };
      }
    } catch (error) {
      _walletBalance = 0.0;
      debugPrint("Wallet balance error: $error");
      return {
        'success': false,
        'message': 'Failed to load wallet balance: $error'
      };
    }
  }

  void clear() {
    _walletBalance = 0.0;
    _wallet = Wallet();
    _transactionHistory.clear();
    _filteredTransactionHistory.clear();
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

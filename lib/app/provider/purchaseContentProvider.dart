import 'dart:convert';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ott/data/models/response/saveUserContent.dart';
import 'package:ott/data/models/user.dart';

import '../../data/models/content.dart';
import '../../data/models/response/purchesContentListResponse.dart';
import '../core/network/api_helper.dart';
import '../core/constant/prefrense_constant.dart';
import '../core/utils/sharepreferences.dart';
import 'baseProvider.dart';
import 'package:ott/app/core/utils/app_l10n.dart';
import 'package:ott/app/core/utils/movie_wallet_purchase_log.dart';

class PurchaseContentProvider extends BaseProvider {
  static const String _purchaseCacheKey = 'cached_purchase_content';
  final List<UserContent> _userContentList = [];
  bool _isSavingContent = false;

  List<UserContent> get userContentList => _userContentList;
  bool get isSavingContent => _isSavingContent;

  Future<Map<String, Object>> saveUserContent(
    Content content, {
    String? couponCode,
    String? orderId,
  }) async {
    if (_isSavingContent) {
      return {'success': false, 'message': appL10n().msgPurchaseInProgress};
    }

    _isSavingContent = true;
    notifyListeners();

    String apiUrl = ApiConstant.saveUserContent;

    User? user = await LocalSharePreferences.localSharePreferences.getUser();
    Map<String, dynamic> mapData = {
      "active": true,
      "contentPercentage": 0,
      "dateFrom": "",
      "dateTo": "",
      "id": 0,
      "isGifted": false,
      "movieId": content.id!,
      "price": content.price!,
      "referedBy": '',
      "status": "Paid",
      "userId": user!.id!,
      "userIdGiftFrom": 0,
      "userIdGiftTo": 0,
      if (couponCode != null && couponCode.trim().isNotEmpty)
        "couponCode": couponCode.trim().toUpperCase(),
      if (orderId != null && orderId.trim().isNotEmpty)
        "orderId": orderId.trim(),
    };

    ApiHelper apiHelper = ApiHelper();
    final stopwatch = Stopwatch()..start();

    try {
      MovieWalletPurchaseLog.request(
        step: 'SAVE_USER_CONTENT',
        method: 'POST',
        url: apiUrl,
        headers: await apiHelper.headersForDiagnostics(),
        body: mapData,
      );
      var response = await apiHelper.postApiWithBody(apiUrl, mapData);
      MovieWalletPurchaseLog.response(
        step: 'SAVE_USER_CONTENT',
        statusCode: response.statusCode,
        body: response.body.toString(),
        elapsed: stopwatch.elapsed,
      );

      final responseBody = _decodeResponseBody(response.body);
      if (response.statusCode == 200) {
        SavePurchaseContentResponse addUserResponse =
            SavePurchaseContentResponse.fromJson(responseBody);

        if (addUserResponse.success == true) {
          if (addUserResponse.data != null) {
            _userContentList.add(addUserResponse.data!.userContentPurchase!);
            await _persistPurchaseContentCache();
            notifyListeners();
            return {'success': true, 'message': addUserResponse.message!};
          } else {
            return {
              'success': false,
              'message': addUserResponse.message ?? appL10n().msgNoDataReturned
            };
          }
        } else {
          return {
            'success': false,
            'message': _cleanPurchaseError(
              addUserResponse.message ?? 'Error in response',
            ),
          };
        }
      } else {
        return {
          'success': false,
          'message': _cleanPurchaseError(
            responseBody['message']?.toString() ??
                'Purchase failed. Please try again.',
          ),
        };
      }
    } catch (error, stackTrace) {
      MovieWalletPurchaseLog.exception(
        step: 'SAVE_USER_CONTENT',
        error: error,
        stackTrace: stackTrace,
        elapsed: stopwatch.elapsed,
      );
      return {'success': false, 'message': _cleanPurchaseError(error)};
    } finally {
      _isSavingContent = false;
      notifyListeners();
    }
  }

  Map<String, dynamic> _decodeResponseBody(String body) {
    try {
      final decoded = json.decode(body);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
    } catch (_) {}

    return {};
  }

  String _cleanPurchaseError(Object error) {
    var message = error.toString().trim();
    // Only the generic `Exception: ` wrapper (thrown by callers around the
    // backend message) — not e.g. `SocketException: `.
    if (message.startsWith('Exception: ')) {
      message = message.substring('Exception: '.length).trim();
    }
    if (message.contains('Unknown duration:')) {
      return message;
    }
    if (_isServerTransactionError(message)) {
      return appL10n().billingPurchaseNotCompletedTryLater;
    }
    // Show the backend's own reason (e.g. coupon expired / already used,
    // insufficient balance, already purchased) so the user knows what to do.
    // Technical text (exceptions, stack traces, network errors) still gets
    // the generic message.
    if (_isUserFacingServerMessage(message)) {
      return message;
    }

    return appL10n().billingPurchaseFailedTryAgain;
  }

  static const List<String> _technicalErrorMarkers = [
    'exception',
    'error in response',
    'stacktrace',
    'java.',
    'javax.',
    'org.',
    'sql',
    'nullpointer',
    'failed host lookup',
    'connection',
    'timeout',
    'timed out',
    'handshake',
    '<html',
    '{',
  ];

  bool _isUserFacingServerMessage(String message) {
    if (message.isEmpty || message.length > 200) return false;
    final normalized = message.toLowerCase();
    if (normalized == 'null' || normalized == 'error') return false;
    return !_technicalErrorMarkers.any(normalized.contains);
  }

  bool _isServerTransactionError(String message) {
    final normalized = message.toLowerCase();
    return normalized.contains('transactionrequiredexception') ||
        normalized.contains('no entitymanager with actual transaction') ||
        normalized.contains("cannot reliably process 'remove' call") ||
        normalized.contains('nested exception is javax.persistence');
  }

  Future<Map<String, Object>> getPurchaseContent({
    bool isGifted = false,
    bool isExpired = false,
  }) async {
    User? user = await LocalSharePreferences.localSharePreferences.getUser();
    if (user?.id == null) {
      await _loadPurchaseContentCache();
      return {
        'success': false,
        'message': appL10n().msgUserDataNotAvailable,
      };
    }

    String apiUrl = ApiConstant.getUserContent(
      user!.id!,
      isGifted: isGifted,
      isExpired: isExpired,
    );

    ApiHelper apiHelper = ApiHelper();

    try {
      var response = await apiHelper.getApi(apiUrl);

      if (response.statusCode == 200) {
        Map<String, dynamic> responseBody = json.decode(response.body);

        // SAFELY parse the response with try-catch to catch date format issues

        try {
          PurchaseContentListResponse parsedResponse =
              PurchaseContentListResponse.fromJson(responseBody);

          if (parsedResponse.success == true) {
            if (parsedResponse.data != null &&
                parsedResponse.data!.userContent != null) {
              _userContentList.clear();
              _userContentList.addAll(parsedResponse.data!.userContent!);
              if (!isGifted && !isExpired) {
                await _persistPurchaseContentCache();
              }
              notifyListeners();

              return {
                'success': true,
                'message': parsedResponse.message ??
                    appL10n().msgDataLoadedSuccessfully
              };
            } else {
              return {
                'success': false,
                'message': parsedResponse.message ?? appL10n().msgNoDataReturned
              };
            }
          } else {
            return {
              'success': false,
              'message': parsedResponse.message ?? appL10n().msgErrorInResponse
            };
          }
        } catch (e) {
          return {'success': false, 'message': appL10n().msgErrorParsingData};
        }
      } else {
        await _loadPurchaseContentCache();
        return {
          'success': _userContentList.isNotEmpty,
          'message': _userContentList.isNotEmpty
              ? appL10n().msgLoadedCachedPurchaseContent
              : appL10n().msgSomethingWentWrongExclaim,
        };
      }
    } catch (error) {
      await _loadPurchaseContentCache();
      return {
        'success': _userContentList.isNotEmpty,
        'message': _userContentList.isNotEmpty
            ? appL10n().msgLoadedCachedPurchaseContent
            : appL10n().msgErrorFetchingContent
      };
    }
  }

  Future<void> _persistPurchaseContentCache() async {
    final user = await LocalSharePreferences.localSharePreferences.getUser();
    if (user?.id == null) return;

    final prefs = await SharedPreferences.getInstance();
    final encoded = _userContentList
        .map((item) => jsonEncode(item.toJson()))
        .toList(growable: false);
    await prefs.setStringList(
      '${SharedPreferencesConstant.currentUser}_${_purchaseCacheKey}_${user!.id}',
      encoded,
    );
  }

  Future<void> _loadPurchaseContentCache() async {
    final user = await LocalSharePreferences.localSharePreferences.getUser();
    if (user?.id == null) return;

    final prefs = await SharedPreferences.getInstance();
    final rawList = prefs.getStringList(
          '${SharedPreferencesConstant.currentUser}_${_purchaseCacheKey}_${user!.id}',
        ) ??
        const <String>[];

    final cachedItems = <UserContent>[];
    for (final raw in rawList) {
      try {
        cachedItems.add(UserContent.fromJson(jsonDecode(raw)));
      } catch (_) {}
    }

    _userContentList
      ..clear()
      ..addAll(cachedItems);
    notifyListeners();
  }
}

import 'dart:convert';
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ott/data/models/response/saveUserContent.dart';
import 'package:ott/data/models/user.dart';

import '../../data/models/content.dart';
import '../../data/models/response/purchesContentListResponse.dart';
import '../core/network/api_error.dart';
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
    ApiHelper apiHelper = ApiHelper();
    final stopwatch = Stopwatch()..start();

    // Everything after the flag is set runs inside try/finally so the
    // "saving" flag can never stay stuck.
    try {
      User? user = await LocalSharePreferences.localSharePreferences.getUser();
      if (user?.id == null) {
        return {'success': false, 'message': appL10n().msgUserDataNotAvailable};
      }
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
        // A body the model cannot parse must not turn a purchase the backend
        // confirmed into "Purchase failed".
        SavePurchaseContentResponse? addUserResponse;
        try {
          addUserResponse = SavePurchaseContentResponse.fromJson(responseBody);
        } catch (_) {
          addUserResponse = null;
        }
        final bool backendSuccess = addUserResponse != null
            ? addUserResponse.success == true
            : responseBody['success'] == true;

        if (backendSuccess) {
          if (addUserResponse == null || addUserResponse.data != null) {
            final purchase = addUserResponse?.data?.userContentPurchase;
            if (purchase != null) {
              _userContentList.add(purchase);
              try {
                await _persistPurchaseContentCache();
              } catch (_) {
                // Cache only; the purchase itself succeeded.
              }
              notifyListeners();
            }
            final backendMessage =
                addUserResponse?.message ?? responseBody['message']?.toString();
            return {
              'success': true,
              'message': backendMessage ?? appL10n().billingPurchaseSuccessful,
            };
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
              addUserResponse?.message ??
                  responseBody['message']?.toString() ??
                  'Error in response',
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

  /// Which list [userContentList] currently holds: `available` (also used by
  /// the Downloaded tab), `gifted` or `expired`. Null before the first load.
  String? _listKey;

  /// Only the newest [getPurchaseContent] call may replace the list, so a slow
  /// answer for a previous tab cannot overwrite the visible one.
  int _fetchSeq = 0;

  static String _keyFor({required bool isGifted, required bool isExpired}) =>
      isGifted
          ? 'gifted'
          : isExpired
              ? 'expired'
              : 'available';

  /// True when [userContentList] was loaded for this filter (so a failed
  /// fetch for one tab never shows another tab's list).
  bool hasListFor({bool isGifted = false, bool isExpired = false}) =>
      _listKey == _keyFor(isGifted: isGifted, isExpired: isExpired);

  /// Result map: `success`, `message` and, on failure, `failure`
  /// ([ApiFailure]) for the error view.
  Future<Map<String, Object>> getPurchaseContent({
    bool isGifted = false,
    bool isExpired = false,
  }) async {
    final int seq = ++_fetchSeq;
    final bool isAvailableList = !isGifted && !isExpired;
    User? user = await LocalSharePreferences.localSharePreferences.getUser();
    if (user?.id == null) {
      if (isAvailableList) await _loadPurchaseContentCache();
      final failure = ApiFailure(
        kind: ApiErrorKind.unauthorized,
        backendMessage: appL10n().msgUserDataNotAvailable,
      );
      return {
        'success': false,
        'message': appL10n().msgUserDataNotAvailable,
        'failure': failure,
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
              if (seq == _fetchSeq) {
                _userContentList.clear();
                _userContentList.addAll(parsedResponse.data!.userContent!);
                _listKey = _keyFor(isGifted: isGifted, isExpired: isExpired);
                if (isAvailableList) {
                  await _persistPurchaseContentCache();
                }
                notifyListeners();
              }

              return {
                'success': true,
                'message': parsedResponse.message ??
                    appL10n().msgDataLoadedSuccessfully
              };
            } else {
              return _failureResult(ApiFailure(
                kind: ApiErrorKind.invalidResponse,
                backendMessage: ApiErrors.safeMessage(parsedResponse.message) ??
                    appL10n().msgNoDataReturned,
              ));
            }
          } else {
            return _failureResult(ApiFailure(
              kind: ApiErrorKind.businessFailure,
              statusCode: response.statusCode,
              backendMessage: ApiErrors.safeMessage(parsedResponse.message) ??
                  appL10n().msgErrorInResponse,
            ));
          }
        } catch (e) {
          return _failureResult(ApiFailure(
            kind: ApiErrorKind.invalidResponse,
            backendMessage: appL10n().msgErrorParsingData,
          ));
        }
      } else {
        final failure =
            ApiErrors.fromResponse(response, source: 'getPurchaseContent') ??
                ApiFailure(
                  kind: ApiErrorKind.otherHttp,
                  statusCode: response.statusCode,
                );
        return await _failureOrCache(failure, isAvailableList, seq);
      }
    } catch (error) {
      return await _failureOrCache(
        ApiErrors.fromException(error, source: 'getPurchaseContent'),
        isAvailableList,
        seq,
      );
    }
  }

  Map<String, Object> _failureResult(ApiFailure failure) => {
        'success': false,
        'message': failure.message(appL10n()),
        'failure': failure,
      };

  /// Network/HTTP failure. Only the Available list has an offline cache; a
  /// Gifted/Expired failure is reported as a failure (never the cached
  /// Available list presented as that tab's data).
  Future<Map<String, Object>> _failureOrCache(
    ApiFailure failure,
    bool isAvailableList,
    int seq,
  ) async {
    if (isAvailableList && seq == _fetchSeq && !hasListFor()) {
      await _loadPurchaseContentCache();
      if (_userContentList.isNotEmpty) {
        return {
          'success': true,
          'message': appL10n().msgLoadedCachedPurchaseContent,
        };
      }
    }
    return _failureResult(failure);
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
    _listKey = _keyFor(isGifted: false, isExpired: false);
    notifyListeners();
  }
}

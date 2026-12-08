import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'package:flutter/material.dart';
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/data/models/content.dart';
import 'package:ott/data/models/giftMasterModel.dart' hide User;
import 'package:ott/data/models/giftRecordModel.dart';
import 'package:ott/data/models/user.dart';
import 'baseProvider.dart';
import 'package:ott/app/core/utils/app_l10n.dart';

class GiftProvider extends BaseProvider {
  /// Gift history (list) request state. The details screen has its own
  /// state below so the two never overwrite each other.
  bool _isLoading = false;
  bool get isLoading => _isLoading;
  bool _historyLoaded = false;

  /// True once the gift history was fetched successfully.
  bool get hasLoadedHistory => _historyLoaded;
  ApiFailure? _historyFailure;
  ApiFailure? get historyFailure => _historyFailure;

  // Gift details request state.
  bool _isDetailsLoading = false;
  bool get isDetailsLoading => _isDetailsLoading;
  int? _detailsRequestId;
  int? _detailsId;
  ApiFailure? _detailsFailure;

  /// The failure of the latest details request for [giftMasterId].
  ApiFailure? detailsFailureFor(int giftMasterId) =>
      _detailsRequestId == giftMasterId ? _detailsFailure : null;

  /// [giftMaster] only when it was loaded for [giftMasterId] (never the
  /// previously opened gift).
  GiftMasterModel? giftMasterFor(int giftMasterId) =>
      _detailsId == giftMasterId ? giftMaster : null;

  bool _isSavingGift = false;
  bool get isSavingGift => _isSavingGift;

  bool _isClaimingGift = false;
  bool get isClaimingGift => _isClaimingGift;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  List<GiftRecordModel> _giftRecords = [];
  List<GiftRecordModel> get giftRecords => _giftRecords;
  GiftMasterModel? giftMaster;
  // GiftMaster? _giftMaster;
  // GiftMaster? get giftMaster => _giftMaster;

  /// Save user gift (send gift purchase request to API)
  Future<Map<String, dynamic>> saveUserGift(
      Content content, int giftCount) async {
    if (_isSavingGift) {
      return {"success": false, "message": appL10n().msgGiftPurchaseInProgress};
    }

    _isSavingGift = true;
    notifyListeners();

    final String apiUrl = ApiConstant.saveUserGift;
    log("API URL => $apiUrl");

    try {
      User? user = await LocalSharePreferences.localSharePreferences.getUser();
      if (user == null) {
        return {"success": false, "message": appL10n().msgUserNotLoggedIn};
      }

      double totalPaid = (content.price ?? 0) * giftCount;
      Map<String, dynamic> requestBody = {
        "giftOwnerId": user.id,
        "movieId": content.id,
        "totalGiftCount": giftCount,
        "totalPaid": totalPaid,
      };

      log("Request Body => $requestBody");

      ApiHelper apiHelper = ApiHelper();
      final response = await apiHelper.postApiWithBody(apiUrl, requestBody);

      log("API Response => ${response.statusCode} | ${response.body}");

      if (response.statusCode == 200) {
        final Map<String, dynamic> responseBody = json.decode(response.body);

        if (responseBody["success"] == true) {
          return {
            "success": true,
            "message":
                responseBody["message"] ?? appL10n().msgGiftSavedSuccessfully
          };
        } else {
          return {
            "success": false,
            "message": responseBody["message"] ?? appL10n().msgFailedToSaveGift
          };
        }
      } else {
        return {
          "success": false,
          "message": ApiErrors.extractMessage(response.body) ??
              appL10n().msgServerErrorCode(response.statusCode)
        };
      }
    } catch (error, stack) {
      log("Error in saveUserGift => $error", stackTrace: stack);
      return {"success": false, "message": appL10n().authSomethingWentWrong};
    } finally {
      _isSavingGift = false;
      notifyListeners();
    }
  }

  /// Fetch gift history for a gift owner
  Future<void> fetchGiftHistory() async {
    _isLoading = true;
    _errorMessage = null;
    _historyFailure = null;
    notifyListeners();

    try {
      User? user = await LocalSharePreferences.localSharePreferences.getUser();
      if (user == null) {
        _setHistoryFailure(ApiFailure(
          kind: ApiErrorKind.unauthorized,
          backendMessage: appL10n().msgUserNotLoggedIn,
        ));
        return;
      }

      final String apiUrl = ApiConstant.getByGiftOwner(user.id);
      log("Fetching gift history from => $apiUrl");

      ApiHelper apiHelper = ApiHelper();
      final response = await apiHelper.getApi(apiUrl);

      log("Gift history response => ${response.statusCode} | ${response.body}");

      if (response.statusCode == 200) {
        final Map<String, dynamic> responseBody = json.decode(response.body);

        if (responseBody["success"] == true) {
          final dynamic data = responseBody["data"];
          List<dynamic> records = [];

          if (data is List) {
            // Shape: { success:true, data:[...] }
            records = data;
          } else if (data is Map<String, dynamic>) {
            // Shape: { success:true, data:{ giftRecords:[...] } }
            final nested = data["giftRecords"];
            if (nested is List) {
              records = nested;
            }
          } else if (responseBody["giftRecords"] is List) {
            // Shape: { success:true, giftRecords:[...] }
            records = responseBody["giftRecords"] as List<dynamic>;
          }

          _giftRecords =
              records.map((e) => GiftRecordModel.fromJson(e)).toList();
          _historyLoaded = true;
        } else {
          _setHistoryFailure(ApiFailure(
            kind: ApiErrorKind.businessFailure,
            statusCode: response.statusCode,
            backendMessage: ApiErrors.extractMessage(responseBody),
          ));
        }
      } else {
        _setHistoryFailure(
            ApiErrors.fromResponse(response, source: 'giftHistory') ??
                ApiFailure(
                  kind: ApiErrors.kindForStatus(response.statusCode),
                  statusCode: response.statusCode,
                ));
      }
    } catch (e, stack) {
      log("Error in fetchGiftHistory => $e", stackTrace: stack);
      _setHistoryFailure(ApiErrors.fromException(e, source: 'giftHistory'));
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  void _setHistoryFailure(ApiFailure failure) {
    _historyFailure = failure;
    _errorMessage = failure.message(appL10n());
  }

  /// Fetch gift master by ID (parse inline instead of using GiftUsageResponse)
  Future<void> getByMasterId(int giftMasterId) async {
    _detailsRequestId = giftMasterId;
    _isDetailsLoading = true;
    _detailsFailure = null;
    notifyListeners();

    GiftMasterModel? loaded;
    ApiFailure? failure;
    try {
      final String apiUrl = ApiConstant.getByGiftMasterId(giftMasterId);
      log("Fetching Gift Usage from => $apiUrl");

      ApiHelper apiHelper = ApiHelper();
      final response = await apiHelper.getApi(apiUrl);
      log("Gift Usage response => ${response.statusCode} | ${response.body}");

      if (response.statusCode == 200) {
        final Map<String, dynamic> responseBody = json.decode(response.body);

        if (responseBody["data"]?["giftUsage"] != null) {
          loaded = GiftMasterModel.fromJson(responseBody["data"]["giftUsage"]);
        } else {
          failure = ApiFailure(
            kind: ApiErrorKind.notFound,
            statusCode: response.statusCode,
            backendMessage: ApiErrors.extractMessage(responseBody) ??
                appL10n().msgGiftDetailsNotFound,
          );
        }
      } else {
        failure = ApiErrors.fromResponse(response, source: 'giftDetails') ??
            ApiFailure(
              kind: ApiErrors.kindForStatus(response.statusCode),
              statusCode: response.statusCode,
            );
      }
    } catch (e, stack) {
      log("Error in getByMasterId => $e", stackTrace: stack);
      failure = ApiErrors.fromException(e, source: 'giftDetails');
    } finally {
      // A newer details request (another gift) owns the state.
      if (_detailsRequestId == giftMasterId) {
        if (loaded != null) {
          giftMaster = loaded;
          _detailsId = giftMasterId;
        }
        _detailsFailure = failure;
        _isDetailsLoading = false;
        notifyListeners();
      }
    }
  }

  /// use gift by coupon
  Future<Map<String, dynamic>> useGiftByCoupon(String couponCode) async {
    if (_isClaimingGift) {
      return {"success": false, "message": appL10n().msgGiftClaimInProgress};
    }

    _isClaimingGift = true;
    notifyListeners();

    try {
      User? user = await LocalSharePreferences.localSharePreferences.getUser();

      if (user == null) {
        return {"success": false, "message": appL10n().msgUserNotLoggedIn};
      }
      final String apiUrl = ApiConstant.useGiftByCoupon(user.id, couponCode);
      log("API URL => $apiUrl");

      ApiHelper apiHelper = ApiHelper();
      final response =
          await apiHelper.postApi(apiUrl).timeout(const Duration(seconds: 30));

      log(
        "Gift Claim API Response Received => "
        "${response.statusCode} | ${response.body}",
      );

      if (response.statusCode == 200) {
        final Map<String, dynamic> responseBody = json.decode(response.body);

        // "message" is passed through exactly as the backend sent it
        // (null when the backend sent none).
        final backendMessage = _extractMessage(responseBody);
        if (responseBody["success"] == true || responseBody["status"] == true) {
          return {
            "success": true,
            "message": backendMessage,
            // Passed through untouched so the gift-link flow can open the
            // gifted content after a successful claim.
            "data": responseBody["data"],
          };
        } else {
          log("Gift Claim Error Response Received => $backendMessage");
          return {
            "success": false,
            "message": backendMessage,
            "statusCode": 200,
          };
        }
      } else {
        log("Gift Claim Error Response Received => ${response.statusCode}");
        Object? decoded;
        try {
          decoded = json.decode(response.body);
        } catch (_) {}
        return {
          "success": false,
          "message": _extractMessage(decoded),
          "statusCode": response.statusCode,
        };
      }
    } on TimeoutException catch (error) {
      log("Gift Claim Error Response Received => $error");
      return {
        "success": false,
        "message": appL10n().msgGiftClaimTimeout,
      };
    } catch (error, stack) {
      log("Gift Claim Error Response Received => $error", stackTrace: stack);
      final errStr = error.toString().toLowerCase();
      final isNetwork = errStr.contains('socket') ||
          errStr.contains('network') ||
          errStr.contains('connection') ||
          errStr.contains('host lookup') ||
          errStr.contains('timed out') ||
          errStr.contains('clientexception');
      return {
        "success": false,
        "message": isNetwork
            ? appL10n().msgGiftClaimNetworkError
            : appL10n().msgGiftClaimFailed,
        "error": error,
      };
    } finally {
      _isClaimingGift = false;
      notifyListeners();
    }
  }

  /// Returns the backend's own message from a decoded response body, or null.
  static String? _extractMessage(Object? decoded) {
    if (decoded is Map) {
      final message = (decoded["message"] ?? decoded["error"])?.toString();
      if (message != null && message.trim().isNotEmpty) return message.trim();
    }
    return null;
  }
}

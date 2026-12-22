import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/utils/app_l10n.dart';
import 'package:ott/data/models/response/purchase_history_response.dart';

class DeletePurchaseHistoryResult {
  const DeletePurchaseHistoryResult({
    required this.success,
    required this.message,
    this.statusCode,
    this.data,
    this.errorKind,
  });

  final bool success;
  final String message;
  final int? statusCode;
  final DeletePurchaseHistoryData? data;
  final ApiErrorKind? errorKind;

  bool get isUnauthorized =>
      statusCode == 401 || errorKind == ApiErrorKind.unauthorized;

  bool get isNotFound =>
      statusCode == 404 || errorKind == ApiErrorKind.notFound;

  bool get isBadRequest =>
      statusCode == 400 || errorKind == ApiErrorKind.badRequest;

  bool get isForbidden =>
      statusCode == 403 || errorKind == ApiErrorKind.forbidden;

  bool get canRetry {
    if (success || isUnauthorized || isNotFound || isBadRequest || isForbidden) {
      return false;
    }
    return true;
  }
}

class PurchaseHistoryService {
  PurchaseHistoryService({ApiHelper? apiHelper})
      : _apiHelper = apiHelper ?? ApiHelper();

  final ApiHelper _apiHelper;

  static const String defaultSuccessMessage =
      'Purchase history deleted successfully.';
  static const String _badRequestMessage = 'Invalid user ID or purchase ID.';
  static const String _unauthorizedMessage = 'Authentication required.';
  static const String _forbiddenMessage =
      'You are not authorized to delete this purchase history.';
  static const String _notFoundMessage = 'Purchase history not found.';
  static const String _serverErrorMessage =
      'Unable to delete purchase history. Please try again.';

  Future<DeletePurchaseHistoryResult> deletePurchaseHistory({
    required int userId,
    required int purchaseId,
  }) async {
    if (userId <= 0 || purchaseId <= 0) {
      return const DeletePurchaseHistoryResult(
        success: false,
        statusCode: 400,
        message: _badRequestMessage,
        errorKind: ApiErrorKind.badRequest,
      );
    }

    final url = ApiConstant.deletePurchaseHistory(userId, purchaseId);
    _log('DELETE $url');

    try {
      final response = await _apiHelper.deleteApiWithHeaders(
        url,
        extraHeaders: const {'Accept': 'application/json'},
        includeContentType: false,
      );
      final status = response.statusCode;
      _log('RESPONSE status=$status');

      final decoded = _tryDecodeMap(response.body);

      if (status == 200) {
        if (decoded == null) {
          return const DeletePurchaseHistoryResult(
            success: false,
            statusCode: 200,
            message: _serverErrorMessage,
            errorKind: ApiErrorKind.invalidResponse,
          );
        }

        final parsed = DeletePurchaseHistoryResponse.fromJson(decoded);
        final data = parsed.data;
        final matchesRecord = parsed.success &&
            data != null &&
            data.deleted &&
            data.userId == userId &&
            data.purchaseId == purchaseId;

        if (matchesRecord) {
          final safeMsg =
              ApiErrors.safeMessage(parsed.message) ?? defaultSuccessMessage;
          return DeletePurchaseHistoryResult(
            success: true,
            statusCode: 200,
            message: safeMsg,
            data: data,
          );
        }

        final safeFailureMsg = ApiErrors.extractMessage(decoded) ??
            _fallbackMessageForStatus(parsed.statusCode ?? 500);
        return DeletePurchaseHistoryResult(
          success: false,
          statusCode: parsed.statusCode ?? 200,
          message: safeFailureMsg,
          errorKind: parsed.statusCode != null && parsed.statusCode != 200
              ? ApiErrors.kindForStatus(parsed.statusCode!)
              : ApiErrorKind.businessFailure,
        );
      }

      final extracted =
          decoded != null ? ApiErrors.extractMessage(decoded) : null;
      return DeletePurchaseHistoryResult(
        success: false,
        statusCode: status,
        message: extracted ?? _fallbackMessageForStatus(status),
        errorKind: ApiErrors.kindForStatus(status),
      );
    } catch (error) {
      final failure =
          ApiErrors.fromException(error, source: 'deletePurchaseHistory');
      final message = failure.isConnectivity
          ? failure.message(appL10n())
          : _serverErrorMessage;
      return DeletePurchaseHistoryResult(
        success: false,
        message: message,
        errorKind: failure.kind,
      );
    }
  }

  Map<String, dynamic>? _tryDecodeMap(String body) {
    if (body.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return null;
    } catch (_) {
      return null;
    }
  }

  String _fallbackMessageForStatus(int status) {
    switch (status) {
      case 400:
        return _badRequestMessage;
      case 401:
        return _unauthorizedMessage;
      case 403:
        return _forbiddenMessage;
      case 404:
        return _notFoundMessage;
      case 500:
      default:
        return _serverErrorMessage;
    }
  }

  void _log(String message) {
    if (!kDebugMode) return;
    debugPrint('[DELETE_PURCHASE_HISTORY] $message', wrapWidth: 1024);
  }
}

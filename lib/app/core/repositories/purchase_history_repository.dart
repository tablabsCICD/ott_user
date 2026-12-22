import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/services/purchase_history_service.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';

class PurchaseHistoryRepository {
  PurchaseHistoryRepository({
    PurchaseHistoryService? service,
    LocalSharePreferences? preferences,
  })  : _service = service ?? PurchaseHistoryService(),
        _preferences =
            preferences ?? LocalSharePreferences.localSharePreferences;

  final PurchaseHistoryService _service;
  final LocalSharePreferences _preferences;

  Future<DeletePurchaseHistoryResult> deletePurchaseHistory({
    required int userId,
    required int purchaseId,
  }) async {
    if (userId <= 0 || purchaseId <= 0) {
      return const DeletePurchaseHistoryResult(
        success: false,
        statusCode: 400,
        message: 'Invalid user ID or purchase ID.',
        errorKind: ApiErrorKind.badRequest,
      );
    }

    final currentUser = await _preferences.getUser();
    final authenticatedUserId = currentUser?.id;
    if (authenticatedUserId == null || authenticatedUserId <= 0) {
      return const DeletePurchaseHistoryResult(
        success: false,
        statusCode: 401,
        message: 'Authentication required.',
        errorKind: ApiErrorKind.unauthorized,
      );
    }

    if (authenticatedUserId != userId) {
      return const DeletePurchaseHistoryResult(
        success: false,
        statusCode: 403,
        message: 'You are not authorized to delete this purchase history.',
        errorKind: ApiErrorKind.forbidden,
      );
    }

    return _service.deletePurchaseHistory(
      userId: userId,
      purchaseId: purchaseId,
    );
  }
}

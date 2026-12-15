import 'dart:convert';
import 'dart:developer';

import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/data/models/response/SeriesDetailsResponse.dart';
import 'package:ott/data/models/seriesModel.dart';
import 'package:ott/data/models/user.dart';
import 'baseProvider.dart';
import 'package:ott/app/core/utils/app_l10n.dart';

class SeriesPurchaseResult {
  const SeriesPurchaseResult({
    required this.success,
    required this.message,
    this.coinsDeducted,
    this.newBalance,
    this.seriesId,
    this.seasonId,
    this.episodeId,
    this.invoiceUrl,
    this.couponCode,
    this.discountAmount,
    this.originalAmount,
  });

  final bool success;
  final String message;
  final double? coinsDeducted;
  final double? newBalance;
  final int? seriesId;
  final int? seasonId;
  final int? episodeId;
  final String? invoiceUrl;
  final String? couponCode;
  final double? discountAmount;
  final double? originalAmount;

  factory SeriesPurchaseResult.fromJson(Map<String, dynamic> json) {
    final data = json['data'] is Map<String, dynamic>
        ? json['data'] as Map<String, dynamic>
        : json['data'] is Map
            ? Map<String, dynamic>.from(json['data'] as Map)
            : <String, dynamic>{};

    return SeriesPurchaseResult(
      success: json['success'] == true || json['isSuccess'] == true,
      message:
          (data['message'] ?? json['message'] ?? appL10n().msgPurchaseFailed)
              .toString(),
      coinsDeducted: _asDouble(data['coinsDeducted']),
      newBalance: _asDouble(data['newBalance']),
      seriesId: _asInt(data['seriesId']),
      seasonId: _asInt(data['seasonId']),
      episodeId: _asInt(data['episodeId']),
      invoiceUrl: data['invoiceUrl']?.toString(),
      couponCode: data['couponCode']?.toString(),
      discountAmount: _asDouble(data['discountAmount'] ?? data['discount']),
      originalAmount:
          _asDouble(data['originalAmount'] ?? data['originalPrice']),
    );
  }

  factory SeriesPurchaseResult.failure(String message) {
    return SeriesPurchaseResult(
      success: false,
      message: message,
    );
  }
}

class SeriesProvider extends BaseProvider {
  final ApiHelper _apiHelper = ApiHelper();

  bool _isLoading = false;
  String? _error;
  SeriesEntity? _series;
  bool _isPurchasing = false;

  bool get isLoading => _isLoading;
  String? get error => _error;
  SeriesEntity? get series => _series;
  bool get isPurchasing => _isPurchasing;

  ApiFailure? _fetchFailure;

  /// Why the last [fetchSeriesDetails] failed (null after a success). The
  /// previously loaded [series], if any, is kept.
  ApiFailure? get fetchFailure => _fetchFailure;

  Future<void> fetchSeriesDetails(int seriesId) async {
    User? user = await LocalSharePreferences.localSharePreferences.getUser();

    _isLoading = true;
    _error = null;
    _fetchFailure = null;
    notifyListeners();

    try {
      final url = ApiConstant.seriesDetails(seriesId, user?.id ?? 1);
      log('Fetch Series URL: $url');

      final response = await _apiHelper.getApi(url);
      log('Fetch Series Raw Response: ${response.body}');

      final failure = ApiErrors.fromResponse(response,
          source: 'SeriesProvider.fetchSeriesDetails');
      if (failure != null) {
        // Not "No seasons yet": keep any loaded series and report the error
        // (the details page shows a different, stale series to no one: it
        // checks the loaded series' ID).
        _fetchFailure = failure;
        _error = failure.message(appL10n());
        return;
      }

      final dynamic decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        _error = 'Content currently unavailable';
        _series = null;
        return;
      }

      if (decoded['data'] == null || decoded['success'] == false) {
        _error =
            decoded['message']?.toString() ?? 'Content currently unavailable';
        _series = null;
        return;
      }

      final data = SeriesDetailsResponse.fromJson(decoded);
      _series = data.toEntity();
    } catch (e, st) {
      log('SeriesProvider.fetchSeriesDetails error: $e', stackTrace: st);
      _fetchFailure = ApiErrors.fromException(e,
          source: 'SeriesProvider.fetchSeriesDetails');
      _error = appL10n().msgSomethingWentWrongTryAgain;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<SeriesPurchaseResult> purchaseEpisode(
    int episodeId,
    int seriesId, {
    String? couponCode,
    String? idempotencyKey,
  }) async {
    final user = await LocalSharePreferences.localSharePreferences.getUser();

    if (_isPurchasing) {
      _error = appL10n().msgPurchaseInProgress;
      notifyListeners();
      return SeriesPurchaseResult.failure(_error!);
    }

    _isPurchasing = true;
    _error = null;
    notifyListeners();

    try {
      final url = ApiConstant.purchaseEpisode(
        episodeId,
        user!.id,
        couponCode: couponCode,
        idempotencyKey: idempotencyKey,
      );
      log('Purchase Episode URL: $url');

      final response = await _apiHelper.putApi(url);
      log('Purchase Episode Status: ${response.statusCode}');
      log('Purchase Episode Raw: ${response.body}');

      if (response.statusCode != 200) {
        // Message only: the backend's own reason when it is safe to show.
        _error = ApiErrors.fromResponse(response,
                    source: 'SeriesProvider.purchase')
                ?.message(appL10n()) ??
            appL10n().msgServerErrorTryLater(response.statusCode);
        notifyListeners();
        return SeriesPurchaseResult.failure(_error!);
      }

      final Map<String, dynamic> json =
          jsonDecode(response.body) as Map<String, dynamic>;
      final result = SeriesPurchaseResult.fromJson(json);

      if (result.success) {
        await fetchSeriesDetails(seriesId);
        return result;
      }

      _error = result.message;
      notifyListeners();
      return result;
    } catch (e, st) {
      log('purchaseEpisode exception: $e', stackTrace: st);
      _error = appL10n().msgSomethingWentWrongTryAgain;
      notifyListeners();
      return SeriesPurchaseResult.failure(_error!);
    } finally {
      _isPurchasing = false;
      notifyListeners();
    }
  }

  Future<SeriesPurchaseResult> purchaseSeason(
    int seasonId,
    int seriesId, {
    String? couponCode,
    String? idempotencyKey,
  }) async {
    final user = await LocalSharePreferences.localSharePreferences.getUser();

    if (_isPurchasing) {
      _error = appL10n().msgPurchaseInProgress;
      notifyListeners();
      return SeriesPurchaseResult.failure(_error!);
    }

    _isPurchasing = true;
    _error = null;
    notifyListeners();

    try {
      final url = ApiConstant.purchaseSeason(
        seasonId,
        user!.id,
        couponCode: couponCode,
        idempotencyKey: idempotencyKey,
      );
      log('Purchase Season URL: $url');

      final response = await _apiHelper.putApi(url);
      log('Purchase Season Status: ${response.statusCode}');
      log('Purchase Season Raw: ${response.body}');

      if (response.statusCode != 200) {
        // Message only: the backend's own reason when it is safe to show.
        _error = ApiErrors.fromResponse(response,
                    source: 'SeriesProvider.purchase')
                ?.message(appL10n()) ??
            appL10n().msgServerErrorTryLater(response.statusCode);
        notifyListeners();
        return SeriesPurchaseResult.failure(_error!);
      }

      final Map<String, dynamic> json =
          jsonDecode(response.body) as Map<String, dynamic>;
      final result = SeriesPurchaseResult.fromJson(json);

      if (result.success) {
        await fetchSeriesDetails(seriesId);
        return result;
      }

      _error = result.message;
      notifyListeners();
      return result;
    } catch (e, st) {
      log('purchaseSeason exception: $e', stackTrace: st);
      _error = appL10n().msgSomethingWentWrongTryAgain;
      notifyListeners();
      return SeriesPurchaseResult.failure(_error!);
    } finally {
      _isPurchasing = false;
      notifyListeners();
    }
  }

  void clear() {
    _series = null;
    _error = null;
    _fetchFailure = null;
    notifyListeners();
  }
}

int? _asInt(dynamic value) {
  if (value == null) return null;
  if (value is int) return value;
  return int.tryParse(value.toString());
}

double? _asDouble(dynamic value) {
  if (value == null) return null;
  if (value is double) return value;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString());
}

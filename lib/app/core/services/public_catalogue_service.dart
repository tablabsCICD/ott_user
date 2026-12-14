import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/data/models/public_content_detail.dart';

enum PublicDetailStatus {
  /// 200 with a detail object.
  found,

  /// 404 "Content unavailable" (unpublished, removed or not released yet).
  unavailable,

  /// 400 "Invalid type or ID" (or an id that is not positive).
  invalid,

  /// The endpoint is not deployed on this backend (401/403/405, a framework
  /// 404, or a 200 that is not a detail object).
  notDeployed,

  /// Timeout, network failure, 5xx or malformed JSON. Retry later.
  error,
}

class PublicDetailResult {
  const PublicDetailResult(this.status, [this.detail]);

  final PublicDetailStatus status;
  final PublicContentDetail? detail;

  bool get isFound => status == PublicDetailStatus.found && detail != null;

  /// 400/404: the title is not publicly available; show an unavailable
  /// state and do not retry.
  bool get isUnavailable =>
      status == PublicDetailStatus.unavailable ||
      status == PublicDetailStatus.invalid;
}

/// Public (anonymous) catalogue metadata from
/// `GET api/forUser/public/Content/Detail?type=&id=`.
///
/// - Cached per type + id (`MOVIE_7` and `MINI_SERIES_7` are different titles).
/// - Found results live [ttl]; 400/404 answers [negativeTtl] (no retry loop);
///   errors are not cached. Concurrent requests for one title share a call.
/// - Never sends the user's token (see [ApiHelper.getPublicApi]).
/// - Holds public metadata only. It never decides purchase, rental, gift,
///   playback-attempt or availability-to-play questions: those stay with the
///   authenticated APIs.
class PublicCatalogueService {
  PublicCatalogueService({
    ApiHelper? apiHelper,
    DateTime Function()? clock,
    this.ttl = const Duration(minutes: 5),
    this.negativeTtl = const Duration(minutes: 10),
    this.notDeployedTtl = const Duration(minutes: 10),
  })  : _api = apiHelper ?? ApiHelper(),
        _now = clock ?? DateTime.now;

  static final PublicCatalogueService instance = PublicCatalogueService();

  final ApiHelper _api;
  final DateTime Function() _now;
  final Duration ttl;
  final Duration negativeTtl;
  final Duration notDeployedTtl;

  final Map<String, _Entry> _cache = {};
  final Map<String, Future<PublicDetailResult>> _inFlight = {};
  DateTime? _notDeployedUntil;

  /// True while a recent answer showed the endpoint is not deployed.
  bool get endpointKnownMissing {
    final until = _notDeployedUntil;
    return until != null && _now().isBefore(until);
  }

  Future<PublicDetailResult> fetchDetail(
    PublicContentType type,
    int id, {
    bool forceRefresh = false,
  }) {
    if (id <= 0) {
      return Future.value(const PublicDetailResult(PublicDetailStatus.invalid));
    }
    final key = publicContentKey(type, id);
    if (!forceRefresh) {
      final cached = _cache[key];
      if (cached != null && _now().isBefore(cached.expiresAt)) {
        return Future.value(cached.result);
      }
    }
    if (endpointKnownMissing) {
      return Future.value(
          const PublicDetailResult(PublicDetailStatus.notDeployed));
    }
    final running = _inFlight[key];
    if (running != null) return running;
    // Block body: returning the removed future here would make the
    // future wait for itself.
    final future = _load(type, id).whenComplete(() {
      _inFlight.remove(key);
    });
    _inFlight[key] = future;
    return future;
  }

  /// The cached detail, if still fresh (no request).
  PublicContentDetail? cachedDetail(PublicContentType type, int id) {
    final cached = _cache[publicContentKey(type, id)];
    if (cached == null || !_now().isBefore(cached.expiresAt)) return null;
    return cached.result.detail;
  }

  void clear() {
    _cache.clear();
    _notDeployedUntil = null;
  }

  Future<PublicDetailResult> _load(PublicContentType type, int id) async {
    final http.Response response;
    try {
      response = await _api.getPublicApi(
        ApiConstant.publicContentDetail(type: type.apiValue, id: id),
      );
    } catch (_) {
      return const PublicDetailResult(PublicDetailStatus.error);
    }
    final result = classify(response, type);
    final key = publicContentKey(type, id);
    switch (result.status) {
      case PublicDetailStatus.found:
        _cache[key] = _Entry(result, _now().add(ttl));
      case PublicDetailStatus.unavailable:
      case PublicDetailStatus.invalid:
        _cache[key] = _Entry(result, _now().add(negativeTtl));
      case PublicDetailStatus.notDeployed:
        _notDeployedUntil = _now().add(notDeployedTtl);
      case PublicDetailStatus.error:
        break;
    }
    return result;
  }

  /// Maps an HTTP answer to a [PublicDetailResult]. Public for tests.
  static PublicDetailResult classify(
    http.Response response,
    PublicContentType requested,
  ) {
    dynamic body;
    try {
      body = response.body.isEmpty ? null : jsonDecode(response.body);
    } catch (_) {
      body = null;
    }
    switch (response.statusCode) {
      case 200:
        if (body is Map &&
            (body.containsKey('success') || body.containsKey('data'))) {
          return const PublicDetailResult(PublicDetailStatus.notDeployed);
        }
        final detail =
            PublicContentDetail.tryParse(body, fallbackType: requested);
        if (detail == null) {
          return const PublicDetailResult(PublicDetailStatus.error);
        }
        // content_list types share one id space, so a MOVIE link that turns
        // out to be a SHORT_FILM is still the same title. Never accept a
        // record from the other table (MINI_SERIES vs content_list).
        if (detail.type.isContentList != requested.isContentList) {
          return const PublicDetailResult(PublicDetailStatus.unavailable);
        }
        return PublicDetailResult(PublicDetailStatus.found, detail);
      case 400:
        return const PublicDetailResult(PublicDetailStatus.invalid);
      case 404:
        final message =
            body is Map ? (body['message'] ?? '').toString().toLowerCase() : '';
        final frameworkNotFound =
            body is Map && (body.containsKey('path') || body.containsKey('error'));
        if (!frameworkNotFound && message.contains('unavailable')) {
          return const PublicDetailResult(PublicDetailStatus.unavailable);
        }
        return const PublicDetailResult(PublicDetailStatus.notDeployed);
      case 401:
      case 403:
      case 405:
        return const PublicDetailResult(PublicDetailStatus.notDeployed);
      default:
        return const PublicDetailResult(PublicDetailStatus.error);
    }
  }
}

class _Entry {
  const _Entry(this.result, this.expiresAt);

  final PublicDetailResult result;
  final DateTime expiresAt;
}

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/constant/feature_flags.dart';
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
/// - Cached per type + id (`MOVIE_7` and `MINI_SERIES_7` are different titles),
///   bounded to [maxEntries] (least recently used is evicted).
/// - Found results are fresh for [ttl]; for a further [staleFor] the cached
///   value is returned at once and refreshed in the background, and it is
///   kept if a refresh fails. 400/404 answers are cached [negativeTtl] and
///   never retried in between. Timeouts and 5xx are retried once.
/// - Concurrent requests for one title share a call; responses that arrive
///   after [clear] are dropped, and a refresh never replaces a detail with
///   an older `lastModified`.
/// - Never sends the user's token (see [ApiHelper.getPublicApi]).
/// - Holds public metadata only. It never decides purchase, rental, gift,
///   playback-attempt or availability-to-play questions: those stay with the
///   authenticated APIs.
class PublicCatalogueService {
  PublicCatalogueService({
    ApiHelper? apiHelper,
    DateTime Function()? clock,
    Future<void> Function(Duration)? delay,
    this.enabled = FeatureFlags.publicContentDetail,
    this.ttl = const Duration(minutes: 5),
    this.staleFor = const Duration(minutes: 30),
    this.negativeTtl = const Duration(minutes: 10),
    this.notDeployedTtl = const Duration(minutes: 10),
    this.retryDelay = const Duration(milliseconds: 400),
    this.maxEntries = 200,
  })  : _api = apiHelper ?? ApiHelper(),
        _now = clock ?? DateTime.now,
        _delay = delay ?? Future<void>.delayed;

  static final PublicCatalogueService instance = PublicCatalogueService();

  final ApiHelper _api;
  final DateTime Function() _now;
  final Future<void> Function(Duration) _delay;

  /// `ENABLE_PUBLIC_CONTENT_DETAIL`; when false the endpoint is never called
  /// and callers take their catalogue-list path.
  final bool enabled;
  final Duration ttl;
  final Duration staleFor;
  final Duration negativeTtl;
  final Duration notDeployedTtl;
  final Duration retryDelay;
  final int maxEntries;

  // Insertion order = recency (entries are re-inserted on use).
  final Map<String, _Entry> _cache = {};
  final Map<String, Future<PublicDetailResult>> _inFlight = {};
  DateTime? _notDeployedUntil;
  int _generation = 0;

  /// True while the endpoint is switched off or a recent answer showed it is
  /// not deployed.
  bool get endpointKnownMissing {
    if (!enabled) return true;
    final until = _notDeployedUntil;
    return until != null && _now().isBefore(until);
  }

  int get cachedEntryCount => _cache.length;

  Future<PublicDetailResult> fetchDetail(
    PublicContentType type,
    int id, {
    bool forceRefresh = false,
  }) {
    if (id <= 0) {
      return Future.value(const PublicDetailResult(PublicDetailStatus.invalid));
    }
    final key = publicContentKey(type, id);
    final cached = _touch(key);
    if (!forceRefresh && cached != null) {
      if (_now().isBefore(cached.expiresAt)) return Future.value(cached.result);
      if (cached.result.isFound &&
          _now().isBefore(cached.expiresAt.add(staleFor))) {
        // Stale but recent: answer now, refresh quietly.
        if (!endpointKnownMissing) unawaited(_start(type, id, key));
        return Future.value(cached.result);
      }
    }
    if (endpointKnownMissing) {
      return Future.value(
          const PublicDetailResult(PublicDetailStatus.notDeployed));
    }
    return _start(type, id, key);
  }

  /// The cached detail, if still fresh (no request).
  PublicContentDetail? cachedDetail(PublicContentType type, int id) {
    final cached = _cache[publicContentKey(type, id)];
    if (cached == null || !_now().isBefore(cached.expiresAt)) return null;
    return cached.result.detail;
  }

  void clear() {
    _generation++;
    _cache.clear();
    _inFlight.clear();
    _notDeployedUntil = null;
  }

  Future<PublicDetailResult> _start(
      PublicContentType type, int id, String key) {
    final running = _inFlight[key];
    if (running != null) return running;
    final generation = _generation;
    // Block body: returning the removed future here would make the
    // future wait for itself.
    final future = _load(type, id, key, generation).whenComplete(() {
      if (generation == _generation) _inFlight.remove(key);
    });
    _inFlight[key] = future;
    return future;
  }

  _Entry? _touch(String key) {
    final entry = _cache.remove(key);
    if (entry != null) _cache[key] = entry;
    return entry;
  }

  void _put(String key, _Entry entry) {
    _cache.remove(key);
    _cache[key] = entry;
    while (_cache.length > maxEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  Future<PublicDetailResult> _request(PublicContentType type, int id) async {
    try {
      final response = await _api.getPublicApi(
        ApiConstant.publicContentDetail(type: type.apiValue, id: id),
      );
      return classify(response, type);
    } catch (_) {
      return const PublicDetailResult(PublicDetailStatus.error);
    }
  }

  Future<PublicDetailResult> _load(
    PublicContentType type,
    int id,
    String key,
    int generation,
  ) async {
    var result = await _request(type, id);
    if (result.status == PublicDetailStatus.error &&
        generation == _generation) {
      // One bounded retry for timeouts / 5xx / malformed bodies only.
      await _delay(retryDelay);
      if (generation == _generation) result = await _request(type, id);
    }
    // Cleared while in flight: answer the caller, but do not cache.
    if (generation != _generation) return result;

    final previous = _cache[key];
    switch (result.status) {
      case PublicDetailStatus.found:
        final older = previous?.result.detail?.lastModified;
        final newer = result.detail?.lastModified;
        if (older != null && newer != null && newer.isBefore(older)) {
          // Out-of-order response: keep the newer metadata.
          result = previous!.result;
        }
        _put(key, _Entry(result, _now().add(ttl)));
      case PublicDetailStatus.unavailable:
      case PublicDetailStatus.invalid:
        _put(key, _Entry(result, _now().add(negativeTtl)));
      case PublicDetailStatus.notDeployed:
        _notDeployedUntil = _now().add(notDeployedTtl);
      case PublicDetailStatus.error:
        // Keep showing a recent good answer if the refresh failed.
        if (previous != null && previous.result.isFound) {
          return previous.result;
        }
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

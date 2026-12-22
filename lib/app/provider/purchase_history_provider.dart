import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/repositories/purchase_history_repository.dart';
import 'package:ott/app/core/services/purchase_history_service.dart';
import 'package:ott/app/core/services/session_manager.dart';
import 'package:ott/app/core/utils/app_l10n.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/data/models/response/purchase_history_response.dart';
import 'baseProvider.dart';

class PurchaseHistoryProvider extends BaseProvider {
  PurchaseHistoryProvider({
    ApiHelper? apiHelper,
    PurchaseHistoryRepository? repository,
    LocalSharePreferences? preferences,
    Future<void> Function(String message)? onUnauthorized,
  })  : _apiHelper = apiHelper ?? ApiHelper(),
        _preferences =
            preferences ?? LocalSharePreferences.localSharePreferences,
        _onUnauthorized = onUnauthorized {
    _repository = repository ??
        PurchaseHistoryRepository(
          service: PurchaseHistoryService(apiHelper: _apiHelper),
          preferences: _preferences,
        );
    final now = DateTime.now();
    _defaultToDate = now;
    _defaultFromDate = now.subtract(const Duration(days: 30));
    _selectedToDate = _defaultToDate;
    _selectedFromDate = _defaultFromDate;
  }

  final ApiHelper _apiHelper;
  final LocalSharePreferences _preferences;
  final Future<void> Function(String message)? _onUnauthorized;
  late final PurchaseHistoryRepository _repository;

  bool _isLoading = false;
  bool _isRefreshing = false;
  bool _hasLoaded = false;
  String? _error;

  /// Monotonic counter so stale/out-of-order fetch responses can never
  /// override a newer successful result or set a stale error banner.
  int _fetchGeneration = 0;

  /// The query (dates + type + page) [_items] belongs to; a failed refresh of
  /// the same query keeps them.
  String? _itemsQuery;
  late final DateTime _defaultToDate;
  late final DateTime _defaultFromDate;
  late DateTime _selectedToDate;
  late DateTime _selectedFromDate;

  // Pagination state (populated when backend returns paginated metadata).
  bool _isPaginated = false;
  int _currentPage = 0;
  int? _pageSize;
  int _totalCount = 0;
  int _totalPages = 0;

  // In-flight delete guards keyed by purchase history ID.
  final Set<int> _deletingPurchaseIds = <int>{};

  // Dropdown value
  String selectedType = "All";
  List<PurchaseHistoryItem> _items = <PurchaseHistoryItem>[];

  bool get isLoading => _isLoading;
  bool get isRefreshing => _isRefreshing;

  /// False until the first request has completed (success or failure), so
  /// "No purchase history" is never shown before anything was fetched.
  bool get hasLoaded => _hasLoaded;
  String? get error => _error;
  DateTime get selectedFromDate => _selectedFromDate;
  DateTime get selectedToDate => _selectedToDate;
  List<PurchaseHistoryItem> get items => List.unmodifiable(_items);

  bool get isPaginated => _isPaginated;
  int get currentPage => _currentPage;
  int? get pageSize => _pageSize;
  int get totalCount => _totalCount;
  int get totalPages => _totalPages;
  bool get isDeleting => _deletingPurchaseIds.isNotEmpty;
  bool isDeletingItem(int? purchaseId) =>
      purchaseId != null && _deletingPurchaseIds.contains(purchaseId);

  bool get isFiltered =>
      selectedType != 'All' ||
      DateUtils.dateOnly(_selectedFromDate) !=
          DateUtils.dateOnly(_defaultFromDate) ||
      DateUtils.dateOnly(_selectedToDate) !=
          DateUtils.dateOnly(_defaultToDate);

  Future<void> setDate(DateTime date, bool isFromDate) async {
    isFromDate ? _selectedFromDate = date : _selectedToDate = date;
    _currentPage = 0;
    notifyListeners();
    await fetchPurchaseHistory();
  }

  Future<void> setSelectedType(String type) async {
    if (selectedType == type) return;
    selectedType = type;
    _currentPage = 0;
    notifyListeners();
    await fetchPurchaseHistory();
  }

  Future<void> resetFilters() async {
    final now = DateTime.now();
    selectedType = 'All';
    _selectedToDate = now;
    _selectedFromDate = now.subtract(const Duration(days: 30));
    _currentPage = 0;
    notifyListeners();
    await fetchPurchaseHistory();
  }

  Future<void> goToPage(int page) async {
    if (!_isPaginated || page < 0 || page == _currentPage) return;
    if (_totalPages > 0 && page >= _totalPages) return;
    _currentPage = page;
    notifyListeners();
    await fetchPurchaseHistory(silent: true);
  }

  Future<Map<String, Object>> fetchPurchaseHistory({
    bool silent = false,
    bool preserveErrorsOnFailure = false,
    int? overridePage,
  }) async {
    final generation = ++_fetchGeneration;
    final targetPage = overridePage ?? _currentPage;
    if (!_isValidDateRange(_selectedFromDate, _selectedToDate)) {
      _isLoading = false;
      _isRefreshing = false;
      _items = <PurchaseHistoryItem>[];
      _itemsQuery = null;
      _totalCount = 0;
      _totalPages = 0;
      _error = appL10n().startDateBeforeEndDate;
      _hasLoaded = true;
      notifyListeners();
      return {'success': false, 'message': _error!};
    }

    if (silent && _hasLoaded) {
      _isRefreshing = true;
    } else {
      _isLoading = true;
      _error = null;
    }
    notifyListeners();
    final formattedFromDate =
        DateFormat('yyyy-MM-dd').format(_selectedFromDate);
    final formattedToDate = DateFormat('yyyy-MM-dd').format(_selectedToDate);
    final query =
        '$formattedFromDate|$formattedToDate|$selectedType|${_isPaginated ? targetPage : 0}';

    try {
      final user = await _preferences.getUser();
      if (generation != _fetchGeneration) {
        return {'success': false, 'message': ''};
      }
      if (user?.id == null) {
        if (!preserveErrorsOnFailure) {
          _items = <PurchaseHistoryItem>[];
          _itemsQuery = null;
          _totalCount = 0;
          _totalPages = 0;
          _error = appL10n().msgUserNotFoundPeriod;
        }
        return {'success': false, 'message': appL10n().msgUserNotFoundPeriod};
      }

      final url = ApiConstant.purchaseHistory(
        user!.id!,
        formattedFromDate,
        formattedToDate,
        selectedType,
        page: _isPaginated ? targetPage : null,
        size: _isPaginated ? _pageSize : null,
      );
      final stopwatch = Stopwatch()..start();
      _log('[PURCHASE_HISTORY]', 'REQUEST GET $url');
      final response = await _apiHelper.getApi(url);
      _log('[PURCHASE_HISTORY]',
          'RESPONSE status=${response.statusCode} duration=${stopwatch.elapsedMilliseconds}ms');

      if (generation != _fetchGeneration) {
        _log('[PURCHASE_HISTORY]',
            'DISCARDED STALE RESPONSE gen=$generation current=$_fetchGeneration');
        return {'success': false, 'message': ''};
      }

      if (response.statusCode == 200) {
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        _logResponseShape(body);
        if (body['success'] == false) {
          final msg = ApiErrors.extractMessage(body) ??
              appL10n().msgFailedToLoadPurchaseHistory;
          if (!preserveErrorsOnFailure) {
            _clearItemsUnlessSameQuery(query);
            _error = msg;
          }
          return {'success': false, 'message': msg};
        }
        final parsed = PurchaseHistoryResponse.fromJson(body);
        _items = parsed.data;
        _itemsQuery = query;
        _isPaginated = parsed.isPaginated;
        _currentPage = parsed.currentPage ?? targetPage;
        _pageSize = parsed.pageSize ?? _pageSize;
        _totalCount = parsed.totalCount ?? parsed.data.length;
        _totalPages =
            parsed.totalPages ?? (parsed.data.isEmpty ? 0 : 1);
        _error = null;
        _log('[PURCHASE_HISTORY]', 'PARSED ITEMS: ${_items.length}');
        return {
          'success': true,
          'message': parsed.message ?? appL10n().msgPurchaseHistoryLoaded,
        };
      }

      final msg = ApiErrors.extractMessage(response.body) ??
          appL10n().msgFailedToLoadPurchaseHistory;
      if (!preserveErrorsOnFailure) {
        _clearItemsUnlessSameQuery(query);
        _error = msg;
      }
      return {'success': false, 'message': msg};
    } catch (error, stackTrace) {
      if (generation != _fetchGeneration) {
        return {'success': false, 'message': ''};
      }
      _log('[PURCHASE_HISTORY]',
          'EXCEPTION ${error.runtimeType}: $error\n${stackTrace.toString().split('\n').take(5).join('\n')}');
      final failure = ApiErrors.fromException(error, source: 'purchaseHistory');
      final msg = failure.isConnectivity
          ? failure.message(appL10n())
          : appL10n().msgFailedToLoadPurchaseHistory;
      if (!preserveErrorsOnFailure) {
        _clearItemsUnlessSameQuery(query);
        _error = msg;
      }
      return {'success': false, 'message': msg};
    } finally {
      if (generation == _fetchGeneration) {
        _isLoading = false;
        _isRefreshing = false;
        _hasLoaded = true;
        notifyListeners();
      }
    }
  }

  /// Deletes a single purchase history record using ONLY its top-level
  /// [PurchaseHistoryItem.userId] and [PurchaseHistoryItem.id].
  ///
  /// Never removes items locally on failure. On verified success, removes only
  /// the matching record, updates pagination/count, and refreshes silently so
  /// active filters and scroll position are preserved.
  Future<DeletePurchaseHistoryResult> deletePurchaseHistory(
    PurchaseHistoryItem item,
  ) async {
    final purchaseId = item.id;
    final userId = item.userId;

    if (purchaseId == null ||
        purchaseId <= 0 ||
        userId == null ||
        userId <= 0) {
      return const DeletePurchaseHistoryResult(
        success: false,
        statusCode: 400,
        message: 'Invalid user ID or purchase ID.',
        errorKind: ApiErrorKind.badRequest,
      );
    }

    if (_deletingPurchaseIds.contains(purchaseId)) {
      return const DeletePurchaseHistoryResult(
        success: false,
        message: 'Deletion already in progress.',
        errorKind: ApiErrorKind.conflict,
      );
    }

    // Reserve immediately before any async gap so rapid/same-tick duplicate
    // calls for the same purchaseId are always blocked.
    _deletingPurchaseIds.add(purchaseId);
    notifyListeners();

    try {
      final currentUser = await _preferences.getUser();
      final authenticatedUserId = currentUser?.id;
      if (authenticatedUserId == null || authenticatedUserId <= 0) {
        const result = DeletePurchaseHistoryResult(
          success: false,
          statusCode: 401,
          message: 'Authentication required.',
          errorKind: ApiErrorKind.unauthorized,
        );
        await _handleUnauthorized(result.message);
        return result;
      }

      if (authenticatedUserId != userId) {
        return const DeletePurchaseHistoryResult(
          success: false,
          statusCode: 403,
          message: 'You are not authorized to delete this purchase history.',
          errorKind: ApiErrorKind.forbidden,
        );
      }

      final result = await _repository.deletePurchaseHistory(
        userId: userId,
        purchaseId: purchaseId,
      );

      if (result.isUnauthorized) {
        await _handleUnauthorized(result.message);
        return result;
      }

      if (result.isNotFound) {
        // Stale history on client: refresh from server without clearing UI first.
        await fetchPurchaseHistory(
          silent: true,
          preserveErrorsOnFailure: true,
        );
        return result;
      }

      if (result.success) {
        // Invalidate any earlier in-flight GET so it cannot resurrect the
        // deleted item or overwrite state with a stale error.
        _fetchGeneration++;

        // Remove ONLY the exact purchase history record (never by content.id).
        final beforeCount = _items.length;
        _items = _items
            .where((entry) =>
                !(entry.id == purchaseId && entry.userId == userId))
            .toList();
        final removedCount = beforeCount - _items.length;
        if (removedCount > 0 && _totalCount > 0) {
          _totalCount = (_totalCount - removedCount).clamp(0, _totalCount);
        }

        // If the last item on a paginated page > 0 was deleted, step back to
        // the previous valid page.
        if (_isPaginated && _items.isEmpty && _currentPage > 0) {
          _currentPage = _currentPage - 1;
        }
        notifyListeners();

        // Refresh silently so filters & scroll position remain preserved.
        final refreshResult = await fetchPurchaseHistory(
          silent: true,
          preserveErrorsOnFailure: true,
          overridePage: _isPaginated ? _currentPage : null,
        );

        // If after server refresh a paginated page > 0 is empty, step back one page.
        if (refreshResult['success'] == true &&
            _isPaginated &&
            _items.isEmpty &&
            _currentPage > 0) {
          _currentPage = _currentPage - 1;
          await fetchPurchaseHistory(
            silent: true,
            preserveErrorsOnFailure: true,
            overridePage: _currentPage,
          );
        }
      }

      return result;
    } finally {
      _deletingPurchaseIds.remove(purchaseId);
      notifyListeners();
    }
  }

  Future<void> _handleUnauthorized(String message) async {
    final handler = _onUnauthorized;
    if (handler != null) {
      await handler(message);
    } else {
      await SessionManager.instance.handleSessionExpired(message);
    }
  }

  /// Items of a different filter/date range are never shown after a failure;
  /// those of the same query stay (failed refresh).
  void _clearItemsUnlessSameQuery(String query) {
    if (_itemsQuery == query) return;
    _items = <PurchaseHistoryItem>[];
    _itemsQuery = null;
    _totalCount = 0;
    _totalPages = 0;
  }

  void _log(String tag, String message) {
    if (!kDebugMode) return;
    for (final line in message.split('\n')) {
      debugPrint('$tag $line', wrapWidth: 1024);
    }
  }

  /// Debug-only: the field NAMES (and value types) of each history item, so
  /// the real gift / sender / access-expiry fields can be identified without
  /// logging any values (no personal or payment data).
  void _logResponseShape(Map<String, dynamic> body) {
    if (!kDebugMode) return;
    final data = body['data'];
    final list = data is List
        ? data
        : (data is Map && data['items'] is List
            ? data['items'] as List
            : const []);
    _log('[PURCHASE_HISTORY]',
        'ENVELOPE KEYS: ${body.keys.toList()} | data type: ${data.runtimeType} | items: ${list.length}');
    String shape(Map m) =>
        (m.keys.map((k) => '$k:${m[k].runtimeType}').toList()..sort())
            .join(', ');
    final candidate = RegExp(
        r'gift|sender|from|expir|valid|access|dateto|enddate|remaining',
        caseSensitive: false);
    for (var i = 0; i < list.length && i < 30; i++) {
      final item = list[i];
      if (item is! Map) continue;
      _log('[PURCHASE_HISTORY]', 'ITEM[$i] FIELDS: ${shape(item)}');
      for (final nested in item.entries.where((e) => e.value is Map)) {
        _log('[PURCHASE_HISTORY]',
            'ITEM[$i].${nested.key} FIELDS: ${shape(nested.value as Map)}');
      }
      final giftKeys =
          item.keys.where((k) => candidate.hasMatch('$k')).toList();
      _log('[PURCHASE_HISTORY_GIFT_DETAILS]',
          'ITEM[$i] gift/sender-like fields: ${giftKeys.where((k) => RegExp(r'gift|sender|from', caseSensitive: false).hasMatch('$k')).toList()}');
      _log('[PURCHASE_HISTORY_EXPIRY]',
          'ITEM[$i] expiry/validity-like fields: ${giftKeys.where((k) => RegExp(r'expir|valid|access|dateto|enddate|remaining', caseSensitive: false).hasMatch('$k')).toList()}');
    }
  }

  bool _isValidDateRange(DateTime fromDate, DateTime toDate) {
    return DateUtils.dateOnly(fromDate).isBefore(DateUtils.dateOnly(toDate));
  }
}

import 'dart:convert';
import 'dart:developer';

import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/data/models/content.dart';
import 'package:ott/data/models/shorts.dart';
import 'package:ott/data/models/user.dart';
import 'baseProvider.dart';
import 'package:ott/app/core/utils/app_l10n.dart';

class BookmarkProvider extends BaseProvider {
  BookmarkProvider({ApiHelper? apiHelper})
      : _apiHelper = apiHelper ?? ApiHelper();

  // Each list has its own request state so one finishing does not hide the
  // other's spinner, and a failure is never mistaken for "no bookmarks".
  bool _moviesLoading = false;
  bool _shortsLoading = false;
  bool _moviesLoaded = false;
  bool _shortsLoaded = false;
  ApiFailure? _moviesFailure;
  ApiFailure? _shortsFailure;

  bool get isLoading => _moviesLoading || _shortsLoading;
  bool get isMoviesLoading => _moviesLoading;
  bool get isShortsLoading => _shortsLoading;

  /// True once the movie bookmark list has been fetched successfully.
  bool get hasLoadedMovies => _moviesLoaded;

  /// True once the shorts bookmark list has been fetched successfully.
  bool get hasLoadedShorts => _shortsLoaded;
  ApiFailure? get moviesFailure => _moviesFailure;
  ApiFailure? get shortsFailure => _shortsFailure;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  // 🎬 Movie Bookmarks
  List<Content> _bookmarks = [];
  List<Content> get bookmarksList => _bookmarks;

  // 🎞 Shorts Bookmarks
  List<ShortModel> _shortBookmarks = [];
  List<ShortModel> get shortBookmarksList => _shortBookmarks;

  final ApiHelper _apiHelper;

  /* -------------------- ADD BOOKMARK MOVIE (POST) -------------------- */
  Future<bool> addBookmark(int contentId) async {
    try {
      final user = await _getUser();
      if (user == null) {
        _lastToggleFailure = _notLoggedInFailure();
        return false;
      }

      final url = ApiConstant.addBookmark(user.id, contentId);

      final response = await _apiHelper.postApi(url);
      final body = jsonDecode(response.body);

      final ok = body['isSuccess'] == true;
      if (!ok) {
        _lastToggleFailure = _failureOf(response, 'isSuccess', 'addBookmark') ??
            const ApiFailure(kind: ApiErrorKind.businessFailure);
      }
      return ok;
    } catch (e) {
      _lastToggleFailure = ApiErrors.fromException(e, source: 'addBookmark');
      log("AddBookmark error => $e");
      return false;
    }
  }

  /* -------------------- ADD BOOKMARK SHORTS (POST) -------------------- */
  Future<bool> addBookmarkShort(int shortId) async {
    try {
      final user = await _getUser();
      if (user == null) {
        _lastToggleFailure = _notLoggedInFailure();
        return false;
      }

      final url = ApiConstant.addBookmarkShort(user.id, shortId);

      final response = await _apiHelper.postApi(url);
      final body = jsonDecode(response.body);

      final ok = body['success'] == true;
      if (!ok) {
        _lastToggleFailure =
            _failureOf(response, 'success', 'addBookmarkShort') ??
                const ApiFailure(kind: ApiErrorKind.businessFailure);
      }
      return ok;
    } catch (e) {
      _lastToggleFailure =
          ApiErrors.fromException(e, source: 'addBookmarkShort');
      log("AddBookmarkShort error => $e");
      return false;
    }
  }

  /* -------------------- REMOVE BOOKMARK MOVIE (DELETE) -------------------- */
  Future<bool> removeBookmark(int contentId) async {
    try {
      final user = await _getUser();
      if (user == null) {
        _lastToggleFailure = _notLoggedInFailure();
        return false;
      }

      final url = ApiConstant.removeBookmark(user.id, contentId);
      log("RemoveBookmark (DELETE) => $url");

      final response = await _apiHelper.deleteApi(url);
      final body = jsonDecode(response.body);

      final ok = body['isSuccess'] == true;
      if (!ok) {
        _lastToggleFailure =
            _failureOf(response, 'isSuccess', 'removeBookmark') ??
                const ApiFailure(kind: ApiErrorKind.businessFailure);
      }
      return ok;
    } catch (e) {
      _lastToggleFailure = ApiErrors.fromException(e, source: 'removeBookmark');
      log("RemoveBookmark error => $e");
      return false;
    }
  }

  /* -------------------- REMOVE BOOKMARK SHORT (DELETE) -------------------- */
  Future<bool> removeBookmarkShort(int shortId) async {
    try {
      final user = await _getUser();

      if (user == null) {
        _lastToggleFailure = _notLoggedInFailure();
        return false;
      }

      final url = ApiConstant.removeBookmarkShort(user.id, shortId);

      final response = await _apiHelper.deleteApi(url);
      final body = jsonDecode(response.body);

      final ok = body['success'] == true;
      if (!ok) {
        _lastToggleFailure =
            _failureOf(response, 'success', 'removeBookmarkShort') ??
                const ApiFailure(kind: ApiErrorKind.businessFailure);
      }
      return ok;
    } catch (e) {
      _lastToggleFailure =
          ApiErrors.fromException(e, source: 'removeBookmarkShort');
      log("RemoveBookmarkShort error => $e");
      return false;
    }
  }

  /* -------------------- IS BOOKMARKED MOVIE (GET) -------------------- */
  Future<bool> isBookmarked(int contentId) async {
    try {
      final user = await _getUser();
      if (user == null) return false;

      final url = ApiConstant.isBookmarked(user.id, contentId);

      final response = await _apiHelper.getApi(url);
      final body = jsonDecode(response.body);

      if (body['success'] == true) {
        return body['data']?['isBookmarked'] ?? false;
      }
    } catch (e) {
      log("IsBookmarked error => $e");
    }
    return false;
  }

  /* -------------------- IS BOOKMARKED SHORT (GET) -------------------- */
  Future<bool> isBookmarkedShort(int shortId) async {
    try {
      final user = await _getUser();
      if (user == null) return false;

      final url = ApiConstant.isBookmarkedShort(user.id, shortId);

      final response = await _apiHelper.getApi(url);
      final body = jsonDecode(response.body);

      if (body['success'] == true) {
        return body['data']?['isBookmarked'] ?? false;
      }
    } catch (e) {
      log("IsBookmarked error => $e");
    }
    return false;
  }

  /* -------------------- GET USER BOOKMARKS MOVIE (GET) -------------------- */
  Future<void> getUserBookmarks() async {
    _moviesLoading = true;
    _moviesFailure = null;
    notifyListeners();
    try {
      final user = await _getUser();
      if (user == null) {
        _moviesFailure = _notLoggedInFailure();
        return;
      }

      final url = ApiConstant.getUserBookmarks(user.id);

      final response = await _apiHelper.getApi(url);
      final failure = _failureOf(response, 'isSuccess', 'getUserBookmarks');
      if (failure != null) {
        _moviesFailure = failure;
        _errorMessage = failure.message(appL10n());
        return;
      }
      final body = jsonDecode(response.body);
      final List list = body['data'] ?? [];
      _bookmarks = list.map((e) => Content.fromJson(e)).toList();
      _moviesLoaded = true;
      _errorMessage = null;
    } catch (e) {
      _moviesFailure = ApiErrors.fromException(e, source: 'getUserBookmarks');
      _errorMessage = _moviesFailure!.message(appL10n());
      log("GetUserBookmarks error => $e");
    } finally {
      _moviesLoading = false;
      notifyListeners();
    }
  }

  /* -------------------- GET USER BOOKMARKS SHORT (GET) -------------------- */
  Future<void> getUserBookmarkShort() async {
    _shortsLoading = true;
    _shortsFailure = null;
    notifyListeners();
    try {
      final user = await _getUser();
      if (user == null) {
        _shortsFailure = _notLoggedInFailure();
        return;
      }

      final url = ApiConstant.getUserBookmarkShort(user.id);

      final response = await _apiHelper.getApi(url);
      final failure = _failureOf(response, 'success', 'getUserBookmarkShort');
      if (failure != null) {
        _shortsFailure = failure;
        _errorMessage = failure.message(appL10n());
        return;
      }
      final body = jsonDecode(response.body);
      final List list = body['data'] ?? [];
      _shortBookmarks = list.map((e) => ShortModel.fromJson(e)).toList();
      _shortsLoaded = true;
      _errorMessage = null;
    } catch (e) {
      _shortsFailure =
          ApiErrors.fromException(e, source: 'getUserBookmarkShort');
      _errorMessage = _shortsFailure!.message(appL10n());
      log("GetUserBookmarks error => $e");
    } finally {
      _shortsLoading = false;
      notifyListeners();
    }
  }

  /// The failure of a bookmark list/mutation response: non-2xx, or a 2xx whose
  /// [successKey] flag is not `true`.
  ApiFailure? _failureOf(dynamic response, String successKey, String source) {
    final failure = ApiErrors.fromResponse(response, source: source);
    if (failure != null) return failure;
    final body = jsonDecode(response.body);
    if (body is Map && body[successKey] == true) return null;
    return ApiFailure(
      kind: ApiErrorKind.businessFailure,
      statusCode: response.statusCode,
      backendMessage: ApiErrors.extractMessage(body),
    );
  }

  ApiFailure _notLoggedInFailure() => ApiFailure(
        kind: ApiErrorKind.unauthorized,
        backendMessage: appL10n().msgUserNotLoggedIn,
      );

  /* -------------------- TOGGLE BOOKMARK MOVIE (OPTIMISTIC) -------------------- */
  /// Optimistically toggles [movie]; when the server does not confirm, the
  /// local change is rolled back and the failure is returned (null = synced).
  Future<ApiFailure?> toggleBookmark(Content movie) async {
    final int id = movie.id ?? 0;
    // A second press while this item is syncing is ignored (no duplicate
    // add/remove request, e.g. a repeated remote OK).
    if (!_togglingIds.add(id)) return null;
    final bool wasBookmarked = isBookmarkedLocally(id);

    // ✅ Optimistic local update
    if (wasBookmarked) {
      _bookmarks.removeWhere((e) => e.id == id);
    } else {
      _bookmarks.add(movie);
    }

    notifyListeners();

    // 🔄 Sync with server; roll back on failure
    _lastToggleFailure = null;
    bool ok;
    try {
      ok = wasBookmarked ? await removeBookmark(id) : await addBookmark(id);
      // 409 on add: the server may already have it (local list out of date,
      // another device). Only the server's own answer makes it a success.
      if (!ok && !wasBookmarked && _isConflict(_lastToggleFailure)) {
        ok = await isBookmarked(id);
      }
    } finally {
      _togglingIds.remove(id);
    }
    if (ok) return null;
    if (wasBookmarked) {
      if (!isBookmarkedLocally(id)) _bookmarks.add(movie);
    } else {
      _bookmarks.removeWhere((e) => e.id == id);
    }
    notifyListeners();
    return _lastToggleFailure ??
        const ApiFailure(kind: ApiErrorKind.unexpected);
  } /* -------------------- TOGGLE BOOKMARK SHORT (OPTIMISTIC) -------------------- */

  /// Same contract as [toggleBookmark] for shorts.
  Future<ApiFailure?> toggleBookmarkShort(ShortModel short) async {
    final int id = short.id ?? 0;
    if (!_togglingShortIds.add(id)) return null;
    final bool wasBookmarked = isShortBookmarkedLocally(id);

    // ✅ Optimistic local update
    if (wasBookmarked) {
      _shortBookmarks.removeWhere((e) => e.id == id);
    } else {
      _shortBookmarks.add(short);
    }

    notifyListeners();

    // 🔄 Sync with server; roll back on failure
    _lastToggleFailure = null;
    bool ok;
    try {
      ok = wasBookmarked
          ? await removeBookmarkShort(id)
          : await addBookmarkShort(id);
      if (!ok && !wasBookmarked && _isConflict(_lastToggleFailure)) {
        ok = await isBookmarkedShort(id);
      }
    } finally {
      _togglingShortIds.remove(id);
    }
    if (ok) return null;
    if (wasBookmarked) {
      if (!isShortBookmarkedLocally(id)) _shortBookmarks.add(short);
    } else {
      _shortBookmarks.removeWhere((e) => e.id == id);
    }
    notifyListeners();
    return _lastToggleFailure ??
        const ApiFailure(kind: ApiErrorKind.unexpected);
  }

  /// Why the last add/remove call returned false (set by those calls).
  ApiFailure? _lastToggleFailure;

  /// Items whose add/remove request is in flight.
  final Set<int> _togglingIds = <int>{};
  final Set<int> _togglingShortIds = <int>{};

  static bool _isConflict(ApiFailure? failure) =>
      failure?.statusCode == 409 || failure?.kind == ApiErrorKind.conflict;

  /* -------------------- HELPERS -------------------- */

  Future<User?> _getUser() async {
    final user = await LocalSharePreferences.localSharePreferences.getUser();
    if (user == null) {
      _errorMessage = appL10n().msgUserNotLoggedIn;
    }
    return user;
  }

  bool isBookmarkedLocally(int contentId) {
    return _bookmarks.any((c) => c.id == contentId);
  }

  bool isShortBookmarkedLocally(int shortId) {
    return _shortBookmarks.any((c) => c.id == shortId);
  }

  void clear() {
    _bookmarks.clear();
    _shortBookmarks.clear();
    _moviesLoaded = false;
    _shortsLoaded = false;
    _moviesFailure = null;
    _shortsFailure = null;
    _errorMessage = null;
    notifyListeners();
  }
}

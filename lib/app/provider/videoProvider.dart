import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ott/data/models/request/saveRatingAndReview.dart';
import 'package:ott/data/models/response/getRatingsAndReview.dart';
import 'package:ott/data/models/response/saveRatingAndReview.dart';
import 'dart:convert';

import 'package:ott/app/core/utils/content_sort.dart';

import '../../data/models/content.dart';
import '../../data/models/request/getAllVideoResponse.dart';
import '../../data/models/user.dart';
import '../core/constant/api_constant.dart';
import '../core/network/api_helper.dart';
import '../core/utils/sharepreferences.dart';
import 'baseProvider.dart';
import 'package:ott/app/core/utils/app_l10n.dart';
import 'package:ott/app/core/network/api_error.dart';

class VideoProvider extends BaseProvider {
  VideoProvider() : super('Ideal') {
    searchContentController.text = '';
    searchContentController.addListener(_onSearchChanged);
  }

  TextEditingController searchContentController = TextEditingController();
  TextEditingController reviewController = TextEditingController();
  double rating = 0;

  Timer? _debounce;

  // Debounced search listener
  void _onSearchChanged() {
    if (_debounce?.isActive ?? false) _debounce!.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), () {
      if (isDisposed) return;
      searchContent();
    });
  }

  final List<Content> _contentList = [];
  List<Content> _filteredContentList = [];
  List<Content> _upcomingContentList = [];
  final Content _content = Content();
  final Content _selectedContent = Content();

  List<Content> get contentList => _contentList;

  List<Content> get filteredContentList => _filteredContentList;

  List<Content> get upcomingContentList => _upcomingContentList;

  Content get content => _content;

  Content get selectedContent => _selectedContent;

  String? selectedGenre;
  String? selectedLanguage;
  double? selectedRating;

  // ---- Search / filter request state ----
  // Search and filter both write [_filteredContentList]; a shared sequence
  // number makes sure only the latest request's result or error is applied.
  int _searchSeq = 0;
  bool _isSearching = false;
  bool _hasSearchResult = false;
  ApiFailure? _searchError;
  Future<void> Function()? _lastSearchRequest;

  /// A search/filter request is in flight.
  bool get isSearching => _isSearching;

  /// At least one search/filter request completed successfully, so an empty
  /// [filteredContentList] really means "no results".
  bool get hasSearchResult => _hasSearchResult;

  /// The latest search/filter request failed (results are kept as they were).
  ApiFailure? get searchError => _searchError;

  /// Repeats the last search/filter request with the same parameters.
  Future<void> retrySearch() => (_lastSearchRequest ?? searchContent)();

  // Search all content
  Future<void> searchContent() {
    final query = searchContentController.text;
    Future<void> request() => _runSearch(
          (userId) => ApiConstant.searchContent(userId, query),
          source: 'VideoProvider.searchContent',
        );
    _lastSearchRequest = request;
    return request();
  }

  // Search all content
  Future<void> filterAndSortContent(String lang, String genre, double rating) {
    Future<void> request() => _runSearch(
          (userId) =>
              ApiConstant.filterAndSortContent(userId, lang, genre, rating),
          source: 'VideoProvider.filterAndSortContent',
        );
    _lastSearchRequest = request;
    return request();
  }

  Future<void> _runSearch(
    String Function(int userId) buildUrl, {
    required String source,
  }) async {
    final seq = ++_searchSeq;
    _isSearching = true;
    _searchError = null;
    try {
      final User? user =
          await LocalSharePreferences.localSharePreferences.getUser();
      if (seq != _searchSeq) return;
      final userId = user?.id;
      if (userId == null) {
        _searchError = const ApiFailure(kind: ApiErrorKind.unauthorized);
        return;
      }
      notifyListeners(); // show loading (never synchronous: after an await)
      final response = await ApiHelper().getApi(buildUrl(userId));
      if (seq != _searchSeq) return;
      if (response.statusCode == 404) {
        // Existing contract: 404 + success:false means "no results".
        final decoded = json.decode(response.body);
        if (decoded is Map<String, dynamic> &&
            GetAllVideoResponse.fromJson(decoded).success == false) {
          _filteredContentList = [];
          _hasSearchResult = true;
          return;
        }
      }
      final failure = ApiErrors.fromResponse(response, source: source);
      if (failure != null) {
        _searchError = failure;
        return;
      }
      final decoded = json.decode(response.body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Unexpected search response');
      }
      final searchResponse = GetAllVideoResponse.fromJson(decoded);
      if (searchResponse.success != true) {
        _searchError = ApiFailure(
          kind: ApiErrorKind.invalidResponse,
          statusCode: response.statusCode,
          backendMessage: ApiErrors.extractMessage(decoded),
        );
        return;
      }
      _filteredContentList = sortContentNewestFirst(
          searchResponse.data?.contentList ?? <Content>[]);
      _hasSearchResult = true;
    } catch (error) {
      if (seq == _searchSeq) {
        _searchError = ApiErrors.fromException(error, source: source);
      }
    } finally {
      if (seq == _searchSeq) {
        _isSearching = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    searchContentController.dispose();
    reviewController.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  ApiFailure? _upcomingError;

  /// Why the last [upcomingContent] call failed; null after a success.
  /// [upcomingContentList] keeps the previously loaded items on failure.
  ApiFailure? get upcomingError => _upcomingError;

  /// Loads upcoming content. Never throws: failures are exposed through
  /// [upcomingError] so the page can show an error with retry.
  Future<void> upcomingContent() async {
    String apiUrl = ApiConstant.getUpcomingVideo;
    ApiHelper apiHelper = ApiHelper();
    const source = 'VideoProvider.upcomingContent';
    try {
      var response = await apiHelper.getApi(apiUrl);
      final failure = ApiErrors.fromResponse(response, source: source);
      if (failure != null) {
        _upcomingError = failure;
        return;
      }
      final decoded = json.decode(response.body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Unexpected upcoming response');
      }
      GetAllVideoResponse searchResponse = GetAllVideoResponse.fromJson(decoded);
      if (searchResponse.success != true) {
        _upcomingError = ApiFailure(
          kind: ApiErrorKind.invalidResponse,
          statusCode: response.statusCode,
          backendMessage: ApiErrors.extractMessage(decoded),
        );
        return;
      }
      _upcomingContentList =
          List<Content>.of(searchResponse.data?.contentList ?? const []);
      _upcomingError = null;
    } catch (error) {
      _upcomingError = ApiErrors.fromException(error, source: source);
    } finally {
      notifyListeners();
    }
  }

  Future<void> userPurchasedContent() async {
    String apiUrl = ApiConstant.getUpcomingVideo;
    ApiHelper apiHelper = ApiHelper();
    try {
      var response = await apiHelper.getApi(apiUrl);
      if (response.statusCode == 200) {
        Map<String, dynamic> responseBody = json.decode(response.body);
        GetAllVideoResponse searchResponse =
            GetAllVideoResponse.fromJson(responseBody);
        if (searchResponse.success == true) {
          if (searchResponse.data != null) {
            _upcomingContentList.clear();
            _upcomingContentList = searchResponse.data!.contentList!;

            notifyListeners();
          } else {}
        } else {}
      } else {
        throw Exception(
            'Failed to fetch content. Status code: ${response.statusCode}');
      }
    } catch (error) {
      throw Exception('An error occurred while fetching content.');
    }
  }

  getFilteredMovies() {
    _filteredContentList = _contentList.where((movie) {
      final title = movie.title.toString().toLowerCase();
      final director = movie.directorList.toString().toLowerCase();
      final cast = (movie.castList as List).join(" ").toLowerCase();
      final genres = List<String>.from(movie.genreList ?? []);
      final language = movie.languageList.toString();
      final rating = movie.ratingCount?.toDouble() ?? 0.0;

      return (searchContentController.text.isEmpty ||
              title.contains(searchContentController.text) ||
              director.contains(searchContentController.text) ||
              cast.contains(searchContentController.text)) &&
          (selectedGenre == null || genres.contains(selectedGenre)) &&
          (selectedLanguage == null || language == selectedLanguage) &&
          (selectedRating == null || rating >= selectedRating!);
    }).toList();
    _filteredContentList = sortContentNewestFirst(_filteredContentList);

    notifyListeners();
  }

  void applyFilter(String? genre, String? language, double? rating) {
    selectedGenre = genre;
    selectedLanguage = language;
    selectedRating = rating;
    filterAndSortContent(
        selectedLanguage ?? '', selectedGenre ?? '', selectedRating ?? 0.0);
    notifyListeners();
  }

  void clearFilters() {
    selectedGenre = null;
    selectedLanguage = null;
    selectedRating = null;
    searchContentController.text = '';
    searchContent();
    notifyListeners();
  }

  final List<Review> _reviewList = [];
  List<Review> get reviewList => _reviewList;

  Future<Map<String, Object>> saveRatingReview(int contentId) async {
    const source = 'VideoProvider.saveRatingReview';
    DateTime now = DateTime.now().toUtc(); // Get current time in UTC
    String formattedDate = now.toIso8601String();
    String apiUrl = ApiConstant.saveRatingAndReview;

    ApiHelper apiHelper = ApiHelper();

    try {
      User? user = await LocalSharePreferences.localSharePreferences.getUser();
      final userId = user?.id;
      if (userId == null) {
        return {
          'success': false,
          'message': ApiErrors.fallbackMessage(
              ApiErrorKind.unauthorized, appL10n())
        };
      }
      SaveRatingsAndReview saveRatingsAndReview = SaveRatingsAndReview();
      saveRatingsAndReview.title = reviewController.text;
      saveRatingsAndReview.rating = rating;
      saveRatingsAndReview.userId = userId;
      saveRatingsAndReview.comment = reviewController.text;
      saveRatingsAndReview.contentId = contentId;
      saveRatingsAndReview.reviewId = 0;
      saveRatingsAndReview.createdAt = formattedDate;

      var response = await apiHelper.postApiWithBody(
          apiUrl, saveRatingsAndReview.toJson());
      if (response.statusCode == 200) {
        Map<String, dynamic> responseBody = json.decode(response.body);
        SaveRatingsAndReviewResponse saveRatingsAndReviewResponse =
            SaveRatingsAndReviewResponse.fromJson(responseBody);
        if (saveRatingsAndReviewResponse.success == true) {
          if (saveRatingsAndReviewResponse.data != null) {
            final savedReview = saveRatingsAndReviewResponse.data!.user;
            if (savedReview != null) _reviewList.add(savedReview);
            reviewController.clear();
            rating = 0;
            notifyListeners();
            // The page falls back to its own "submitted" text when empty.
            return {
              'success': true,
              'message': saveRatingsAndReviewResponse.message ?? ''
            };
          } else {
            return {
              'success': false,
              'message': saveRatingsAndReviewResponse.message ??
                  appL10n().msgNoDataReturned
            };
          }
        } else {
          return {
            'success': false,
            'message': saveRatingsAndReviewResponse.message ??
                appL10n().msgErrorInResponse
          };
        }
      } else {
        final responseMessage = _messageFromResponseBody(response.body);
        return {
          'success': false,
          'message': responseMessage ?? appL10n().msgSomethingWentWrongExclaim
        };
        // throw Exception('Failed to add user. Status code: ${response.statusCode}');
      }
    } catch (error) {
      return {
        'success': false,
        'message':
            ApiErrors.fromException(error, source: source).message(appL10n())
      };
    }
  }

  String? _messageFromResponseBody(String responseBody) {
    try {
      final decoded = json.decode(responseBody);
      if (decoded is Map<String, dynamic>) {
        final message = decoded['message']?.toString().trim();
        if (message != null && message.isNotEmpty) return message;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  int _reviewContentId = 0;
  int _reviewSeq = 0;

  Future<Map<String, Object>> getRatingReview(int contentId) async {
    String apiUrl = ApiConstant.getRatingAndReviewByContentId(contentId);
    const source = 'VideoProvider.getRatingReview';
    final seq = ++_reviewSeq;
    // Never show the previous title's reviews under a different title.
    // (Cleared without notifying: callers may run during initState.)
    if (_reviewContentId != contentId) {
      _reviewContentId = contentId;
      _reviewList.clear();
    }

    ApiHelper apiHelper = ApiHelper();

    try {
      var response = await apiHelper.getApi(apiUrl);
      if (seq != _reviewSeq) {
        return {'success': false, 'message': ''};
      }
      if (response.statusCode == 200) {
        Map<String, dynamic> responseBody = json.decode(response.body);
        GetRatingsAndReview getRatingsAndReview =
            GetRatingsAndReview.fromJson(responseBody);
        if (getRatingsAndReview.success == true) {
          if (getRatingsAndReview.data != null) {
            _reviewList.clear();
            _reviewList.addAll(
                getRatingsAndReview.data?.reviewRating?.reviews ?? const []);
            notifyListeners();
            return {
              'success': true,
              'message': getRatingsAndReview.message ?? ''
            };
          } else {
            return {
              'success': false,
              'message':
                  getRatingsAndReview.message ?? appL10n().msgNoDataReturned
            };
          }
        } else {
          return {
            'success': false,
            'message':
                getRatingsAndReview.message ?? appL10n().msgErrorInResponse
          };
        }
      } else if (response.statusCode == 500) {
        _reviewList.clear();
        notifyListeners();
        return {
          'success': false,
          'message': ApiErrors.fromResponse(response, source: source)
                  ?.message(appL10n()) ??
              appL10n().msgErrorInResponse
        };
      } else {
        return {
          'failure': true,
          'message': appL10n().msgSomethingWentWrongExclaim
        };
      }
    } catch (error) {
      return {
        'success': false,
        'message':
            ApiErrors.fromException(error, source: source).message(appL10n())
      };
    }
  }
}

// Loading / empty / error states of the content providers (dashboard, search,
// upcoming, reviews, series, mini series). HTTP is faked with
// http.runWithClient: ApiHelper uses the top-level http functions.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ott/app/core/constant/prefrense_constant.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/pages/upcoming%20movies%20page/UpcomingPage.dart';
import 'package:ott/app/provider/dashboardProvider.dart';
import 'package:ott/app/provider/series_provider.dart';
import 'package:ott/app/provider/shorts_provider.dart';
import 'package:ott/app/provider/videoProvider.dart';
import 'package:ott/app/widgets/api_error_view.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<http.Request> requests;

  void signIn({bool withUser = true}) {
    SharedPreferences.setMockInitialValues({
      if (withUser) SharedPreferencesConstant.currentUser: jsonEncode({'id': 42}),
      SharedPreferencesConstant.authToken: 'test-token',
    });
  }

  setUp(() {
    requests = [];
    signIn();
  });

  Future<T> withServer<T>(
    Future<T> Function() body,
    FutureOr<http.Response> Function(http.Request request) handler,
  ) {
    final client = MockClient((request) async {
      requests.add(request);
      return handler(request);
    });
    return http.runWithClient(body, () => client);
  }

  http.Response json(int status, Object body) =>
      http.Response(jsonEncode(body), status);

  Map<String, dynamic> contentList(List<String> titles) => {
        'success': true,
        'data': {
          'ContentList': [
            for (var i = 0; i < titles.length; i++)
              {'id': i + 1, 'title': titles[i], 'type': 'MOVIE'}
          ],
        },
      };

  group('VideoProvider search / filter', () {
    test('failure keeps previous results and exposes the error', () async {
      final provider = VideoProvider();
      await withServer(
          provider.searchContent, (_) => json(200, contentList(['A'])));
      expect(provider.filteredContentList.map((c) => c.title), ['A']);
      expect(provider.hasSearchResult, isTrue);

      await withServer(
          provider.searchContent, (_) => json(500, {'message': 'boom'}));
      expect(provider.filteredContentList.map((c) => c.title), ['A']);
      expect(provider.searchError?.kind, ApiErrorKind.serverError);
      expect(provider.isSearching, isFalse);
      provider.dispose();
    });

    test('no search result yet: never "loaded" before a response', () async {
      final provider = VideoProvider();
      expect(provider.hasSearchResult, isFalse);
      await withServer(provider.searchContent,
          (_) => http.Response('<html>bad gateway</html>', 502));
      expect(provider.hasSearchResult, isFalse);
      expect(provider.searchError?.kind, ApiErrorKind.badGateway);
      provider.dispose();
    });

    test('404 success:false is a genuine empty result', () async {
      final provider = VideoProvider();
      await withServer(provider.searchContent,
          (_) => json(404, {'success': false, 'message': 'No content'}));
      expect(provider.filteredContentList, isEmpty);
      expect(provider.hasSearchResult, isTrue);
      expect(provider.searchError, isNull);
      provider.dispose();
    });

    test('only the latest request result is applied', () async {
      final provider = VideoProvider();
      final slow = Completer<http.Response>();
      await withServer(() async {
        provider.searchContentController.text = 'old';
        final first = provider.searchContent();
        // Let the first request reach the server before the second starts.
        while (requests.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        provider.searchContentController.text = 'new';
        await provider.searchContent();
        slow.complete(json(200, contentList(['OLD'])));
        await first;
      }, (request) {
        return request.url.toString().contains('old')
            ? slow.future
            : json(200, contentList(['NEW']));
      });
      expect(provider.filteredContentList.map((c) => c.title), ['NEW']);
      expect(provider.searchError, isNull);
      provider.dispose();
    });

    test('a late failure of an older request is ignored', () async {
      final provider = VideoProvider();
      final slow = Completer<http.Response>();
      await withServer(() async {
        provider.searchContentController.text = 'old';
        final first = provider.searchContent();
        while (requests.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        provider.searchContentController.text = 'new';
        await provider.searchContent();
        slow.complete(json(500, {}));
        await first;
      }, (request) {
        return request.url.toString().contains('old')
            ? slow.future
            : json(200, contentList(['NEW']));
      });
      expect(provider.searchError, isNull);
      expect(provider.filteredContentList.map((c) => c.title), ['NEW']);
      provider.dispose();
    });

    test('missing user: no request, no throw, unauthorized error', () async {
      signIn(withUser: false);
      final provider = VideoProvider();
      await withServer(provider.searchContent, (_) => json(200, {}));
      expect(requests, isEmpty);
      expect(provider.searchError?.kind, ApiErrorKind.unauthorized);
      expect(provider.isSearching, isFalse);
      provider.dispose();
    });

    test('retrySearch repeats the last filter request unchanged', () async {
      final provider = VideoProvider();
      await withServer(() => provider.filterAndSortContent('Hindi', 'Drama', 4),
          (_) => json(500, {}));
      await withServer(
          provider.retrySearch, (_) => json(200, contentList(['F'])));
      expect(requests, hasLength(2));
      expect(requests[1].url, requests[0].url);
      expect(provider.searchError, isNull);
      expect(provider.filteredContentList.map((c) => c.title), ['F']);
      provider.dispose();
    });
  });

  group('VideoProvider upcoming', () {
    test('failure does not throw and keeps the loaded list', () async {
      final provider = VideoProvider();
      await withServer(
          provider.upcomingContent, (_) => json(200, contentList(['U'])));
      await withServer(provider.upcomingContent, (_) => json(503, {}));
      expect(provider.upcomingError?.kind, ApiErrorKind.serviceUnavailable);
      expect(provider.upcomingContentList.map((c) => c.title), ['U']);
      provider.dispose();
    });

    test('success:false is an error, not "no upcoming content"', () async {
      final provider = VideoProvider();
      await withServer(provider.upcomingContent,
          (_) => json(200, {'success': false, 'message': 'Try later'}));
      expect(provider.upcomingError?.backendMessage, 'Try later');
      provider.dispose();
    });

    test('success with no data is a genuine empty list', () async {
      final provider = VideoProvider();
      await withServer(
          provider.upcomingContent, (_) => json(200, {'success': true}));
      expect(provider.upcomingError, isNull);
      expect(provider.upcomingContentList, isEmpty);
      provider.dispose();
    });
  });

  group('VideoProvider reviews', () {
    test('successful save without a message is a success', () async {
      final provider = VideoProvider()..rating = 4;
      final result = await withServer(
          () => provider.saveRatingReview(5),
          (_) => json(200, {
                'success': true,
                'data': {'user': null},
              }));
      expect(result['success'], isTrue);
      provider.dispose();
    });

    test('save exception uses the classified message', () async {
      final provider = VideoProvider()..rating = 4;
      final result = await withServer(() => provider.saveRatingReview(5),
          (_) => throw http.ClientException('Failed host lookup: x'));
      expect(result['success'], isFalse);
      expect(result['message'],
          lookupAppLocalizations(const Locale('en')).apiErrNoInternet);
      provider.dispose();
    });

    test('loading a new title clears the previous title reviews', () async {
      final provider = VideoProvider();
      Map<String, dynamic> reviews(int n) => {
            'success': true,
            'data': {
              'reviewRating': {
                'reviews': [
                  for (var i = 0; i < n; i++) {'title': 'r$i', 'rating': 4}
                ]
              }
            },
          };
      await withServer(() => provider.getRatingReview(1), (_) => json(200, reviews(2)));
      expect(provider.reviewList, hasLength(2));

      await withServer(() => provider.getRatingReview(2), (_) => json(404, {}));
      expect(provider.reviewList, isEmpty);

      // Null-safe: success without reviewRating does not throw.
      final result = await withServer(() => provider.getRatingReview(2),
          (_) => json(200, {'success': true, 'data': {}}));
      expect(result['success'], isTrue);
      provider.dispose();
    });
  });

  group('DashboardProvider', () {
    Map<String, dynamic> rows(String title) => {
          'success': true,
          'data': [
            {
              'category': 'Latest',
              'language': 'Hindi',
              'movies': [
                {'id': 1, 'title': title, 'type': 'MOVIE'}
              ],
            }
          ],
        };

    test('failed reload keeps rows of the same type and exposes error',
        () async {
      final provider = DashboardProvider();
      await withServer(() => provider.getDashboardData('MOVIE', ['Hindi'], 42),
          (_) => json(200, rows('M')));
      expect(provider.hasLoadedDashboard, isTrue);
      expect(provider.dashboardError, isNull);
      final loaded = provider.dashboardData;

      await withServer(() => provider.getDashboardData('MOVIE', ['Hindi'], 42),
          (_) => json(500, {}));
      expect(provider.isLoading, isFalse);
      expect(provider.dashboardError?.kind, ApiErrorKind.serverError);
      expect(provider.dashboardData, same(loaded));
    });

    test('failure for another type does not show the old type rows',
        () async {
      final provider = DashboardProvider();
      await withServer(() => provider.getDashboardData('MOVIE', ['Hindi'], 42),
          (_) => json(200, rows('M')));
      await withServer(
          () => provider.getDashboardData('SERIES', ['Hindi'], 42),
          (_) => throw http.ClientException('Connection refused'));
      expect(provider.dashboardData, isEmpty);
      expect(provider.hasLoadedDashboard, isFalse);
      expect(provider.dashboardError?.kind, ApiErrorKind.serverUnreachable);
    });

    test('retryDashboard repeats the same requests', () async {
      final provider = DashboardProvider();
      await withServer(() => provider.getDashboardData('MOVIE', ['Hindi'], 42),
          (_) => json(500, {}));
      final firstUrls = requests.map((r) => r.url).toList();
      requests.clear();
      await withServer(provider.retryDashboard, (_) => json(200, rows('M')));
      // Same type / language / user / page: latest, trending, upcoming.
      expect(requests.first.url, firstUrls.first);
      expect(requests, hasLength(3));
      expect(provider.dashboardError, isNull);
      expect(provider.dashboardData, hasLength(3));
    });

    test('begin / cancel load toggles the loading flag', () {
      final provider = DashboardProvider();
      provider.beginDashboardLoad('MOVIE');
      expect(provider.isLoading, isTrue);
      provider.cancelDashboardLoad();
      expect(provider.isLoading, isFalse);
    });

    test('getContentById: failure vs genuinely missing title', () async {
      final provider = DashboardProvider();
      final failed = await withServer(
          () => provider.getContentById(7), (_) => json(500, {}));
      expect(failed, isNull);
      expect(provider.contentErrorFor(7)?.kind, ApiErrorKind.serverError);

      final missing = await withServer(() => provider.getContentById(7),
          (_) => json(200, {'success': true, 'data': null}));
      expect(missing, isNull);
      expect(provider.contentErrorFor(7), isNull);
    });
  });

  group('SeriesProvider', () {
    test('non-2xx details is an error, not "no seasons"', () async {
      final provider = SeriesProvider();
      await withServer(
          () => provider.fetchSeriesDetails(3), (_) => json(500, {}));
      expect(provider.isLoading, isFalse);
      expect(provider.series, isNull);
      expect(provider.fetchFailure?.kind, ApiErrorKind.serverError);
      expect(provider.error, isNotNull);
    });

    test('purchase non-2xx shows the backend message', () async {
      final provider = SeriesProvider();
      final result = await withServer(
          () => provider.purchaseEpisode(1, 3),
          (_) => json(400, {
                'success': false,
                'message': 'Coupon has expired.',
              }));
      expect(result.success, isFalse);
      expect(result.message, 'Coupon has expired.');
      expect(provider.error, 'Coupon has expired.');
      expect(provider.isPurchasing, isFalse);
    });
  });

  group('ShortProvider', () {
    test('detail failure is exposed and loading ends', () async {
      final provider = ShortProvider();
      await withServer(
          () => provider.fetchShortDetail(9, 42), (_) => json(502, {}));
      expect(provider.isLoading, isFalse);
      expect(provider.shortDetail, isNull);
      expect(provider.detailFailure?.kind, ApiErrorKind.badGateway);
    });

    test('library failure keeps loaded sections', () async {
      final provider = ShortProvider();
      await withServer(
          () => provider.fetchShortsByLanguages(['Hindi']),
          (_) => json(200, {
                'success': true,
                'data': {'content': [], 'totalElements': 0},
              }));
      expect(provider.libraryFailure, isNull);
      final sections = provider.shortSections;
      expect(sections, hasLength(2));

      await withServer(() => provider.fetchShortsByLanguages(['Hindi']),
          (_) => json(500, {}));
      expect(provider.libraryFailure?.kind, ApiErrorKind.serverError);
      expect(provider.shortSections, same(sections));
      expect(provider.isLoading, isFalse);
    });

    test('purchase failure keeps the backend message (result unchanged)',
        () async {
      final provider = ShortProvider();
      final result = await withServer(
          () => provider.purchaseShortPart(partId: 5),
          (_) => json(200, {
                'success': false,
                'message': 'Insufficient wallet balance',
              }));
      expect(result, isNull);
      expect(provider.purchaseFailure?.backendMessage,
          'Insufficient wallet balance');
    });

    test('already purchased stays a success', () async {
      final provider = ShortProvider();
      final result = await withServer(
          () => provider.purchaseShortPart(partId: 5),
          (_) => json(200, {
                'success': false,
                'message': 'You already purchased this short part',
              }));
      expect(result?['alreadyPurchased'], isTrue);
      expect(provider.purchaseFailure, isNull);
    });

    test('like failure is exposed; success clears it', () async {
      final provider = ShortProvider();
      final ok = await withServer(() => provider.likeShortPart(partId: 1),
          (_) => json(403, {'message': 'Please log in to like.'}));
      expect(ok, isFalse);
      expect(provider.likeFailure?.backendMessage, 'Please log in to like.');

      final ok2 = await withServer(() => provider.likeShortPart(partId: 1),
          (_) => json(200, {'success': true}));
      expect(ok2, isTrue);
      expect(provider.likeFailure, isNull);
    });
  });

  group('UpcomingPage', () {
    Widget app(VideoProvider provider) => ChangeNotifierProvider.value(
          value: provider,
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: UpcomingPage(),
          ),
        );

    testWidgets('failure shows the error with retry, not the empty state',
        (tester) async {
      final provider = VideoProvider();
      var fail = true;
      final client = MockClient((request) async {
        requests.add(request);
        return fail
            ? http.Response(jsonEncode({}), 500)
            : http.Response(jsonEncode({'success': true}), 200);
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(app(provider));
        await tester.pumpAndSettle();
        final en = lookupAppLocalizations(const Locale('en'));
        expect(find.byType(ApiErrorView), findsOneWidget);
        expect(find.text(en.upcomingNoContent), findsNothing);

        fail = false;
        await tester.tap(find.text(en.apiErrTryAgain));
        await tester.pumpAndSettle();
        expect(requests, hasLength(2));
        expect(find.byType(ApiErrorView), findsNothing);
        expect(find.text(en.upcomingNoContent), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox());
      provider.dispose();
    });
  });
}

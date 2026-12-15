import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ott/app/core/services/public_catalogue_service.dart';
import 'package:ott/data/models/content.dart';
import 'package:ott/data/models/public_content_detail.dart';
import 'package:ott/data/models/response/getRatingsAndReview.dart';
import 'package:ott/presentation/web_landing/models/web_landing_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Public catalogue contract (backend change of Dec 2026), tested with mocked
/// HTTP only. The new endpoints were NOT deployed on production or the dev
/// server when this was written, so nothing here is a live verification.
void main() {
  // The example from the backend team's contract.
  const dawn = {
    'id': 7,
    'type': 'MOVIE',
    'title': 'Dawn',
    'description': 'A journey home.',
    'releaseDate': '2026-01-01',
    'releaseTime': '09:00:00',
    'posterUrlList': ['https://example.org/dawn.jpg'],
    'trailerUrl': null,
    'trailerRuntime': null,
    'durationSeconds': 5400,
    'price': 49,
    'isPaid': true,
    'coinsPerPart': null,
    'rentlDuration': '24 hours',
    'genreList': ['Drama'],
    'languageList': ['Hindi'],
    'castList': [
      {'name': 'Asha', 'role': 'Actor', 'image': null},
    ],
    'crewList': [
      {'name': 'Raj', 'role': 'Director', 'image': null},
    ],
    'lastModified': '2026-01-01T03:30:00Z',
  };

  // Same id, different table.
  const mini7 = {
    'id': 7,
    'type': 'MINI_SERIES',
    'title': 'Seven Nights',
    'description': null,
    'releaseDate': null,
    'releaseTime': null,
    'posterUrlList': [],
    'trailerUrl': null,
    'trailerRuntime': null,
    'durationSeconds': 1260,
    'price': 5.5,
    'isPaid': true,
    'coinsPerPart': 5.5,
    'rentlDuration': null,
    'genreList': [],
    'languageList': [],
    'castList': [],
    'crewList': [
      {'name': 'Creator C', 'role': 'Creator', 'image': null},
    ],
    'lastModified': null,
  };

  group('PublicContentDetail parsing', () {
    test('contract example', () {
      final d = PublicContentDetail.tryParse(dawn)!;
      expect(d.cacheKey, 'MOVIE_7');
      expect(d.title, 'Dawn');
      expect(d.releaseDate, DateTime.utc(2026, 1, 1));
      expect(d.price, 49.0);
      expect(d.isPaid, isTrue);
      expect(d.rentlDuration, '24 hours');
      expect(d.runtimeMinutes, 90);
      expect(d.castList.single.name, 'Asha');
      expect(d.castList.single.image, isNull);
      expect(d.crewList.single.role, 'Director');
      expect(d.lastModified, DateTime.utc(2026, 1, 1, 3, 30));
      expect(d.trailerUrl, isNull);
    });

    test('nulls, decimals, placeholders and bad values never crash', () {
      final d = PublicContentDetail.tryParse({
        'id': '12',
        'type': 'short film',
        'title': ' Short ',
        'description': 'null',
        'releaseDate': '2026-02-31',
        'releaseTime': '',
        'posterUrlList': [
          'https://cdn.example/a.jpg',
          'https://cdn.example/a.jpg?X-Amz-Signature=abc', // not a clean asset
          'http://cdn.example/insecure.jpg',
          'https://user:pass@cdn.example/x.jpg',
          null,
        ],
        'trailerUrl': 'https://cdn.example/t.m3u8#frag',
        'trailerRuntime': '2',
        'durationSeconds': 29.6,
        'price': '49.50',
        'isPaid': 'yes',
        'coinsPerPart': 'abc',
        'rentlDuration': 48,
        'genreList': null,
        'languageList': [
          {'language': 'Marathi'},
        ],
        'castList': [
          {'name': null, 'role': 'Actor'},
          {'name': 'B', 'image': 'https://cdn.example/b.jpg'},
          'C',
        ],
        'crewList': 'not a list',
        'lastModified': '2026-01-01T03:30:00', // no zone: not an instant
      })!;
      expect(d.type, PublicContentType.shortFilm);
      expect(d.id, 12);
      expect(d.title, 'Short');
      expect(d.description, isNull, reason: 'no "null" text in the UI');
      expect(d.releaseDate, isNull);
      expect(d.releaseTime, isNull);
      expect(d.posterUrlList, ['https://cdn.example/a.jpg']);
      expect(d.trailerUrl, isNull);
      expect(d.trailerRuntime, 2);
      expect(d.durationSeconds, 30);
      expect(d.runtimeMinutes, 1);
      expect(d.price, 49.5);
      expect(d.isPaid, isNull);
      expect(d.coinsPerPart, isNull);
      expect(d.rentlDuration, '48');
      expect(d.genreList, isEmpty);
      expect(d.languageList, ['Marathi']);
      expect(d.castList.map((p) => p.name), ['B', 'C']);
      expect(d.castList.first.image, 'https://cdn.example/b.jpg');
      expect(d.crewList, isEmpty);
      expect(d.lastModified, isNull);
    });

    test('contentId alias, single posterUrl and repeated cast are handled', () {
      final d = PublicContentDetail.tryParse({
        'contentId': 12,
        'type': 'MINI_SERIES',
        'title': 'Vertical',
        'posterUrl': 'https://cdn.example/v.jpg',
        'castList': [
          {'name': 'Asha', 'role': 'Actor', 'image': null},
          {'name': 'Asha', 'role': 'Actor', 'image': null},
          {'name': 'Asha', 'role': 'Actor', 'image': null},
        ],
        'crewList': [],
        'durationSeconds': null,
        'price': null,
        'releaseDate': null,
        'coinsPerPart': 4,
      })!;
      expect(d.id, 12);
      expect(d.posterUrlList, ['https://cdn.example/v.jpg']);
      expect(d.castList, hasLength(1));
      expect(d.runtimeMinutes, isNull, reason: 'missing duration is not 0');
      expect(d.price, isNull);
      expect(d.coinsPerPart, 4);
    });

    test('rejects enveloped or incomplete payloads', () {
      expect(PublicContentDetail.tryParse({'success': true, 'data': dawn}), isNull);
      expect(PublicContentDetail.tryParse({'id': 7, 'type': 'MOVIE'}), isNull);
      expect(PublicContentDetail.tryParse({'id': 0, 'type': 'MOVIE', 'title': 'x'}), isNull);
      expect(PublicContentDetail.tryParse({'id': 7, 'type': 'PODCAST', 'title': 'x'}), isNull);
      expect(PublicContentDetail.tryParse([dawn]), isNull);
      expect(
        PublicContentDetail.tryParse({'id': 7, 'title': 'x'},
                fallbackType: PublicContentType.series)
            ?.type,
        PublicContentType.series,
      );
    });

    test('toContent keeps public fields only; Mini-Series price is per part', () {
      final movie = PublicContentDetail.tryParse(dawn)!.toContent();
      expect(movie.id, 7);
      expect(movie.type, 'MOVIE');
      expect(movie.releaseDate, '2026-01-01');
      expect(movie.runtime, 90);
      expect(movie.price, 49.0);
      expect(movie.castList, ['Asha']);
      expect(movie.directorList, ['Raj']);
      expect(movie.languageList!.single.language, 'Hindi');
      expect(movie.totalRevenue, isNull);
      expect(movie.contentUrl, isNull, reason: 'no protected video URL');

      final mini = PublicContentDetail.tryParse(mini7)!.toContent();
      expect(mini.type, 'MINI SERIES', reason: 'the app\'s Mini-Series spelling');
      expect(mini.price, isNull, reason: 'coins per part is not a purchase amount');
      expect(mini.trailerUrl, isNull);
      expect(mini.releaseDate, isNull);
      expect(mini.runtime, 21);
      expect(catalogueIdentity(mini), 'MINI_SERIES_7');
      expect(catalogueIdentity(movie), 'MOVIE_7');
    });
  });

  group('HTTP status mapping', () {
    PublicDetailStatus status(int code, Object? body,
            [PublicContentType type = PublicContentType.movie]) =>
        PublicCatalogueService.classify(
          http.Response(body is String ? body : jsonEncode(body), code),
          type,
        ).status;

    test('maps the documented and the not-deployed answers', () {
      expect(status(200, dawn), PublicDetailStatus.found);
      expect(status(404, {'message': 'Content unavailable'}),
          PublicDetailStatus.unavailable);
      expect(status(400, {'message': 'Invalid type or ID'}),
          PublicDetailStatus.invalid);
      expect(
          status(400, {
            'timestamp': 'x',
            'status': 400,
            'error': 'Bad Request',
            'path': '/ott/api/forUser/public/Content/Detail'
          }),
          PublicDetailStatus.invalid,
          reason: 'Spring binding errors are invalid requests');
      // Production on 14 Dec 2026: the route does not exist yet.
      expect(
          status(401, {
            'message': 'Unauthorized access. Please login again.',
            'data': null,
            'statusCode': 401,
            'success': false,
          }),
          PublicDetailStatus.notDeployed);
      expect(
          status(404, {'timestamp': 'x', 'status': 404, 'error': 'Not Found', 'path': '/x'}),
          PublicDetailStatus.notDeployed);
      expect(status(200, {'success': true, 'data': dawn}),
          PublicDetailStatus.notDeployed);
      expect(status(500, {'message': 'boom'}), PublicDetailStatus.error);
      expect(status(200, '<html>'), PublicDetailStatus.error);
      expect(status(200, '{"id": 7, "title"'), PublicDetailStatus.error);
    });

    test('never accepts a record from the other table', () {
      expect(status(200, mini7, PublicContentType.movie),
          PublicDetailStatus.unavailable);
      expect(status(200, dawn, PublicContentType.miniSeries),
          PublicDetailStatus.unavailable);
      // MOVIE link to a SHORT_FILM: same table and id, same title.
      expect(status(200, {...dawn, 'type': 'SHORT_FILM'}, PublicContentType.movie),
          PublicDetailStatus.found);
    });
  });

  group('PublicCatalogueService', () {
    late List<http.Request> requests;
    late Map<String, http.Response Function()> answers;
    late DateTime now;
    late PublicCatalogueService service;

    MockClient client() => MockClient((request) async {
          requests.add(request);
          final key =
              '${request.url.queryParameters['type']}_${request.url.queryParameters['id']}';
          return (answers[key] ??
              () => http.Response(jsonEncode({'message': 'Content unavailable'}), 404))();
        });

    Future<PublicDetailResult> fetch(PublicContentType type, int id) =>
        http.runWithClient(() => service.fetchDetail(type, id), client);

    setUp(() {
      SharedPreferences.setMockInitialValues({'authToken': 'user-jwt'});
      requests = [];
      now = DateTime(2026, 12, 14, 12);
      service = PublicCatalogueService(
          clock: () => now, delay: (_) async {}, enabled: true);
      answers = {
        'MOVIE_7': () => http.Response(jsonEncode(dawn), 200),
        'MINI_SERIES_7': () => http.Response(jsonEncode(mini7), 200),
      };
    });

    test('anonymous request to the documented URL, even when signed in', () async {
      final result = await fetch(PublicContentType.movie, 7);
      expect(result.isFound, isTrue);
      final url = requests.single.url;
      expect(url.path, endsWith('/ott/api/forUser/public/Content/Detail'));
      expect(url.queryParameters, {'type': 'MOVIE', 'id': '7'});
      expect(requests.single.headers.containsKey('Authorization'), isFalse,
          reason: 'public metadata never sends the user token');
    });

    test('MOVIE 7 and MINI_SERIES 7 are cached separately', () async {
      final movie = await fetch(PublicContentType.movie, 7);
      final mini = await fetch(PublicContentType.miniSeries, 7);
      expect(movie.detail!.title, 'Dawn');
      expect(mini.detail!.title, 'Seven Nights');
      await fetch(PublicContentType.movie, 7);
      await fetch(PublicContentType.miniSeries, 7);
      expect(requests, hasLength(2), reason: 'second reads come from the cache');
      expect(service.cachedDetail(PublicContentType.miniSeries, 7)!.title,
          'Seven Nights');
    });

    test('fresh for the TTL, then stale-while-revalidate, then a blocking reload',
        () async {
      await fetch(PublicContentType.movie, 7);
      now = now.add(const Duration(minutes: 4));
      await fetch(PublicContentType.movie, 7);
      expect(requests, hasLength(1), reason: 'fresh: no request');

      now = now.add(const Duration(minutes: 2)); // 6 min: stale
      final stale = await fetch(PublicContentType.movie, 7);
      expect(stale.detail!.title, 'Dawn', reason: 'answered from cache at once');
      await http.runWithClient(() => Future<void>.delayed(Duration.zero), client);
      await Future<void>.delayed(Duration.zero);
      expect(requests, hasLength(2), reason: 'one background refresh');

      now = now.add(const Duration(hours: 2)); // past the stale window
      await fetch(PublicContentType.movie, 7);
      expect(requests, hasLength(3));
    });

    test('a failed refresh keeps the last good answer', () async {
      await fetch(PublicContentType.movie, 7);
      answers['MOVIE_7'] = () => http.Response('oops', 503);
      final again = await http.runWithClient(
          () => service.fetchDetail(PublicContentType.movie, 7, forceRefresh: true),
          client);
      expect(again.isFound, isTrue);
      expect(again.detail!.title, 'Dawn');
    });

    test('cache is bounded (least recently used evicted)', () async {
      final small = PublicCatalogueService(
          clock: () => now, delay: (_) async {}, enabled: true, maxEntries: 3);
      for (var id = 1; id <= 3; id++) {
        answers['MOVIE_$id'] = () => http.Response(jsonEncode({...dawn, 'id': id}), 200);
      }
      answers['MOVIE_4'] = () => http.Response(jsonEncode({...dawn, 'id': 4}), 200);
      Future<void> get(int id) =>
          http.runWithClient(() => small.fetchDetail(PublicContentType.movie, id), client);
      await get(1);
      await get(2);
      await get(3);
      await get(1); // 1 is now most recent; 2 is the oldest
      await get(4);
      expect(small.cachedEntryCount, 3);
      expect(small.cachedDetail(PublicContentType.movie, 2), isNull);
      expect(small.cachedDetail(PublicContentType.movie, 1), isNotNull);
      expect(small.cachedDetail(PublicContentType.movie, 4), isNotNull);
    });

    test('a response that arrives after clear() is not cached', () async {
      final gate = Completer<void>();
      final slow = MockClient((request) async {
        requests.add(request);
        await gate.future;
        return http.Response(jsonEncode(dawn), 200);
      });
      final pending = http.runWithClient(
          () => service.fetchDetail(PublicContentType.movie, 7), () => slow);
      await Future<void>.delayed(Duration.zero);
      service.clear(); // e.g. sign-out / language change
      gate.complete();
      expect((await pending).isFound, isTrue);
      expect(service.cachedDetail(PublicContentType.movie, 7), isNull);
    });

    test('an older lastModified never replaces newer metadata', () async {
      answers['MOVIE_7'] = () => http.Response(
          jsonEncode({...dawn, 'title': 'Dawn (new)', 'lastModified': '2026-03-01T00:00:00Z'}),
          200);
      await fetch(PublicContentType.movie, 7);
      answers['MOVIE_7'] = () => http.Response(
          jsonEncode({...dawn, 'title': 'Dawn (old)', 'lastModified': '2026-01-01T00:00:00Z'}),
          200);
      final r = await http.runWithClient(
          () => service.fetchDetail(PublicContentType.movie, 7, forceRefresh: true),
          client);
      expect(r.detail!.title, 'Dawn (new)');
    });

    test('ENABLE_PUBLIC_CONTENT_DETAIL=false never calls the endpoint', () async {
      final off = PublicCatalogueService(clock: () => now, enabled: false);
      final r = await http.runWithClient(
          () => off.fetchDetail(PublicContentType.movie, 7), client);
      expect(r.status, PublicDetailStatus.notDeployed);
      expect(off.endpointKnownMissing, isTrue, reason: 'callers use the list path');
      expect(requests, isEmpty);
    });

    test('concurrent requests (widget rebuilds) share one call', () async {
      await http.runWithClient(
        () => Future.wait(
            List.generate(5, (_) => service.fetchDetail(PublicContentType.movie, 7))),
        client,
      );
      expect(requests, hasLength(1));
    });

    test('400/404 are not retried; invalid ids are not requested', () async {
      final gone = await fetch(PublicContentType.series, 99);
      expect(gone.status, PublicDetailStatus.unavailable);
      expect(gone.isUnavailable, isTrue);
      await fetch(PublicContentType.series, 99);
      expect(requests, hasLength(1));
      final bad = await fetch(PublicContentType.movie, -3);
      expect(bad.status, PublicDetailStatus.invalid);
      expect(requests, hasLength(1));
    });

    test('server errors and timeouts: one bounded retry, never cached', () async {
      var calls = 0;
      answers['MOVIE_8'] = () {
        calls++;
        return http.Response('oops', 500);
      };
      expect((await fetch(PublicContentType.movie, 8)).status,
          PublicDetailStatus.error);
      expect((await fetch(PublicContentType.movie, 8)).status,
          PublicDetailStatus.error);
      expect(calls, 4, reason: 'each lookup = first try + one retry');
      final timeout = PublicCatalogueService(
          clock: () => now, delay: (_) async {}, enabled: true);
      final result = await http.runWithClient(
        () => timeout.fetchDetail(PublicContentType.movie, 9),
        () => MockClient((_) async => throw http.ClientException('timeout')),
      );
      expect(result.status, PublicDetailStatus.error);
    });

    test('a not-deployed endpoint is not called again for a while', () async {
      answers['MOVIE_1'] = () => http.Response(
          jsonEncode({'message': 'Unauthorized access. Please login again.', 'success': false}),
          401);
      expect((await fetch(PublicContentType.movie, 1)).status,
          PublicDetailStatus.notDeployed);
      expect(service.endpointKnownMissing, isTrue);
      expect((await fetch(PublicContentType.series, 2)).status,
          PublicDetailStatus.notDeployed);
      expect(requests, hasLength(1));
      now = now.add(const Duration(minutes: 11));
      expect(service.endpointKnownMissing, isFalse);
    });
  });

  group('Latest / TopTen with the updated public projection', () {
    setUp(() => SharedPreferences.setMockInitialValues({'authToken': 'user-jwt'}));

    // Updated shape: no revenue/gift/user fields, empty trailer audio list,
    // cast as objects, nullable metadata.
    Map<String, Object?> item(int id, String type, {Map<String, Object?> extra = const {}}) => {
          'id': id,
          'type': type,
          'contentType': type,
          'title': 'Title $id',
          'description': null,
          'posterUrlList': ['https://cdn.example/p$id.jpg'],
          'trailerUrl': null,
          'trailerAudioUrlList': [],
          'trailerRuntime': null,
          'releaseDate': null,
          'price': 49,
          'castList': [
            {'name': 'Asha', 'role': 'Actor', 'image': null},
          ],
          ...extra,
        };

    test('old and new decoders parse the updated items without crashing', () {
      final content = Content.fromJson(item(7, 'MOVIE'));
      expect(content.title, 'Title 7');
      expect(content.trailerUrl, isNull, reason: 'empty trailerAudioUrlList');
      expect(content.castList, ['Asha'], reason: 'cast objects shown by name');
      expect(content.totalRevenue, isNull);
      expect(content.description, isNull);
      expect(
        Content.fromJson({'id': 1, 'title': 'x', 'rentlDuration': 24}).rentlDuration,
        '24',
      );
    });

    test('public lists are fetched without the user token and de-duplicated by type + id',
        () async {
      final requests = <http.Request>[];
      final provider = WebLandingProvider();
      final client = MockClient((request) async {
        requests.add(request);
        final page = request.url.queryParameters['page'];
        if (request.url.path.endsWith('/TopTen')) {
          return http.Response(
              jsonEncode({
                'success': true,
                'statusCode': 200,
                'message': 'ok',
                'total': null,
                'totalViews': null,
                'totalLikes': null,
                'data': {
                  'TopTenContent': [item(7, 'MOVIE')]
                },
              }),
              200);
        }
        final items = page == '0'
            ? [item(7, 'MOVIE')]
            : [
                item(7, 'MOVIE'), // repeated on the next page: dropped
                {
                  'id': 7,
                  'title': 'Mini Seven',
                  'totalParts': 12,
                  'posterUrl': 'https://cdn.example/m7.jpg',
                  'price': 5,
                  'coinsPerPart': 5,
                },
              ];
        return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'LatestContent': items,
                'currentPage': int.parse(page ?? '0'),
                'totalPages': 2,
                'totalElements': 3,
                'hasNext': page == '0',
                'hasPrevious': page != '0',
              },
            }),
            200);
      });
      await http.runWithClient(() async {
        await provider.loadLandingContent();
        await provider.loadMoreLatestContent();
      }, () => client);
      final latest = provider.latestContent;
      provider.dispose();

      expect(requests.every((r) => !r.headers.containsKey('Authorization')), isTrue);
      expect(latest.map(catalogueIdentity), ['MOVIE_7', 'MINI_SERIES_7'],
          reason: 'MINI SERIES 7 is not a duplicate of MOVIE 7');
      final mini = latest.last;
      expect(mini.price, isNull, reason: 'coins per part not shown as a rent price');
      expect(provider.topTen.single.title, 'Title 7');
    });

    test('contentId-only items and the documented MINI_SERIES filter', () async {
      WebLandingProvider.clearCache();
      final requests = <http.Request>[];
      final provider = WebLandingProvider();
      final client = MockClient((request) async {
        requests.add(request);
        if (request.url.path.endsWith('/TopTen')) {
          return http.Response(jsonEncode({'success': true, 'data': {'TopTenContent': []}}), 200);
        }
        final mini = request.url.queryParameters['type'] == 'MINI_SERIES';
        final items = mini
            ? [
                {
                  'id': 3,
                  'title': 'Mini Three',
                  'totalParts': 8,
                  'posterUrl': 'https://cdn.example/m3.jpg',
                  'coinsPerPart': 4,
                  'castList': [
                    {'name': 'Ravi', 'role': 'Lead', 'image': null}
                  ],
                  'crewList': [],
                  'languageList': ['Marathi'],
                }
              ]
            : [
                {
                  ...item(0, 'SHORT_FILM'),
                  'id': null,
                  'contentId': 21,
                }
              ];
        return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'LatestContent': items,
                'currentPage': 0,
                'totalPages': 1,
                'totalElements': 1,
                'hasNext': false,
                'hasPrevious': false,
              },
            }),
            200);
      });
      await http.runWithClient(() async {
        await provider.loadLandingContent();
        expect(provider.latestContent.map(catalogueIdentity), ['SHORT_FILM_21']);
        expect(provider.hasMoreLatest, isFalse, reason: 'hasNext=false stops paging');
        await provider.loadMoreLatestContent();
        await provider.loadLatestContentByType('MINI SERIES');
      }, () => client);
      final latest = provider.latestContent;
      provider.dispose();

      final miniCall = requests.lastWhere((r) => r.url.path.endsWith('/Latest'));
      expect(miniCall.url.queryParameters['type'], 'MINI_SERIES');
      expect(
          requests.where((r) =>
              r.url.path.endsWith('/Latest') && r.url.queryParameters['page'] != '0'),
          isEmpty,
          reason: 'no next-page request after hasNext=false');
      expect(latest.single.title, 'Mini Three');
      expect(catalogueIdentity(latest.single), 'MINI_SERIES_3');
      expect(latest.single.posterUrlList, isNotEmpty);
      expect(latest.single.price, isNull);
      expect(latest.single.trailerUrl, isNull);
    });

    test('empty catalogue page is an empty state, not an error', () {
      expect(
        isEmptyCataloguePage({
          'success': false,
          'statusCode': 200,
          'message': 'No content found',
          'data': null,
        }),
        isTrue,
      );
      expect(
        isEmptyCataloguePage({
          'success': true,
          'data': {'LatestContent': [], 'hasNext': false},
        }),
        isTrue,
      );
      expect(
        isEmptyCataloguePage({
          'success': false,
          'statusCode': 500,
          'message': 'Internal server error',
          'data': null,
        }),
        isFalse,
        reason: 'a failure is not an empty catalogue',
      );
      expect(
        isEmptyCataloguePage({
          'success': true,
          'data': {
            'LatestContent': [item(1, 'MOVIE')]
          },
        }),
        isFalse,
      );
    });

    test('empty Latest page does not call the fallback endpoints', () async {
      final requests = <Uri>[];
      final provider = WebLandingProvider();
      await http.runWithClient(
        () => provider.loadLatestContentByType('MOVIE'),
        () => MockClient((request) async {
          requests.add(request.url);
          return http.Response(
              jsonEncode({'success': false, 'statusCode': 200, 'message': 'No content found', 'data': null}),
              200);
        }),
      );
      expect(provider.latestContent, isEmpty);
      expect(provider.hasMoreLatest, isFalse);
      expect(provider.isLoadingLatest, isFalse, reason: 'no endless spinner');
      provider.dispose();
      expect(requests, hasLength(1));
    });

    test('Mini-Series trailer lookup never queries the movie APIs', () async {
      final requests = <Uri>[];
      final provider = WebLandingProvider();
      final mini = Content(id: 7, title: 'Mini Seven', type: 'MINI SERIES');
      final result = await http.runWithClient(
        () => provider.loadContentWithTrailer(mini),
        () => MockClient((request) async {
          requests.add(request.url);
          return http.Response('{}', 200);
        }),
      );
      provider.dispose();
      expect(result.trailerUrl, isNull);
      expect(requests, isEmpty);
    });

    test('legacy scan does not return a Mini-Series for a movie id', () async {
      final provider = WebLandingProvider();
      final found = await http.runWithClient(
        () => provider.findPublicContent(7),
        () => MockClient((request) async => http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'LatestContent': [
                  {'id': 7, 'title': 'Mini Seven', 'totalParts': 3},
                ],
                'hasNext': false,
              },
            }),
            200)),
      );
      provider.dispose();
      expect(found, isNull);
    });
  });

  test('public review (getAll/pages) without userId parses safely', () {
    final page = {
      'content': [
        {'reviewId': 30, 'contentId': 33, 'rating': 5, 'title': '', 'comment': 'Nice', 'createdAt': 1797231011000},
      ],
      'last': true,
      'totalElements': 1,
    };
    final review = Review.fromJson(
        Map<String, dynamic>.from((page['content'] as List).single as Map));
    expect(review.reviewId, 30);
    expect(review.userId, isNull, reason: 'removed from the public projection');
    expect(review.username, isNull);
    expect(review.comment, 'Nice');
  });
}

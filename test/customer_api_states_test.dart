// Loading / empty / error state transitions of customer-facing API screens.
//
// Providers that build their own ApiHelper are driven through
// `http.runWithClient` (ApiHelper uses the top-level http functions), the
// bookmark provider through its injectable ApiHelper.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ott/app/core/constant/prefrense_constant.dart';
import 'package:ott/app/core/network/anti_piracy_api_client.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/pages/bookmarks%20page/bookmark_page.dart';
import 'package:ott/app/pages/gifted%20movies%20page/GiftDetailsPage.dart';
import 'package:ott/app/provider/bookmarkProvider.dart';
import 'package:ott/app/provider/giftProvider.dart';
import 'package:ott/app/provider/purchaseContentProvider.dart';
import 'package:ott/app/provider/purchase_history_provider.dart';
import 'package:ott/app/provider/ticketProvider.dart';
import 'package:ott/app/provider/userProvider.dart';
import 'package:ott/app/widgets/api_error_view.dart';
import 'package:ott/data/models/content.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// ApiHelper whose GET/POST/DELETE answers come from [handler].
class _FakeApiHelper extends ApiHelper {
  _FakeApiHelper(this.handler);

  http.Response Function(String method, String url) handler;
  final List<String> calls = [];

  Future<http.Response> _answer(String method, String url) async {
    calls.add('$method $url');
    return handler(method, url);
  }

  @override
  Future<dynamic> getApi(String url) => _answer('GET', url);

  @override
  Future<dynamic> postApi(String url) => _answer('POST', url);

  @override
  Future<dynamic> deleteApi(String url) => _answer('DELETE', url);
}

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status,
        headers: {'content-type': 'application/json; charset=utf-8'});

Future<T> _withHttp<T>(
  Future<T> Function() body,
  Future<http.Response> Function(http.Request request) handler,
) =>
    http.runWithClient(body, () => MockClient(handler));

Widget _app(Widget child) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: child,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final lang = lookupAppLocalizations(const Locale('en'));

  setUp(() {
    SharedPreferences.setMockInitialValues({
      SharedPreferencesConstant.currentUser: jsonEncode({'id': 7}),
    });
  });

  group('BookmarkProvider', () {
    test('nothing loaded before the first fetch (no empty state yet)', () {
      final provider = BookmarkProvider(apiHelper: _FakeApiHelper((_, __) {
        throw StateError('no request expected');
      }));
      expect(provider.hasLoadedMovies, isFalse);
      expect(provider.hasLoadedShorts, isFalse);
      expect(provider.moviesFailure, isNull);
      expect(provider.isLoading, isFalse);
    });

    test('movie and short fetches track their own loading flags', () async {
      final provider = BookmarkProvider(
        apiHelper: _FakeApiHelper((_, url) => _json(
              url.contains('hort')
                  ? {'success': true, 'data': []}
                  : {'isSuccess': true, 'data': []},
            )),
      );
      final movies = provider.getUserBookmarks();
      final shorts = provider.getUserBookmarkShort();
      expect(provider.isMoviesLoading, isTrue);
      expect(provider.isShortsLoading, isTrue);
      await movies;
      await shorts;
      expect(provider.isLoading, isFalse);
      expect(provider.hasLoadedMovies, isTrue);
      expect(provider.hasLoadedShorts, isTrue);
    });

    test('failure is reported (not empty) with the backend message', () async {
      final provider = BookmarkProvider(
        apiHelper: _FakeApiHelper((_, __) =>
            _json({'isSuccess': false, 'message': 'Bookmarks are paused'})),
      );
      await provider.getUserBookmarks();
      expect(provider.hasLoadedMovies, isFalse);
      expect(provider.moviesFailure?.kind, ApiErrorKind.businessFailure);
      expect(provider.moviesFailure?.message(lang), 'Bookmarks are paused');
      expect(provider.isMoviesLoading, isFalse);
    });

    test('failed refresh keeps loaded bookmarks', () async {
      final api = _FakeApiHelper((_, __) => _json({
            'isSuccess': true,
            'data': [
              {'id': 1, 'title': 'One', 'type': 'MOVIE'}
            ],
          }));
      final provider = BookmarkProvider(apiHelper: api);
      await provider.getUserBookmarks();
      expect(provider.bookmarksList, hasLength(1));

      api.handler = (_, __) => _json({'message': 'down'}, 503);
      await provider.getUserBookmarks();
      expect(provider.bookmarksList, hasLength(1));
      expect(provider.moviesFailure?.kind, ApiErrorKind.serviceUnavailable);
    });

    test('optimistic toggle is rolled back when the server rejects it',
        () async {
      final provider = BookmarkProvider(
        apiHelper: _FakeApiHelper((_, __) =>
            _json({'isSuccess': false, 'message': 'Limit reached'})),
      );
      final failure = await provider.toggleBookmark(Content(id: 5));
      expect(provider.isBookmarkedLocally(5), isFalse);
      expect(failure?.message(lang), 'Limit reached');
    });

    test('confirmed toggle keeps the change and returns null', () async {
      final provider = BookmarkProvider(
        apiHelper: _FakeApiHelper((_, __) => _json({'isSuccess': true})),
      );
      expect(await provider.toggleBookmark(Content(id: 5)), isNull);
      expect(provider.isBookmarkedLocally(5), isTrue);
    });

    testWidgets('page: loader first, then error view whose retry refetches',
        (tester) async {
      var fail = true;
      final api = _FakeApiHelper((_, url) {
        if (fail) return _json({'message': 'x'}, 500);
        return _json(url.contains('hort')
            ? {'success': true, 'data': []}
            : {'isSuccess': true, 'data': []});
      });
      final provider = BookmarkProvider(apiHelper: api);
      await tester.pumpWidget(_app(ChangeNotifierProvider.value(
        value: provider,
        child: const BookmarkPage(),
      )));
      // First frame: no request completed yet -> loader, not "no bookmarks".
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text(lang.bookmarkNoBookmarksAdded), findsNothing);

      await tester.runAsync(() => Future<void>.delayed(
            const Duration(milliseconds: 50),
          ));
      await tester.pump();
      expect(find.byType(ApiErrorView), findsOneWidget);
      expect(find.text(lang.bookmarkNoBookmarksAdded), findsNothing);

      fail = false;
      final before = api.calls.length;
      await tester.tap(find.byKey(const ValueKey('api-error-retry')));
      await tester.runAsync(() => Future<void>.delayed(
            const Duration(milliseconds: 50),
          ));
      await tester.pump();
      expect(api.calls.length, greaterThan(before));
      expect(find.text(lang.bookmarkNoBookmarksAdded), findsOneWidget);
    });
  });

  group('PurchaseContentProvider (watchlist)', () {
    test('gifted failure is a failure, not the cached Available list',
        () async {
      final provider = PurchaseContentProvider();
      final result = await _withHttp(
        () => provider.getPurchaseContent(isGifted: true),
        (_) async => _json({'message': 'Gift service unavailable'}, 503),
      );
      expect(result['success'], isFalse);
      expect(result['failure'], isA<ApiFailure>());
      expect(result['message'], 'Gift service unavailable');
      expect(provider.hasListFor(isGifted: true), isFalse);
    });

    test('success marks which filter the list belongs to', () async {
      final provider = PurchaseContentProvider();
      final result = await _withHttp(
        () => provider.getPurchaseContent(isExpired: true),
        (_) async => _json({
          'success': true,
          'data': {'userContent': []},
        }),
      );
      expect(result['success'], isTrue);
      expect(provider.hasListFor(isExpired: true), isTrue);
      expect(provider.hasListFor(), isFalse);
      expect(provider.hasListFor(isGifted: true), isFalse);
    });

    test('success:false reports the backend reason', () async {
      final provider = PurchaseContentProvider();
      final result = await _withHttp(
        () => provider.getPurchaseContent(isGifted: true),
        (_) async => _json({'success': false, 'message': 'Not allowed now'}),
      );
      expect(result['success'], isFalse);
      expect(result['message'], 'Not allowed now');
      expect(provider.hasListFor(isGifted: true), isFalse);
    });

    test('saveUserContent: backend success without purchase data is success',
        () async {
      final provider = PurchaseContentProvider();
      final result = await _withHttp(
        () => provider.saveUserContent(Content(id: 3, price: 49)),
        (_) async => _json({'success': true, 'data': {}}),
      );
      expect(result['success'], isTrue);
      expect(result['message'], lang.billingPurchaseSuccessful);
      expect(provider.isSavingContent, isFalse);
    });

    test('saveUserContent: missing user resets the saving flag', () async {
      SharedPreferences.setMockInitialValues({});
      final provider = PurchaseContentProvider();
      final result = await provider.saveUserContent(Content(id: 3, price: 1));
      expect(result['success'], isFalse);
      expect(provider.isSavingContent, isFalse);
    });
  });

  group('GiftProvider', () {
    test('details state is separate from the list and per gift', () async {
      final provider = GiftProvider();
      await _withHttp(
        () => provider.getByMasterId(11),
        (_) async => _json({'message': 'Gift details are unavailable'}, 500),
      );
      expect(provider.detailsFailureFor(11)?.message(lang),
          'Gift details are unavailable');
      expect(provider.historyFailure, isNull);
      expect(provider.isLoading, isFalse);
      expect(provider.giftMasterFor(11), isNull);
      expect(provider.detailsFailureFor(12), isNull);
    });

    test('history failure keeps "loaded" false (no empty state)', () async {
      final provider = GiftProvider();
      await _withHttp(
        () => provider.fetchGiftHistory(),
        (_) async => _json({'success': false, 'message': 'Try later'}),
      );
      expect(provider.hasLoadedHistory, isFalse);
      expect(provider.historyFailure?.message(lang), 'Try later');
    });

    test('saveUserGift non-200 uses the backend message', () async {
      final provider = GiftProvider();
      final result = await _withHttp(
        () => provider.saveUserGift(Content(id: 1, price: 10), 2),
        (_) async => _json({'message': 'Gift limit reached'}, 409),
      );
      expect(result['success'], isFalse);
      expect(result['message'], 'Gift limit reached');
    });

    testWidgets('details page: loader (not "no details") before the response',
        (tester) async {
      final provider = GiftProvider();
      await tester.pumpWidget(_app(ChangeNotifierProvider.value(
        value: provider,
        child: const GiftDetailsPage(giftMasterId: 99),
      )));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text(lang.giftNoDetailsFound), findsNothing);
    });
  });

  group('TicketProvider', () {
    test('loading starts immediately; failure is not "no tickets"', () async {
      final provider = TicketProvider();
      expect(provider.hasLoadedTickets, isFalse);
      final future = _withHttp(
        () {
          final f = provider.getRaisedTicketByUserId();
          expect(provider.isLoadingTickets, isTrue);
          return f;
        },
        (_) async => _json({'message': 'Support is offline'}, 503),
      );
      final result = await future;
      expect(provider.isLoadingTickets, isFalse);
      expect(provider.hasLoadedTickets, isFalse);
      expect(provider.ticketsFailure?.message(lang), 'Support is offline');
      expect(result['message'], 'Support is offline');
    });

    test('raiseTicket failure shows the backend reason', () async {
      final provider = TicketProvider();
      provider.topicController.text = 'My video does not play at all';
      final result = await _withHttp(
        () => provider.raiseTicket(),
        (_) async => _json({'message': 'Too many open tickets'}, 422),
      );
      expect(result['message'], 'Too many open tickets');
      expect(provider.isSubmitting, isFalse);
    });

    test('deleteTicket non-200 uses the backend message', () async {
      final provider = TicketProvider();
      final result = await _withHttp(
        () => provider.deleteTicket(4),
        (_) async => _json({'message': 'Ticket already closed'}, 409),
      );
      expect(result['success'], isFalse);
      expect(result['message'], 'Ticket already closed');
    });
  });

  group('UserProvider', () {
    test('delete account: HTTP 200 + success:false is a failure', () async {
      final provider = UserProvider();
      Object? error;
      await _withHttp(
        () async {
          try {
            await provider.deleteUser(7);
          } catch (e) {
            error = e;
          }
        },
        (_) async =>
            _json({'success': false, 'message': 'Active plan, cannot delete'}),
      );
      expect(error, isA<ApiException>());
      expect((error as ApiException).failure.backendMessage,
          'Active plan, cannot delete');
    });

    test('updateUserLang 409 keeps the backend message', () async {
      final provider = UserProvider();
      final result = await _withHttp(
        () => provider.updateUserLang(['Hindi']),
        (_) async => _json({'message': 'Language list is locked'}, 409),
      );
      expect(result['message'], 'Language list is locked');
    });
  });

  test('PurchaseHistoryProvider: not loaded before the first fetch', () {
    final provider = PurchaseHistoryProvider();
    expect(provider.hasLoaded, isFalse);
    expect(provider.items, isEmpty);
  });

  group('AntiPiracyApiClient device calls', () {
    AntiPiracyApiClient client(http.Response response) => AntiPiracyApiClient(
          client: MockClient((_) async => response),
          tokenProvider: () async => 'token',
        );

    test('device list rejection uses the backend message', () async {
      await expectLater(
        client(_json({'message': 'Device service paused'}, 409))
            .getDevices(currentDeviceId: 'd1'),
        throwsA(isA<SecurePlaybackException>().having(
            (e) => e.userMessage, 'userMessage', 'Device service paused')),
      );
    });

    test('remove device 500 without message: general server text', () async {
      await expectLater(
        client(http.Response('', 500)).removeDevice('d1'),
        throwsA(isA<SecurePlaybackException>().having(
            (e) => e.userMessage, 'userMessage', lang.apiErrServer)),
      );
    });
  });
}

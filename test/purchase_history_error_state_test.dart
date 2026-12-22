import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ott/app/core/constant/prefrense_constant.dart';
import 'package:ott/app/pages/profile%20page/PurchaseHistoryPage.dart';
import 'package:ott/app/provider/purchase_history_provider.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Map<String, dynamic> _purchase({
  required int id,
  int userId = 3,
  int contentId = 10,
  String title = 'Test Movie',
  String contentType = 'MOVIE',
  num amount = 49,
}) =>
    {
      'id': id,
      'userId': userId,
      'amount': amount,
      'purchaseDate': 1797368687000,
      'content': {
        'id': contentId,
        'title': title,
        'type': contentType,
      },
      'contentType': contentType,
      'itemTitle': title,
      'paymentMethod': 'WALLET',
      'invoiceUrl': 'https://example.com/inv/$id.pdf',
      'invoice': {
        'invoiceId': 'INV-$id',
        'invoiceNumber': 'INV-$id',
        'invoiceUrl': 'https://example.com/inv/$id.pdf',
      },
      'expiryDate': 1797973487000,
    };

Future<T> _withHttp<T>(
  Future<T> Function() body,
  Future<http.Response> Function(http.Request request) handler,
) =>
    http.runWithClient(body, () => MockClient(handler));

Widget _wrapPage(PurchaseHistoryProvider provider) {
  final themeProvider = ThemeProvider(isDark: false);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<ThemeProvider>.value(value: themeProvider),
      ChangeNotifierProvider<PurchaseHistoryProvider>.value(value: provider),
    ],
    child: MaterialApp(
      theme: themeProvider.getTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const PurchaseHistoryPage(),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      SharedPreferencesConstant.currentUser: jsonEncode({'id': 3}),
      SharedPreferencesConstant.authToken: 'test-jwt',
    });
  });

  group('PurchaseHistoryProvider error & concurrency states', () {
    test('stale failing request never overrides newer successful load',
        () async {
      final slowFail = Completer<http.Response>();
      var callCount = 0;
      final provider = PurchaseHistoryProvider();

      await _withHttp(
        () async {
          final first = provider.fetchPurchaseHistory();
          await Future<void>.delayed(Duration.zero);
          final second = provider.fetchPurchaseHistory();

          final secondRes = await second;
          expect(secondRes['success'], isTrue);
          expect(provider.items.length, 1);
          expect(provider.error, isNull);

          // Older slow request now fails with HTTP 500.
          slowFail.complete(_json({'message': 'Internal server error'}, 500));
          await first;

          expect(provider.items.length, 1);
          expect(provider.error, isNull);
          expect(provider.isLoading, isFalse);
        },
        (_) async {
          callCount++;
          if (callCount == 1) return slowFail.future;
          return _json({
            'success': true,
            'data': [_purchase(id: 1, title: 'Fresh Movie')],
          });
        },
      );
    });

    test('stale filter response is discarded after switching back to All',
        () async {
      final moviesResponse = Completer<http.Response>();
      final provider = PurchaseHistoryProvider();

      await _withHttp(
        () async {
          await provider.fetchPurchaseHistory();
          expect(provider.items.first.id, 1);

          final moviesFuture = provider.setSelectedType('Movies');
          await Future<void>.delayed(Duration.zero);
          final allFuture = provider.setSelectedType('All');

          await allFuture;
          expect(provider.selectedType, 'All');
          expect(provider.items.first.id, 1);

          moviesResponse.complete(_json({
            'success': true,
            'data': [_purchase(id: 99, title: 'Stale Filter Item')],
          }));
          await moviesFuture;

          expect(provider.items.first.id, 1);
          expect(provider.error, isNull);
        },
        (request) async {
          final type = request.url.queryParameters['type'];
          if (type == 'Movies') return moviesResponse.future;
          return _json({
            'success': true,
            'data': [_purchase(id: 1, title: 'All Item')],
          });
        },
      );
    });

    test('post-delete 500 silent refresh keeps remaining items without error',
        () async {
      var deleted = false;
      final provider = PurchaseHistoryProvider();

      await _withHttp(
        () async {
          await provider.fetchPurchaseHistory();
          expect(provider.items.length, 2);

          final res = await provider.deletePurchaseHistory(provider.items.first);
          expect(res.success, isTrue);
          expect(provider.items.length, 1);
          expect(provider.items.first.id, 9);
          expect(provider.error, isNull);
        },
        (request) async {
          if (request.method == 'DELETE') {
            deleted = true;
            return _json({
              'success': true,
              'statusCode': 200,
              'message': 'Purchase history deleted successfully.',
              'data': {'userId': 3, 'purchaseId': 8, 'deleted': true},
            });
          }
          if (deleted) {
            return _json({'message': 'Internal server error'}, 500);
          }
          return _json({
            'success': true,
            'data': [
              _purchase(id: 8, title: 'Deleted Item'),
              _purchase(id: 9, title: 'Remaining Item'),
            ],
          });
        },
      );
    });

    test('genuine 500 on manual refresh keeps same-query items and sets error; Retry clears it',
        () async {
      var failRefresh = false;
      final provider = PurchaseHistoryProvider();

      await _withHttp(
        () async {
          await provider.fetchPurchaseHistory();
          expect(provider.items.length, 1);
          expect(provider.error, isNull);

          failRefresh = true;
          await provider.fetchPurchaseHistory();
          expect(provider.items.length, 1);
          expect(provider.error, 'Failed to load purchase history.');

          failRefresh = false;
          await provider.fetchPurchaseHistory();
          expect(provider.items.length, 1);
          expect(provider.error, isNull);
        },
        (_) async {
          if (failRefresh) {
            return _json({'message': 'Internal server error'}, 500);
          }
          return _json({
            'success': true,
            'data': [_purchase(id: 1, title: 'Loaded Item')],
          });
        },
      );
    });

    test('HTTP 200 with success=false is handled as failure without wiping same-query items',
        () async {
      var returnBusinessFailure = false;
      final provider = PurchaseHistoryProvider();

      await _withHttp(
        () async {
          await provider.fetchPurchaseHistory();
          expect(provider.items.length, 1);

          returnBusinessFailure = true;
          final res = await provider.fetchPurchaseHistory();
          expect(res['success'], isFalse);
          expect(provider.items.length, 1);
          expect(provider.error, 'Service temporarily unavailable.');
        },
        (_) async {
          if (returnBusinessFailure) {
            return _json({
              'success': false,
              'message': 'Service temporarily unavailable.',
            }, 200);
          }
          return _json({
            'success': true,
            'data': [_purchase(id: 1)],
          });
        },
      );
    });

    test('earlier in-flight GET cannot resurrect a deleted item', () async {
      final staleGet = Completer<http.Response>();
      var getCount = 0;
      var deleted = false;
      final provider = PurchaseHistoryProvider();

      await _withHttp(
        () async {
          await provider.fetchPurchaseHistory();
          expect(provider.items.length, 2);

          final refreshBeforeDelete = provider.fetchPurchaseHistory();
          await Future<void>.delayed(Duration.zero);

          final del = await provider.deletePurchaseHistory(provider.items.first);
          expect(del.success, isTrue);
          expect(provider.items.map((e) => e.id).toList(), [9]);

          staleGet.complete(_json({
            'success': true,
            'data': [_purchase(id: 8), _purchase(id: 9)],
          }));
          await refreshBeforeDelete;

          expect(provider.items.map((e) => e.id).toList(), [9]);
          expect(provider.error, isNull);
        },
        (request) async {
          if (request.method == 'DELETE') {
            deleted = true;
            return _json({
              'success': true,
              'statusCode': 200,
              'message': 'Purchase history deleted successfully.',
              'data': {'userId': 3, 'purchaseId': 8, 'deleted': true},
            });
          }
          getCount++;
          if (getCount == 2) return staleGet.future;
          return _json({
            'success': true,
            'data': deleted
                ? [_purchase(id: 9)]
                : [_purchase(id: 8), _purchase(id: 9)],
          });
        },
      );
    });
  });

  group('PurchaseHistoryPage error banner widget behavior', () {
    testWidgets(
        'shows compact banner on genuine refresh 500, hides it after Retry succeeds',
        (tester) async {
      var shouldFail = false;
      final provider = PurchaseHistoryProvider();

      await _withHttp(
        () async {
          await tester.pumpWidget(_wrapPage(provider));
          await tester.pumpAndSettle();

          expect(find.text('Loaded Item'), findsOneWidget);
          expect(find.text('Try Again'), findsNothing);

          shouldFail = true;
          await provider.fetchPurchaseHistory();
          await tester.pumpAndSettle();

          expect(find.text('Loaded Item'), findsOneWidget);
          expect(find.text('Failed to load purchase history.'), findsOneWidget);
          expect(find.text('Try Again'), findsOneWidget);

          shouldFail = false;
          await tester.tap(find.text('Try Again'));
          await tester.pumpAndSettle();

          expect(find.text('Loaded Item'), findsOneWidget);
          expect(find.text('Failed to load purchase history.'), findsNothing);
          expect(find.text('Try Again'), findsNothing);
        },
        (_) async {
          if (shouldFail) {
            return _json({'message': 'Internal server error'}, 500);
          }
          return _json({
            'success': true,
            'data': [_purchase(id: 1, title: 'Loaded Item')],
          });
        },
      );
    });
  });
}

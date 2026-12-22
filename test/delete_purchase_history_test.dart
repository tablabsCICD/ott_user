import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/constant/prefrense_constant.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/repositories/purchase_history_repository.dart';
import 'package:ott/app/core/services/purchase_history_service.dart';
import 'package:ott/app/pages/profile%20page/PurchaseHistoryPage.dart';
import 'package:ott/app/provider/purchase_history_provider.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/widgets/delete_purchase_history_dialog.dart';
import 'package:ott/data/models/response/purchase_history_response.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Map<String, dynamic> _samplePurchase({
  int id = 55,
  int userId = 3,
  int contentId = 1,
  String title = 'Yeshu – A Divine Tale',
  String contentType = 'SHORT',
  num amount = 0,
  String? transactionId,
  String? paymentMethod,
  String? purchaseType,
  String? invoiceUrl,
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
      'transactionId': transactionId,
      'purchaseType': purchaseType,
      'paymentMethod': paymentMethod,
      'invoiceUrl': invoiceUrl,
      'expiryDate': 1797973487000,
    };

Map<String, dynamic> _deleteSuccessBody({
  int userId = 3,
  int purchaseId = 55,
  bool deleted = true,
  bool success = true,
  String message = 'Purchase history deleted successfully.',
}) =>
    {
      'success': success,
      'message': message,
      'statusCode': 200,
      'data': {
        'userId': userId,
        'purchaseId': purchaseId,
        'deleted': deleted,
      },
    };

Future<T> _withHttp<T>(
  Future<T> Function() body,
  Future<http.Response> Function(http.Request request) handler,
) =>
    http.runWithClient(body, () => MockClient(handler));

Widget _wrapWithApp({
  required Widget child,
  required PurchaseHistoryProvider provider,
  bool isDark = false,
}) {
  final themeProvider = ThemeProvider(isDark: isDark);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<ThemeProvider>.value(value: themeProvider),
      ChangeNotifierProvider<PurchaseHistoryProvider>.value(value: provider),
    ],
    child: Consumer<ThemeProvider>(
      builder: (_, tp, __) => MaterialApp(
        theme: tp.getTheme,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: child,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      SharedPreferencesConstant.currentUser: jsonEncode({'id': 3}),
      SharedPreferencesConstant.authToken: 'test-jwt-token',
    });
  });

  group('ApiConstant & Response Models', () {
    test('deletePurchaseHistory builds exact URL using baseUrl', () {
      expect(
        ApiConstant.deletePurchaseHistory(3, 55),
        '${ApiConstant.baseUrl}api/purchase-history/3/55',
      );
    });

    test('purchaseHistory keeps existing URL when pagination args omitted', () {
      final url = ApiConstant.purchaseHistory(3, '2026-01-01', '2026-01-31', 'All');
      expect(
        url,
        '${ApiConstant.baseUrl}api/purchase-history?userId=3&fromDate=2026-01-01&toDate=2026-01-31',
      );
    });

    test('purchaseHistory appends page and size when provided', () {
      final url = ApiConstant.purchaseHistory(
        3,
        '2026-01-01',
        '2026-01-31',
        'Movies',
        page: 2,
        size: 10,
      );
      expect(
        url,
        '${ApiConstant.baseUrl}api/purchase-history?userId=3&fromDate=2026-01-01&toDate=2026-01-31&type=Movies&page=2&size=10',
      );
    });

    test('PurchaseHistoryItem handles zero amount and null optional fields', () {
      final item = PurchaseHistoryItem.fromJson(_samplePurchase(
        amount: 0,
        transactionId: null,
        purchaseType: null,
        invoiceUrl: null,
      ));
      expect(item.id, 55);
      expect(item.userId, 3);
      expect(item.amount, 0.0);
      expect(item.transactionId, isNull);
      expect(item.purchaseType, isNull);
      expect(item.invoiceUrl, isNull);
      expect(item.giftedByName, isNull);
      expect(item.expiryDate, isNotNull);
    });

    test('PurchaseHistoryResponse parses paginated metadata', () {
      final response = PurchaseHistoryResponse.fromJson({
        'success': true,
        'statusCode': 200,
        'data': {
          'items': [_samplePurchase(id: 55), _samplePurchase(id: 56)],
          'page': 1,
          'size': 2,
          'totalElements': 12,
          'totalPages': 6,
        },
      });
      expect(response.isPaginated, isTrue);
      expect(response.data.length, 2);
      expect(response.currentPage, 1);
      expect(response.pageSize, 2);
      expect(response.totalCount, 12);
      expect(response.totalPages, 6);
    });
  });

  group('PurchaseHistoryService', () {
    test('sends DELETE with Bearer token, Accept header, and empty body',
        () async {
      http.Request? captured;
      final service = PurchaseHistoryService(apiHelper: ApiHelper());

      final result = await _withHttp(
        () => service.deletePurchaseHistory(userId: 3, purchaseId: 55),
        (request) async {
          captured = request;
          return _json(_deleteSuccessBody(userId: 3, purchaseId: 55));
        },
      );

      expect(result.success, isTrue);
      expect(result.statusCode, 200);
      expect(result.message, 'Purchase history deleted successfully.');
      expect(result.data?.userId, 3);
      expect(result.data?.purchaseId, 55);
      expect(result.data?.deleted, isTrue);

      expect(captured, isNotNull);
      expect(captured!.method, 'DELETE');
      expect(captured!.url.path, '/ott/api/purchase-history/3/55');
      expect(captured!.headers['Authorization'], 'Bearer test-jwt-token');
      expect(captured!.headers['Accept'], 'application/json');
      expect(captured!.body, isEmpty);
    });

    test('rejects 200 when deleted=false or IDs mismatch', () async {
      final service = PurchaseHistoryService();

      final notDeleted = await _withHttp(
        () => service.deletePurchaseHistory(userId: 3, purchaseId: 55),
        (_) async => _json(_deleteSuccessBody(deleted: false)),
      );
      expect(notDeleted.success, isFalse);

      final wrongUser = await _withHttp(
        () => service.deletePurchaseHistory(userId: 3, purchaseId: 55),
        (_) async => _json(_deleteSuccessBody(userId: 99, purchaseId: 55)),
      );
      expect(wrongUser.success, isFalse);

      final wrongPurchase = await _withHttp(
        () => service.deletePurchaseHistory(userId: 3, purchaseId: 55),
        (_) async => _json(_deleteSuccessBody(userId: 3, purchaseId: 1)),
      );
      expect(wrongPurchase.success, isFalse);

      final successFalse = await _withHttp(
        () => service.deletePurchaseHistory(userId: 3, purchaseId: 55),
        (_) async => _json(_deleteSuccessBody(success: false)),
      );
      expect(successFalse.success, isFalse);
    });

    test('handles 400, 401, 403, 404, 500 error responses accurately', () async {
      final service = PurchaseHistoryService();
      final cases = <int, String>{
        400: 'Invalid user ID or purchase ID.',
        401: 'Authentication required.',
        403: 'You are not authorized to delete this purchase history.',
        404: 'Purchase history not found.',
        500: 'Unable to delete purchase history. Please try again.',
      };

      for (final entry in cases.entries) {
        final result = await _withHttp(
          () => service.deletePurchaseHistory(userId: 3, purchaseId: 55),
          (_) async => _json({
            'success': false,
            'message': entry.value,
            'statusCode': entry.key,
            'data': null,
          }, entry.key),
        );
        expect(result.success, isFalse, reason: 'status ${entry.key}');
        expect(result.statusCode, entry.key);
        expect(result.message, entry.value);
      }
    });

    test('handles timeout and connection failures without raw exceptions',
        () async {
      final service = PurchaseHistoryService();

      final timeoutResult = await _withHttp(
        () => service.deletePurchaseHistory(userId: 3, purchaseId: 55),
        (_) async => throw TimeoutException('Request timed out'),
      );
      expect(timeoutResult.success, isFalse);
      expect(timeoutResult.errorKind, ApiErrorKind.timeout);
      expect(timeoutResult.message, isNot(contains('TimeoutException')));
      expect(timeoutResult.canRetry, isTrue);

      final networkResult = await _withHttp(
        () => service.deletePurchaseHistory(userId: 3, purchaseId: 55),
        (_) async => throw http.ClientException('Failed host lookup'),
      );
      expect(networkResult.success, isFalse);
      expect(networkResult.errorKind, ApiErrorKind.noInternet);
      expect(networkResult.message, isNot(contains('ClientException')));
      expect(networkResult.canRetry, isTrue);
    });

    test('uses same DELETE API for all supported content types', () async {
      final service = PurchaseHistoryService();
      final types = [
        'MOVIE',
        'SERIES',
        'SEASON',
        'EPISODE',
        'SHORT_FILM',
        'SHORT',
        'MINI_SERIES',
        'MINI_SERIES_EPISODE',
        'FULL_MINI_SERIES',
        'GIFT',
      ];
      for (var i = 0; i < types.length; i++) {
        final purchaseId = 100 + i;
        http.Request? captured;
        final result = await _withHttp(
          () => service.deletePurchaseHistory(userId: 3, purchaseId: purchaseId),
          (request) async {
            captured = request;
            return _json(_deleteSuccessBody(userId: 3, purchaseId: purchaseId));
          },
        );
        expect(result.success, isTrue, reason: types[i]);
        expect(captured!.method, 'DELETE');
        expect(captured!.url.path, '/ott/api/purchase-history/3/$purchaseId');
      }
    });
  });

  group('PurchaseHistoryRepository & Provider', () {
    test('blocks deletion when authenticated userId does not match item userId',
        () async {
      var httpCalled = false;
      final repo = PurchaseHistoryRepository();

      final result = await _withHttp(
        () => repo.deletePurchaseHistory(userId: 99, purchaseId: 55),
        (_) async {
          httpCalled = true;
          return _json(_deleteSuccessBody(userId: 99, purchaseId: 55));
        },
      );

      expect(httpCalled, isFalse);
      expect(result.success, isFalse);
      expect(result.statusCode, 403);
    });

    test('deletes only the selected purchaseId when content.id is duplicated',
        () async {
      final itemA = _samplePurchase(id: 55, contentId: 1, title: 'Yeshu');
      final itemB = _samplePurchase(id: 56, contentId: 1, title: 'Yeshu');
      var listItems = [itemA, itemB];
      final deleteUrls = <String>[];

      final provider = PurchaseHistoryProvider();
      await _withHttp(
        () async {
          await provider.fetchPurchaseHistory();
          expect(provider.items.length, 2);

          final result = await provider.deletePurchaseHistory(provider.items.first);
          expect(result.success, isTrue);
        },
        (request) async {
          if (request.method == 'DELETE') {
            deleteUrls.add(request.url.path);
            listItems = [itemB];
            return _json(_deleteSuccessBody(userId: 3, purchaseId: 55));
          }
          return _json({'success': true, 'data': listItems});
        },
      );

      // Must use purchaseId 55, NEVER content.id 1.
      expect(deleteUrls, ['/ott/api/purchase-history/3/55']);
      expect(provider.items.length, 1);
      expect(provider.items.first.id, 56);
    });

    test('prevents duplicate DELETE API calls for the same purchaseId',
        () async {
      final started = Completer<void>();
      final completer = Completer<http.Response>();
      var deleteCalls = 0;

      final provider = PurchaseHistoryProvider();
      await _withHttp(
        () async {
          await provider.fetchPurchaseHistory();
          final item = provider.items.first;

          final first = provider.deletePurchaseHistory(item);
          final second = provider.deletePurchaseHistory(item);

          final secondResult = await second;
          expect(secondResult.success, isFalse);

          await started.future;
          expect(deleteCalls, 1);

          completer.complete(_json(_deleteSuccessBody(userId: 3, purchaseId: 55)));
          final firstResult = await first;
          expect(firstResult.success, isTrue);
          expect(deleteCalls, 1);
        },
        (request) async {
          if (request.method == 'DELETE') {
            deleteCalls++;
            if (!started.isCompleted) started.complete();
            return completer.future;
          }
          return _json({
            'success': true,
            'data': deleteCalls == 0 ? [_samplePurchase(id: 55)] : [],
          });
        },
      );
    });

    test('401 invokes unauthorized session-expiration handler without removing',
        () async {
      String? expiredMessage;
      final provider = PurchaseHistoryProvider(
        onUnauthorized: (msg) async => expiredMessage = msg,
      );

      await _withHttp(
        () async {
          await provider.fetchPurchaseHistory();
          final result = await provider.deletePurchaseHistory(provider.items.first);
          expect(result.isUnauthorized, isTrue);
        },
        (request) async {
          if (request.method == 'DELETE') {
            return _json({
              'success': false,
              'message': 'Authentication required.',
              'statusCode': 401,
              'data': null,
            }, 401);
          }
          return _json({'success': true, 'data': [_samplePurchase(id: 55)]});
        },
      );

      expect(expiredMessage, 'Authentication required.');
      expect(provider.items.length, 1);
    });

    test('404 refreshes stale purchase history list', () async {
      var getCalls = 0;
      final provider = PurchaseHistoryProvider();

      await _withHttp(
        () async {
          await provider.fetchPurchaseHistory();
          expect(provider.items.length, 1);

          final result = await provider.deletePurchaseHistory(provider.items.first);
          expect(result.isNotFound, isTrue);
          expect(getCalls, 2);
          expect(provider.items, isEmpty);
        },
        (request) async {
          if (request.method == 'DELETE') {
            return _json({
              'success': false,
              'message': 'Purchase history not found.',
              'statusCode': 404,
              'data': null,
            }, 404);
          }
          getCalls++;
          return _json({
            'success': true,
            'data': getCalls == 1 ? [_samplePurchase(id: 55)] : [],
          });
        },
      );
    });

    test('deleting last item on paginated page > 0 loads previous valid page',
        () async {
      final requestedPages = <String?>[];
      var deleted = false;
      final provider = PurchaseHistoryProvider();

      await _withHttp(
        () async {
          await provider.fetchPurchaseHistory();
          expect(provider.isPaginated, isTrue);
          expect(provider.currentPage, 1);
          expect(provider.totalCount, 2);

          final result = await provider.deletePurchaseHistory(provider.items.first);
          expect(result.success, isTrue);
          expect(provider.currentPage, 0);
          expect(provider.totalCount, 1);
          expect(provider.items.length, 1);
          expect(provider.items.first.id, 10);
        },
        (request) async {
          if (request.method == 'DELETE') {
            deleted = true;
            return _json(_deleteSuccessBody(userId: 3, purchaseId: 55));
          }
          final page = request.url.queryParameters['page'];
          requestedPages.add(page);
          if (!deleted) {
            return _json({
              'success': true,
              'data': {
                'items': [_samplePurchase(id: 55)],
                'page': 1,
                'size': 1,
                'totalElements': 2,
                'totalPages': 2,
              },
            });
          }
          return _json({
            'success': true,
            'data': {
              'items': [_samplePurchase(id: 10)],
              'page': 0,
              'size': 1,
              'totalElements': 1,
              'totalPages': 1,
            },
          });
        },
      );

      expect(requestedPages.last, '0');
    });
  });

  group('PurchaseHistoryPage & Delete Dialog Widgets', () {
    testWidgets('shows confirmation dialog, Cancel does not delete',
        (tester) async {
      var deleteCalls = 0;
      final provider = PurchaseHistoryProvider();

      await _withHttp(
        () async {
          await tester.pumpWidget(_wrapWithApp(
            child: const PurchaseHistoryPage(),
            provider: provider,
          ));
          await tester.pumpAndSettle();

          expect(find.text('Yeshu – A Divine Tale'), findsOneWidget);
          final deleteIcon = find.byKey(const ValueKey('delete_purchase_history_55'));
          expect(deleteIcon, findsOneWidget);

          await tester.tap(deleteIcon);
          await tester.pumpAndSettle();

          expect(find.text('Delete Purchase History?'), findsOneWidget);
          expect(
            find.text('Are you sure you want to remove this purchase from your history?'),
            findsOneWidget,
          );
          expect(
            find.text(
              'This will only remove the purchase from your history. Your content access will remain unchanged, and no refund will be issued.',
            ),
            findsOneWidget,
          );
          expect(find.text('Cancel'), findsOneWidget);
          expect(find.text('Delete'), findsOneWidget);

          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();

          expect(deleteCalls, 0);
          expect(find.text('Delete Purchase History?'), findsNothing);
          expect(find.text('Yeshu – A Divine Tale'), findsOneWidget);
        },
        (request) async {
          if (request.method == 'DELETE') {
            deleteCalls++;
            return _json(_deleteSuccessBody(userId: 3, purchaseId: 55));
          }
          return _json({
            'success': true,
            'data': [_samplePurchase(id: 55)],
          });
        },
      );
    });

    testWidgets(
        'successful delete removes card, shows snackbar, and displays empty state',
        (tester) async {
      var deleted = false;
      final provider = PurchaseHistoryProvider();

      await _withHttp(
        () async {
          await tester.pumpWidget(_wrapWithApp(
            child: const PurchaseHistoryPage(),
            provider: provider,
          ));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const ValueKey('delete_purchase_history_55')));
          await tester.pumpAndSettle();

          await tester.tap(find.text('Delete'));
          await tester.pumpAndSettle();

          expect(find.text('Delete Purchase History?'), findsNothing);
          expect(
            find.text('Purchase history deleted successfully.'),
            findsOneWidget,
          );
          expect(find.text('No purchases found'), findsOneWidget);
          expect(find.byType(PurchaseHistoryPage), findsOneWidget);
        },
        (request) async {
          if (request.method == 'DELETE') {
            deleted = true;
            return _json(_deleteSuccessBody(userId: 3, purchaseId: 55));
          }
          return _json({
            'success': true,
            'data': deleted ? [] : [_samplePurchase(id: 55)],
          });
        },
      );
    });

    testWidgets('failed delete (500) stops loading, shows error, allows retry',
        (tester) async {
      var attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showDeletePurchaseHistoryDialog(
                  context,
                  contentTitle: 'Yeshu – A Divine Tale',
                  onConfirmDelete: () async {
                    attempts++;
                    if (attempts == 1) {
                      return const DeletePurchaseHistoryResult(
                        success: false,
                        statusCode: 500,
                        message:
                            'Unable to delete purchase history. Please try again.',
                        errorKind: ApiErrorKind.serverError,
                      );
                    }
                    return const DeletePurchaseHistoryResult(
                      success: true,
                      statusCode: 200,
                      message: 'Purchase history deleted successfully.',
                    );
                  },
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(attempts, 1);
      expect(
        find.text('Unable to delete purchase history. Please try again.'),
        findsOneWidget,
      );
      expect(find.text('Delete'), findsOneWidget);

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(attempts, 2);
      expect(find.text('Delete Purchase History?'), findsNothing);
    });

    testWidgets('renders cleanly in Light and Dark themes on small device',
        (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final isDark in [false, true]) {
        final provider = PurchaseHistoryProvider();
        await _withHttp(
          () async {
            await tester.pumpWidget(
              KeyedSubtree(
                key: ValueKey('purchase_history_theme_$isDark'),
                child: _wrapWithApp(
                  child: const PurchaseHistoryPage(),
                  provider: provider,
                  isDark: isDark,
                ),
              ),
            );
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull,
                reason: isDark ? 'dark mode' : 'light mode');
            expect(
              find.byKey(const ValueKey('delete_purchase_history_55')),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey('delete_purchase_history_56')),
              findsOneWidget,
            );
          },
          (_) async => _json({
            'success': true,
            'data': [
              _samplePurchase(id: 55, paymentMethod: 'GIFT'),
              _samplePurchase(
                id: 56,
                amount: 99,
                invoiceUrl: 'https://example.com/invoice.pdf',
              ),
            ],
          }),
        );
      }
    });
  });
}

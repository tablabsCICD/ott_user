import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/widgets/api_error_view.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:ott/l10n/app_localizations_en.dart';

http.Response _res(int status, Object? body, {Map<String, String>? headers}) =>
    http.Response(body is String ? body : jsonEncode(body), status,
        headers: headers ?? const {});

void main() {
  final lang = AppLocalizationsEn();

  group('fromResponse', () {
    test('2xx without success:false is not a failure', () {
      expect(ApiErrors.fromResponse(_res(200, {'data': []})), isNull);
      expect(ApiErrors.fromResponse(_res(200, [1, 2])), isNull);
      expect(ApiErrors.fromResponse(_res(201, {'success': true})), isNull);
      expect(ApiErrors.fromResponse(_res(200, '')), isNull);
      expect(ApiErrors.fromResponse(_res(200, 'true')), isNull);
    });

    test('HTTP 200 with success:false keeps the backend message', () {
      final f = ApiErrors.fromResponse(_res(
          200, {'success': false, 'message': 'Insufficient wallet balance'}))!;
      expect(f.kind, ApiErrorKind.businessFailure);
      expect(f.message(lang), 'Insufficient wallet balance');
    });

    test('every status maps to its category and fallback', () {
      final expected = <int, (ApiErrorKind, String)>{
        400: (ApiErrorKind.badRequest, lang.apiErrBadRequest),
        401: (ApiErrorKind.unauthorized, lang.apiErrUnauthorized),
        403: (ApiErrorKind.forbidden, lang.apiErrForbidden),
        404: (ApiErrorKind.notFound, lang.apiErrNotFound),
        409: (ApiErrorKind.conflict, lang.apiErrConflict),
        422: (ApiErrorKind.validation, lang.apiErrValidation),
        429: (ApiErrorKind.tooManyRequests, lang.apiErrTooManyRequests),
        500: (ApiErrorKind.serverError, lang.apiErrServer),
        502: (ApiErrorKind.badGateway, lang.apiErrBadGateway),
        503: (ApiErrorKind.serviceUnavailable, lang.apiErrServiceUnavailable),
        504: (ApiErrorKind.gatewayTimeout, lang.apiErrGatewayTimeout),
        418: (ApiErrorKind.otherHttp, lang.apiErrUnexpected),
        507: (ApiErrorKind.serverError, lang.apiErrServer),
      };
      expected.forEach((status, e) {
        final f = ApiErrors.fromResponse(_res(status, ''))!;
        expect(f.kind, e.$1, reason: 'HTTP $status');
        expect(f.statusCode, status);
        expect(f.message(lang), e.$2, reason: 'HTTP $status');
        expect(f.isConnectivity, isFalse,
            reason: 'an HTTP error is never an internet problem');
      });
    });

    test('backend message wins over the fallback', () {
      final f = ApiErrors.fromResponse(
          _res(400, {'message': 'Mobile number is invalid'}))!;
      expect(f.message(lang), 'Mobile number is invalid');
      final g = ApiErrors.fromResponse(_res(403, {
        'success': false,
        'message': 'Playback attempt limit reached for this content.'
      }))!;
      expect(g.message(lang), 'Playback attempt limit reached for this content.');
    });

    test('Retry-After is read for 429', () {
      final f = ApiErrors.fromResponse(
          _res(429, '', headers: {'retry-after': '30'}))!;
      expect(f.retryAfter, const Duration(seconds: 30));
    });
  });

  group('extractMessage', () {
    test('supported fields and nesting', () {
      expect(ApiErrors.extractMessage({'error': 'Coupon expired'}),
          'Coupon expired');
      expect(ApiErrors.extractMessage({'errorMessage': 'Gift already claimed'}),
          'Gift already claimed');
      expect(ApiErrors.extractMessage({'error_description': 'OTP expired'}),
          'OTP expired');
      expect(ApiErrors.extractMessage({'detail': 'Episode is locked'}),
          'Episode is locked');
      expect(
          ApiErrors.extractMessage({
            'error': {'message': 'Seat limit reached'}
          }),
          'Seat limit reached');
      expect(
          ApiErrors.extractMessage({
            'errors': [
              {'field': 'email', 'defaultMessage': 'Email is required'}
            ]
          }),
          'Email is required');
      expect(
          ApiErrors.extractMessage({
            'errors': {
              'name': ['Name is too short']
            }
          }),
          'Name is too short');
      expect(ApiErrors.extractMessage('{"message":"From raw text"}'),
          'From raw text');
    });

    test('technical or generic text is never shown', () {
      for (final body in [
        {'message': '<html><body>502 Bad Gateway</body></html>'},
        {'message': 'java.lang.NullPointerException at com.ott.Foo'},
        {'message': 'could not execute statement; SQL [n/a]'},
        {'error': 'Internal Server Error', 'message': 'No message available'},
        {'message': 'org.springframework.web.HttpRequestMethodNotSupported'},
        {'message': ''},
        {'message': null},
        {'message': 'x' * 300},
      ]) {
        expect(ApiErrors.extractMessage(body), isNull, reason: '$body');
      }
      final f = ApiErrors.fromResponse(
          _res(502, '<html><body>502 Bad Gateway</body></html>'))!;
      expect(f.message(lang), lang.apiErrBadGateway);
    });
  });

  group('fromException', () {
    test('network categories', () {
      expect(ApiErrors.fromException(TimeoutException('t')).kind,
          ApiErrorKind.timeout);
      expect(
          ApiErrors.fromException(http.ClientException(
                  'Failed host lookup: \'filmytell.com\''))
              .kind,
          ApiErrorKind.noInternet);
      expect(
          ApiErrors.fromException(
                  http.ClientException('Connection refused'))
              .kind,
          ApiErrorKind.serverUnreachable);
      expect(
          ApiErrors.fromException(
                  http.ClientException('Connection reset by peer'))
              .kind,
          ApiErrorKind.serverUnreachable);
      expect(const FormatException('bad json').let(ApiErrors.fromException).kind,
          ApiErrorKind.invalidResponse);
      expect(ApiErrors.fromException(StateError('x')).kind,
          ApiErrorKind.unexpected);
    });

    test('fallback messages for exceptions', () {
      expect(ApiErrors.fromException(TimeoutException('t')).message(lang),
          lang.apiErrTimeout);
      expect(
          ApiErrors.fromException(const FormatException('x')).message(lang),
          lang.apiErrInvalidResponse);
      expect(ApiErrors.fromException(StateError('x')).message(lang),
          lang.apiErrUnexpected);
    });
  });

  for (final brightness in Brightness.values) {
    testWidgets('ApiErrorView ($brightness): message, retry, no overflow',
        (tester) async {
      var retries = 0;
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFFCD2027), brightness: brightness),
        ),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Column(children: [
            Expanded(
              child: ApiErrorView(
                failure: const ApiFailure(
                    kind: ApiErrorKind.serviceUnavailable, statusCode: 503),
                onRetry: () => retries++,
              ),
            ),
            ApiErrorView(
              compact: true,
              failure: const ApiFailure(
                  kind: ApiErrorKind.businessFailure,
                  backendMessage: 'Insufficient wallet balance'),
              onRetry: () => retries++,
            ),
          ]),
        ),
      ));
      expect(find.text('Unable to Load'), findsOneWidget);
      expect(find.text(lang.apiErrServiceUnavailable), findsOneWidget);
      expect(find.text('Insufficient wallet balance'), findsOneWidget);
      await tester.tap(find.text('Try Again').first);
      expect(retries, 1);
      expect(tester.takeException(), isNull);
    });
  }
}

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}

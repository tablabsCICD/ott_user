import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_payment_service.dart';
import 'package:ott/app/core/payment/razorpay/wallet_order_diagnostics.dart';

const _order = 'order_TEST000000001';
const _user = 7;

/// Records order-creation requests; never touches the network. Only the
/// authenticated [postApi] is allowed.
class _OrderApi extends ApiHelper {
  _OrderApi(this.respond);

  final FutureOr<http.Response> Function(String method, Uri url) respond;
  final List<String> methods = [];
  final List<Uri> urls = [];

  Future<dynamic> _call(String method, String url) async {
    methods.add(method);
    urls.add(Uri.parse(url));
    return respond(method, Uri.parse(url));
  }

  @override
  Future<dynamic> postApi(String url) => _call('POST', url);

  @override
  Future<dynamic> getApi(String url) => _call('GET', url);

  @override
  Future<dynamic> postApiWithoutAuthToken(String url) =>
      throw StateError('order must be created with the bearer token');

  @override
  Future<dynamic> postApiWithoutBodyAndToken(
    String url,
    Map<String, dynamic> data,
  ) =>
      throw StateError('order must be created with the bearer token');
}

http.Response _json(int status, Map<String, dynamic> body) =>
    http.Response(jsonEncode(body), status,
        headers: {'content-type': 'application/json'});

http.Response _order500(String method, Uri url) => _json(200, {
      'success': true,
      'data': {'orderId': _order, 'amount': 50000, 'currency': 'INR'}
    });

void main() {
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  RazorpayPaymentService svc(_OrderApi api) => RazorpayPaymentService(
        apiHelper: api,
        orderRequestTimeout: const Duration(milliseconds: 50),
      );

  Future<WalletOrderException> failing(_OrderApi api,
      {double amount = 500}) async {
    try {
      await svc(api).createOrder(amount: amount, userId: _user);
    } on WalletOrderException catch (e) {
      return e;
    }
    fail('expected WalletOrderException');
  }

  test('one authenticated POST in whole rupees with purpose, OS and customer',
      () async {
    final api = _OrderApi(_order500);
    final order = await svc(api).createOrder(amount: 500, userId: _user);
    expect(order.orderId, _order);
    expect(order.amount, 50000); // backend paise used for checkout
    expect(order.currency, 'INR');
    expect(api.methods, ['POST']);
    final url = api.urls.single;
    expect(url.path, endsWith('api/razorpay/create-order'));
    expect(url.queryParameters, {
      'amount': '500',
      'purpose': 'WALLET_RECHARGE',
      'operatingSystem': 'Android',
      'customerId': '$_user',
    });
  });

  test('the URL builder sends rupees, never paise', () {
    final url = Uri.parse(
        ApiConstant.createWalletOrder(250, _user, operatingSystem: 'Android'));
    expect(url.queryParameters['amount'], '250');
    expect(url.query, isNot(contains('25000')));
  });

  for (final c in [
    (400, WalletOrderFailureKind.requestRejected),
    (401, WalletOrderFailureKind.authentication),
    (403, WalletOrderFailureKind.authentication),
    (404, WalletOrderFailureKind.requestRejected),
    (405, WalletOrderFailureKind.requestRejected),
    (500, WalletOrderFailureKind.backendError),
    (502, WalletOrderFailureKind.upstreamOrGateway),
  ]) {
    test('HTTP ${c.$1}: ${c.$2.name}, never a paise retry', () async {
      final api =
          _OrderApi((_, __) => _json(c.$1, {'success': false, 'message': 'x'}));
      final e = await failing(api);
      expect(e.kind, c.$2);
      expect(e.httpStatus, c.$1);
      // A POST the server refused outright (404/405) created nothing, so
      // final_ott tries GET once; anything the server may have processed is
      // never repeated.
      final refused = c.$1 == 404 || c.$1 == 405;
      expect(api.methods, refused ? ['POST', 'GET'] : ['POST']);
      for (final url in api.urls) {
        expect(url.queryParameters['amount'], '500');
      }
    });
  }

  test('timeout: network failure, never repeated', () async {
    final api = _OrderApi((_, __) => Completer<http.Response>().future);
    final e = await failing(api);
    expect(e.kind, WalletOrderFailureKind.network);
    expect(api.methods, ['POST']);
  });

  test('no connection: network failure, never repeated', () async {
    final api = _OrderApi((_, __) => throw const SocketException('offline'));
    final e = await failing(api);
    expect(e.kind, WalletOrderFailureKind.network);
    expect(api.methods, ['POST']);
  });

  test('malformed or unsuccessful 200 body: invalid order', () async {
    expect(
        (await failing(_OrderApi((_, __) => http.Response('<html>', 200))))
            .kind,
        WalletOrderFailureKind.invalidOrder);
    expect(
        (await failing(_OrderApi((_, __) => _json(200, {
                  'success': false,
                  'data': {'orderId': _order, 'amount': 50000}
                }))))
            .kind,
        WalletOrderFailureKind.invalidOrder);
  });

  test('missing order ID: invalid order', () async {
    final e = await failing(_OrderApi((_, __) => _json(200, {
          'success': true,
          'data': {'amount': 50000, 'currency': 'INR'}
        })));
    expect(e.kind, WalletOrderFailureKind.invalidOrder);
  });

  test('order without an amount uses the requested amount (final_ott)',
      () async {
    final api = _OrderApi((_, __) => _json(200, {
          'success': true,
          'data': {'orderId': _order}
        }));
    final order = await svc(api).createOrder(amount: 500, userId: _user);
    expect(order.orderId, _order);
    expect(api.methods, ['POST']);
  });

  test('non-integer or wrong paise amount: invalid order', () async {
    for (final amount in ['50000', 500.0]) {
      final e = await failing(_OrderApi((_, __) => _json(200, {
            'success': true,
            'data': {'orderId': _order, 'amount': amount}
          })));
      expect(e.kind, WalletOrderFailureKind.invalidOrder, reason: '$amount');
    }
  });

  test('amount that does not match the request: refused before checkout',
      () async {
    final api = _OrderApi((_, __) => _json(200, {
          'success': true,
          'data': {'orderId': _order, 'amount': 500} // 5 rupees, not 500
        }));
    final e = await failing(api);
    expect(e.kind, WalletOrderFailureKind.invalidOrder);
    expect(api.methods, ['POST']);
  });

  // Not applicable to final_ott's implementation (kept in final_tv):
  // - fractional rupees: final_ott has no such rule; amounts come from the
  //   recharge presets.
  // - repeated presses: guarded in PaymentPage (_checkoutStarted), see
  //   payment_page_tv_test.dart, plus the backend idempotencyKey.
  // - customer messages: built by PaymentPage from the failure kind.
}

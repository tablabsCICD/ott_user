import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/foundation.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_payment_service.dart';
import 'package:ott/app/core/payment/razorpay/wallet_api_debug_log.dart';
import 'package:ott/app/core/payment/razorpay/wallet_order_diagnostics.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/core/services/WalletService.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/data/models/response/getWalletAmount.dart';
import 'package:ott/data/models/response/walletHistory.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _order = 'order_TEST000000001';
const _payment = 'pay_TEST000000001';
const _signature = 'test_signature_value';
const _user = 7;

http.Response _ok([String message = 'Payment verified successfully']) =>
    http.Response(jsonEncode({'success': true, 'message': message}), 200);

/// Scripted verify-payment transport recording every request body.
class _Transport {
  _Transport(this.script);

  final List<FutureOr<http.Response> Function()> script;
  final List<Map<String, dynamic>> bodies = [];

  /// A verify returned 200 + success: the backend has credited the order.
  bool credited = false;

  Future<http.Response> call(Map<String, dynamic> body) async {
    bodies.add(Map<String, dynamic>.of(body));
    final step = bodies.length <= script.length
        ? script[bodies.length - 1]
        : script.last;
    final response = await step();
    if (response.statusCode == 200) {
      try {
        if ((jsonDecode(response.body) as Map)['success'] == true) {
          credited = true;
        }
      } catch (_) {}
    }
    return response;
  }
}

/// Records order-creation requests; never touches the network.
const _fakeToken = 'eyFAKE.TEST.TOKEN-never-real-0123456789';

class _OrderApi extends ApiHelper {
  _OrderApi(this.respond, {this.token = _fakeToken});

  final FutureOr<http.Response> Function(String method, Uri url) respond;
  final String? token;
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
  Future<Map<String, String>> headersForDiagnostics() async => {
        'Content-Type': 'application/json',
        if (token != null) 'Authorization': 'Bearer $token',
      };
}

http.Response _order500(String method, Uri url) => http.Response(
    jsonEncode({
      'success': true,
      'data': {'orderId': _order, 'amount': 50000, 'currency': 'INR'}
    }),
    200);

/// Scripted recharge-status endpoint; defaults to 404 (older backend).
class _Status {
  _Status([this.respond]);

  /// The current backend: PENDING until a verify succeeded, then CREDITED.
  factory _Status.backend(_Transport transport) => _Status(
        (orderId) => _statusBody({
          'orderId': orderId,
          'paymentStatus': transport.credited ? 'CAPTURED' : 'AUTHORIZED',
          'walletCreditStatus': transport.credited ? 'CREDITED' : 'PENDING',
          if (transport.credited) 'creditedAmount': 100,
        }),
      );

  /// Older backend: no recharge-status endpoint at all.
  factory _Status.missing() => _Status();

  FutureOr<http.Response> Function(String orderId)? respond;
  final List<String> orderIds = [];

  Future<http.Response> call(String orderId) async {
    orderIds.add(orderId);
    final r = respond;
    return r == null ? http.Response('Not Found', 404) : r(orderId);
  }
}

http.Response _statusBody(Map<String, dynamic> data) =>
    http.Response(jsonEncode({'success': true, 'data': data}), 200);

RazorpayWalletVerificationService _service(
  _Transport transport, {
  int? userId = _user,
  bool hasToken = true,
  Duration timeout = const Duration(seconds: 5),
  _Status? status,
  _Status? reconcile,
  bool online = true,
}) =>
    RazorpayWalletVerificationService(
      transport: transport.call,
      statusTransport: (status ?? _Status.backend(transport)).call,
      // Production today has no POST recharge-status: 404 by default.
      reconcileTransport: (reconcile ?? _Status()).call,
      currentUserId: () async => userId,
      hasAuthToken: () async => hasToken,
      diagnosticHeaders: () async => {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $_fakeToken',
      },
      requestTimeout: timeout,
      isOnline: () async => online,
      retryDelays: const [Duration.zero, Duration.zero],
      followUpDelays: const [],
    );

Future<PaymentResult> _success(
  RazorpayWalletVerificationService service, {
  String? callbackOrderId = _order,
  String? paymentId = _payment,
  String? signature = _signature,
  int amountPaise = 10000,
}) =>
    service.verifyCheckoutSuccess(
      callbackOrderId: callbackOrderId,
      paymentId: paymentId,
      signature: signature,
      expectedOrderId: _order,
      amountPaise: amountPaise,
      userId: _user,
      plan: 0,
    );

PendingRazorpayVerification _pending({
  int userId = _user,
  DateTime? createdAt,
  PendingVerificationState state = PendingVerificationState.pending,
}) =>
    PendingRazorpayVerification(
      orderId: _order,
      paymentId: _payment,
      signature: _signature,
      amountPaise: 10000,
      userId: userId,
      plan: 0,
      createdAt: createdAt ?? DateTime.now().toUtc(),
      state: state,
    );

/// Records still awaiting an outcome. Resolved attempts (credited, failed,
/// cancelled) stay in local history and are not counted.
Future<List<PendingRazorpayVerification>> _unresolved(
        RazorpayWalletVerificationService service) async =>
    (await service.store.loadAll()).where((r) => !r.isClosed).toList();

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    RazorpayWalletVerificationService.debugPlatformOverride = true;
  });
  tearDown(
      () => RazorpayWalletVerificationService.debugPlatformOverride = null);

  group('A. successful recharge', () {
    test('persists, verifies once with the existing contract, then clears',
        () async {
      final transport = _Transport([() => _ok()]);
      final service = _service(transport);
      await service.recordCheckoutOpened(
          orderId: _order, amountPaise: 10000, userId: _user, plan: 0);
      expect((await service.store.find(_order))?.state,
          PendingVerificationState.awaitingCallback);

      final result = await _success(service);

      expect(result.success, isTrue);
      expect(result.pendingVerification, isFalse);
      expect(transport.bodies, [
        {
          'amount': 100.0,
          'plan': 0,
          'razorPayOrderId': _order,
          'signature': _signature,
          'transactionId': _payment,
          'userId': _user,
        }
      ]);
      expect(await _unresolved(service), isEmpty);
    });

    test('payment details are persisted before the verify request is sent',
        () async {
      late PendingRazorpayVerification? seenDuringRequest;
      final service = RazorpayWalletVerificationService(
        currentUserId: () async => _user,
        hasAuthToken: () async => true,
        retryDelays: const [],
        statusTransport: _Status().call,
        diagnosticHeaders: () async => const {},
        transport: (body) async {
          seenDuringRequest =
              await PendingRazorpayVerificationStore().find(_order);
          return _ok();
        },
      );
      await _success(service);
      expect(seenDuringRequest?.paymentId, _payment);
      expect(seenDuringRequest?.state, PendingVerificationState.pending);
    });
  });

  group('B2. capture pending (HTTP 409)', () {
    test('is retried with the identical body, then verified', () async {
      final transport = _Transport([
        () => http.Response(jsonEncode({'message': 'Capture pending'}), 409),
        () => _ok(),
      ]);
      final service = _service(transport);
      final result = await _success(service);
      expect(result.success, isTrue);
      expect(transport.bodies.length, 2);
      expect(jsonEncode(transport.bodies[0]), jsonEncode(transport.bodies[1]));
      expect(await _unresolved(service), isEmpty);
    });

    test('stays pending (not support) while capture is pending, then recovers',
        () async {
      var captured = false;
      final transport = _Transport([
        () => captured
            ? _ok()
            : http.Response(jsonEncode({'message': 'Capture pending'}), 409),
      ]);
      final service = _service(transport);
      final result = await _success(service);
      expect(result.success, isFalse);
      expect(result.pendingVerification, isTrue);
      final stored = await service.store.loadAll();
      expect(stored.single.state, PendingVerificationState.pending);

      captured = true;
      expect(await service.recoverPending(), 1);
      expect(await _unresolved(service), isEmpty);
    });
  });

  group('B. network failure', () {
    test('retries the identical body and succeeds after reconnecting',
        () async {
      final transport = _Transport([
        () => throw const SocketException('offline'),
        () => _ok(),
      ]);
      final service = _service(transport);
      final result = await _success(service);
      expect(result.success, isTrue);
      expect(transport.bodies.length, 2);
      expect(jsonEncode(transport.bodies[0]), jsonEncode(transport.bodies[1]));
      expect(await _unresolved(service), isEmpty);
    });

    test('stays pending (not failed) when retries are exhausted, then recovers',
        () async {
      var online = false;
      final transport = _Transport([
        () => online ? _ok() : throw http.ClientException('offline'),
      ]);
      final service = _service(transport);
      final result = await _success(service);

      expect(result.success, isFalse);
      expect(result.pendingVerification, isTrue);
      expect(result.message, contains('do not pay again'));
      expect(transport.bodies.length, 3); // bounded: 1 + 2 retries
      final kept = await service.store.find(_order);
      expect(kept?.state, PendingVerificationState.pending);
      expect(kept?.attempts, 3);

      online = true;
      expect(await service.recoverPending(), 1);
      expect(await _unresolved(service), isEmpty);
      expect(transport.bodies.map(jsonEncode).toSet().length, 1);
    });
  });

  group('C. timeout', () {
    test('a timeout is retried and never reported as failed', () async {
      final never = Completer<http.Response>();
      final transport = _Transport([
        () => never.future,
        () => _ok(),
      ]);
      final service =
          _service(transport, timeout: const Duration(milliseconds: 20));
      final result = await _success(service);
      expect(result.success, isTrue);
      expect(transport.bodies.length, 2);
    });

    test('persistent timeouts keep the payment pending', () async {
      final never = Completer<http.Response>();
      final transport = _Transport([() => never.future]);
      final service =
          _service(transport, timeout: const Duration(milliseconds: 10));
      final result = await _success(service);
      expect(result.pendingVerification, isTrue);
      expect((await service.store.find(_order))?.lastOutcome, 'timeout');
    });
  });

  group('D. app restart recovery', () {
    test('a fresh service instance recovers the stored payment once', () async {
      await PendingRazorpayVerificationStore().upsert(_pending());
      final transport = _Transport([() => _ok()]);
      final restarted = _service(transport); // new process: empty memory
      expect(await restarted.recoverPending(), 1);
      expect(transport.bodies.single['transactionId'], _payment);
      expect(await _unresolved(restarted), isEmpty);
      expect(await restarted.recoverPending(), 0);
      expect(transport.bodies.length, 1);
    });

    test('logged out or another account: record kept, nothing sent', () async {
      await PendingRazorpayVerificationStore().upsert(_pending());
      final transport = _Transport([() => _ok()]);
      expect(await _service(transport, userId: null).recoverPending(), 0);
      expect(await _service(transport, hasToken: false).recoverPending(), 0);
      expect(await _service(transport, userId: 99).recoverPending(), 0);
      expect(transport.bodies, isEmpty);
      expect((await PendingRazorpayVerificationStore().loadAll()).length, 1);
    });

    test('concurrent lifecycle triggers verify the payment only once',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending());
      final gate = Completer<http.Response>();
      final transport = _Transport([() => gate.future]);
      final service = _service(transport);
      final first = service.recoverPending();
      final second = service.recoverPending();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      gate.complete(_ok());
      expect(await first, 1);
      expect(await second, 1);
      expect(transport.bodies.length, 1);
    });

    test('records older than the local retry window are not auto-verified',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending(
          createdAt: DateTime.now().toUtc().subtract(const Duration(days: 8))));
      final transport = _Transport([() => _ok()]);
      expect(await _service(transport).recoverPending(), 0);
      expect(transport.bodies, isEmpty);
      expect((await PendingRazorpayVerificationStore().find(_order))?.state,
          PendingVerificationState.needsReconciliation);
    });
  });

  group('E. checkout interruption', () {
    test('a cancel callback keeps the attempt open (Processing), never '
        'Cancelled', () async {
      // Backend: order still unpaid (no payment evidence).
      final service = _service(_Transport([() => _ok()]),
          status: _Status((id) => _statusBody({
                'orderId': id,
                'paymentStatus': 'CREATED',
                'walletCreditStatus': 'PENDING',
              })));
      await service.recordCheckoutOpened(
          orderId: _order, amountPaise: 10000, userId: _user, plan: 0);
      await service.recordCheckoutClosed(_order,
          reason: 'cancelled', cancelled: true);
      final open = await _unresolved(service);
      expect(open, hasLength(1));
      expect(open.single.state, PendingVerificationState.awaitingCallback);
      expect(open.single.lastOutcome, checkoutClosedOutcome);
      expect(service.uiStatusOf(open.single),
          RechargeUiStatus.confirmationPending);
      expect(await service.unresolvedPaymentFor(_user), isNull,
          reason: 'no payment evidence: a new recharge stays allowed');

      await PendingRazorpayVerificationStore().upsert(_pending());
      await service.recordCheckoutClosed(_order);
      expect((await service.store.find(_order))?.paymentId, _payment);
    });

    test('an order with no SDK result is kept but never verified', () async {
      final transport = _Transport([() => _ok()]);
      final service = _service(transport);
      await service.recordCheckoutOpened(
          orderId: _order, amountPaise: 10000, userId: _user, plan: 0);
      expect(await service.recoverPending(), 0);
      expect(transport.bodies, isEmpty);
      expect((await service.store.find(_order))?.state,
          PendingVerificationState.awaitingCallback);
    });
  });

  group('J. recharge status (GET /api/razorpay/recharge-status)', () {
    test('maps data.walletCreditStatus / data.paymentStatus', () {
      RechargeCreditStatus of(int code, Object? body) =>
          RazorpayWalletVerificationService.classifyRechargeStatus(
              code, body is String ? body : jsonEncode(body));
      expect(
          of(200, {
            'success': true,
            'data': {
              'walletCreditStatus': 'CREDITED',
              'paymentStatus': 'CAPTURED'
            }
          }),
          RechargeCreditStatus.credited);
      expect(
          of(200, {
            'data': {
              'walletCreditStatus': 'PENDING',
              'paymentStatus': 'CREATED'
            }
          }),
          RechargeCreditStatus.pending);
      expect(
          of(200, {
            'data': {'paymentStatus': 'LEGACY_REVIEW'}
          }),
          RechargeCreditStatus.legacyReview);
      expect(
          of(200, {
            'data': {'paymentStatus': 'FAILED'}
          }),
          RechargeCreditStatus.failed);
      expect(of(200, {'success': true}), RechargeCreditStatus.unknown);
      expect(of(200, '<html>'), RechargeCreditStatus.unknown);
      expect(of(404, ''), RechargeCreditStatus.unknown);
      expect(of(401, ''), RechargeCreditStatus.unknown);
    });

    test('order with no SDK result is settled once the backend credits it',
        () async {
      final transport = _Transport([() => _ok()]);
      var credited = false;
      final status = _Status((_) => _statusBody({
            'walletCreditStatus': credited ? 'CREDITED' : 'PENDING',
            'paymentStatus': credited ? 'CAPTURED' : 'CREATED',
          }));
      final service = _service(transport, status: status);
      await service.recordCheckoutOpened(
          orderId: _order, amountPaise: 10000, userId: _user, plan: 0);

      expect(await service.recoverPending(), 0);
      expect((await service.store.find(_order))?.state,
          PendingVerificationState.awaitingCallback);

      credited = true; // webhook / scheduled reconciliation credited it
      expect(await service.recoverPending(), 1);
      expect(await _unresolved(service), isEmpty);
      expect(transport.bodies, isEmpty); // nothing to verify, nothing resent
      expect(status.orderIds, [_order, _order]);
    });

    test('a pending payment already credited server-side is not re-verified',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending());
      final transport = _Transport([() => _ok()]);
      final service = _service(transport,
          status:
              _Status((_) => _statusBody({'walletCreditStatus': 'CREDITED'})));
      expect(await service.recoverPending(), 1);
      expect(transport.bodies, isEmpty);
      expect(await _unresolved(service), isEmpty);
    });

    test('status unavailable (older backend): verifies, but stays pending',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending());
      final transport = _Transport([() => _ok()]);
      final status = _Status.missing(); // 404
      final service = _service(transport, status: status);
      // verify 200 alone never confirms the credit (spec: CREDITED only).
      expect(await service.recoverPending(), 0);
      expect(transport.bodies.length, 1);
      expect(status.orderIds, everyElement(_order));
      final kept = await service.store.loadAll();
      expect(kept.single.state, PendingVerificationState.pending);
    });

    test('verify keeps returning 409 but status is CREDITED -> success',
        () async {
      final transport = _Transport([
        () => http.Response(jsonEncode({'message': 'Capture pending'}), 409),
      ]);
      final service = _service(transport,
          status:
              _Status((_) => _statusBody({'walletCreditStatus': 'CREDITED'})));
      final result = await _success(service);
      expect(result.success, isTrue);
      expect(result.pendingVerification, isFalse);
      expect(transport.bodies.length, 3);
      expect(await _unresolved(service), isEmpty);
    });

    test('verify times out and status is still PENDING -> stays pending',
        () async {
      final transport = _Transport([() => Completer<http.Response>().future]);
      final service = _service(transport,
          timeout: const Duration(milliseconds: 20),
          status:
              _Status((_) => _statusBody({'walletCreditStatus': 'PENDING'})));
      final result = await _success(service);
      expect(result.success, isFalse);
      expect(result.pendingVerification, isTrue);
      expect((await service.store.find(_order))?.state,
          PendingVerificationState.pending);
    });

    test('LEGACY_REVIEW marks the record for support and stops verifying',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending());
      final transport = _Transport([() => _ok()]);
      final service = _service(transport,
          status:
              _Status((_) => _statusBody({'paymentStatus': 'LEGACY_REVIEW'})));
      expect(await service.recoverPending(), 0);
      expect(transport.bodies, isEmpty);
      expect((await service.store.find(_order))?.state,
          PendingVerificationState.needsReconciliation);
    });

    test("another account's order is never looked up", () async {
      await PendingRazorpayVerificationStore().upsert(_pending(userId: 99));
      final status =
          _Status((_) => _statusBody({'walletCreditStatus': 'CREDITED'}));
      final service = _service(_Transport([() => _ok()]), status: status);
      expect(await service.recoverPending(), 0);
      expect(status.orderIds, isEmpty);
      expect((await service.store.loadAll()).length, 1);
    });
  });

  group('K. wallet order creation', () {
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

    String report(WalletOrderException e) => e.buildReport(
        appVersion: '2.0.2 (build 72)', platform: 'android', device: 'test');

    http.Response json(int status, Map<String, dynamic> body,
            [Map<String, String> headers = const {}]) =>
        http.Response(jsonEncode(body), status,
            headers: {'content-type': 'application/json', ...headers});

    test('1. success: one authenticated POST in rupees with purpose and OS',
        () async {
      final api = _OrderApi(_order500);
      final order = await svc(api).createOrder(amount: 500, userId: _user);
      expect(order.orderId, _order);
      expect(order.amount, 50000);
      expect(api.methods, ['POST']);
      final q = api.urls.single.queryParameters;
      expect(api.urls.single.path, endsWith('api/razorpay/create-order'));
      expect(q['amount'], '500');
      expect(q['purpose'], 'WALLET_RECHARGE');
      expect(q['operatingSystem'], 'Android');
      expect(q['customerId'], '$_user');
    });

    for (final c in [
      (400, WalletOrderFailureKind.requestRejected),
      (401, WalletOrderFailureKind.authentication),
      (409, WalletOrderFailureKind.requestRejected),
      (422, WalletOrderFailureKind.requestRejected),
      (500, WalletOrderFailureKind.backendError),
      (502, WalletOrderFailureKind.upstreamOrGateway),
      (503, WalletOrderFailureKind.upstreamOrGateway),
    ]) {
      test('HTTP ${c.$1}: ${c.$2.name}, status kept, not retried', () async {
        final api = _OrderApi((_, __) => json(c.$1, {
              'success': false,
              'message': 'Backend says ${c.$1}',
              'statusCode': c.$1,
              'data': {'errorCode': 'E_${c.$1}'},
            }));
        final e = await failing(api);
        expect(e.kind, c.$2);
        expect(e.httpStatus, c.$1);
        expect(api.methods, ['POST']); // never a second order request
        expect(e.backendMessage, 'Backend says ${c.$1}');
        expect(e.backendErrorCode, 'E_${c.$1}');
        final r = report(e);
        expect(r, contains('Response Status: ${c.$1}'));
        expect(r, contains('"message":"Backend says ${c.$1}"'));
        expect(r, isNot(contains(_fakeToken)));
      });
    }

    test('502 from the backend JSON envelope: diagnosis says backend-generated',
        () async {
      final e = await failing(_OrderApi((_, __) => json(502, {
            'success': false,
            'message': 'Bad Gateway',
            'statusCode': 502,
            'data': null,
          }, {
            'x-request-id': 'req-123'
          })));
      expect(e.isBackendEnvelope, isTrue);
      expect(e.correlationId, 'x-request-id: req-123');
      expect(e.diagnosis, contains('Filmytell backend itself returned 502'));
      expect(e.diagnosis, contains('not confirmed from the app'));
      expect(report(e), contains('Request ID: x-request-id: req-123'));
    });

    test('502 HTML page with proxy headers: diagnosis points at the gateway',
        () async {
      final e = await failing(_OrderApi((_, __) => http.Response(
          '<html><body><h1>502 Bad Gateway</h1>nginx</body></html>', 502,
          headers: {'server': 'nginx/1.24.0', 'content-type': 'text/html'})));
      expect(e.isBackendEnvelope, isFalse);
      expect(e.diagnosis, contains('gateway/proxy (server: nginx/1.24.0)'));
      expect(report(e), contains('<h1>502 Bad Gateway</h1>'));
    });

    test('9. connection timeout: network failure, no retry', () async {
      final api = _OrderApi((_, __) => Completer<http.Response>().future);
      final e = await failing(api);
      expect(e.kind, WalletOrderFailureKind.network);
      expect(e.httpStatus, isNull);
      expect(e.last!.timedOut, isTrue);
      expect(api.methods, ['POST']);
      expect(report(e), contains('Exception: TimeoutException'));
    });

    test('10. internet disconnected: network failure with exception detail',
        () async {
      final api = _OrderApi((_, __) =>
          throw const SocketException('Failed host lookup: example'));
      final e = await failing(api);
      expect(e.kind, WalletOrderFailureKind.network);
      expect(report(e), contains('SocketException'));
      expect(report(e), contains('Failed host lookup'));
      expect(api.methods, ['POST']);
    });

    test('11. missing token is reported as missing; present token is masked',
        () async {
      final missing = await failing(_OrderApi(
          (_, __) => json(401, {'success': false, 'message': 'Unauthorized'}),
          token: null));
      expect(report(missing), contains('Authorization: token MISSING'));
      expect(missing.diagnosis, contains('MISSING'));

      final present = await failing(_OrderApi(
          (_, __) => json(401, {'success': false, 'message': 'Unauthorized'})));
      final r = report(present);
      expect(
          r,
          contains(
              'Authorization: Bearer <redacted, ${_fakeToken.length} chars>'));
      expect(r, contains('Authorization: token present'));
      expect(r, isNot(contains(_fakeToken)));
    });

    test('12. malformed 200 body: invalid order, checkout never opened',
        () async {
      final e = await failing(
          _OrderApi((_, __) => http.Response('<html>oops</html>', 200)));
      expect(e.kind, WalletOrderFailureKind.invalidOrder);
      expect(e.httpStatus, 200);
    });

    test('13. missing Razorpay order ID: invalid order', () async {
      final e = await failing(_OrderApi((_, __) => json(200, {
            'success': true,
            'data': {'amount': 50000, 'currency': 'INR'}
          })));
      expect(e.kind, WalletOrderFailureKind.invalidOrder);
      expect(e.detail, contains('no Razorpay order ID'));
    });

    test('14. incorrect order amount: refused before checkout', () async {
      final api = _OrderApi((_, __) => json(200, {
            'success': true,
            'data': {'orderId': _order, 'amount': 5000000}
          }));
      final e = await failing(api);
      expect(e.kind, WalletOrderFailureKind.invalidOrder);
      expect(e.detail, contains('5000000 paise does not match'));
      expect(api.methods, ['POST']);
    });

    test('POST refused with 405: same rupee URL retried once with GET',
        () async {
      final api = _OrderApi((method, url) => method == 'POST'
          ? http.Response('Method Not Allowed', 405)
          : _order500(method, url));
      await svc(api).createOrder(amount: 500, userId: _user);
      expect(api.methods, ['POST', 'GET']);
      expect(api.urls[0], api.urls[1]);
      expect(
          api.urls.every((u) => u.queryParameters['amount'] == '500'), isTrue);
    });

    test('no request ever sends the amount in paise', () async {
      final api = _OrderApi((_, __) => http.Response('Not Found', 404));
      final e = await failing(api);
      expect(e.kind, WalletOrderFailureKind.requestRejected);
      expect(api.methods, ['POST', 'GET']);
      expect(
          api.urls.any((u) => u.queryParameters['amount'] == '50000'), isFalse);
      expect(report(e), contains('--- Attempt 2 ---'));
    });

    test('fractional rupee amount maps to exact paise', () async {
      final api = _OrderApi((_, __) => json(200, {
            'success': true,
            'data': {'orderId': _order, 'amount': 1055}
          }));
      final order = await svc(api).createOrder(amount: 10.55, userId: _user);
      expect(order.amount, 1055);
      expect(api.urls.single.queryParameters['amount'], '10.55');
    });

    test('non-Android, non-web sends no operatingSystem', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final api = _OrderApi(_order500);
      await svc(api).createOrder(amount: 500, userId: _user);
      expect(api.urls.single.queryParameters.containsKey('operatingSystem'),
          isFalse);
      expect(api.urls.single.queryParameters['purpose'], 'WALLET_RECHARGE');
    });

    test('report contains every required section and no secrets', () async {
      final e = await failing(_OrderApi((_, __) => json(502, {
            'success': false,
            'message': 'Bad Gateway',
            'statusCode': 502,
          }, {
            'set-cookie': 'JSESSIONID=SECRETSESSION'
          })));
      final r = report(e);
      for (final section in [
        'FILMYTELL – WALLET RECHARGE API ERROR',
        'Error: Unable to create Razorpay order',
        'API URL:',
        'HTTP Method: POST',
        'Request Timestamp:',
        'Request Headers:',
        'Request Body:',
        'Response Status: 502',
        'Response Headers:',
        'Response Body:',
        'Request ID:',
        'Platform: android',
        'App Version: 2.0.2 (build 72)',
        'Device: test',
        'Diagnosis:',
        'Recharge amount: 500 (INR, rupees)',
        'Purpose: WALLET_RECHARGE',
        'Operating system parameter: Android',
      ]) {
        expect(r, contains(section), reason: section);
      }
      expect(r, isNot(contains(_fakeToken)));
      // Response headers are shown as received except cookies.
      expect(r, isNot(contains('SECRETSESSION')));
    });

    test('PaymentResult keeps the HTTP status and carries no diagnostics', () {
      const result =
          PaymentResult(success: false, message: 'm', errorCode: 502);
      expect(result.toMap()['errorCode'], 502);
      expect(result.toMap().keys, isNot(contains('debugReport')));
    });
  });

  group('L. wallet credit confirmation and interruption', () {
    late List<String> console;
    setUp(() {
      console = [];
      WalletApiDebugLog.debugSink = console.add;
    });
    tearDown(() => WalletApiDebugLog.debugSink = null);

    String out() => console.join('\n');

    test('normal recharge: verify 200 + status CREDITED -> success, cleared',
        () async {
      final transport = _Transport([() => _ok()]);
      final status = _Status((_) => _statusBody(
          {'walletCreditStatus': 'CREDITED', 'paymentStatus': 'CAPTURED'}));
      final service = _service(transport, status: status);
      final result = await _success(service);
      expect(result.success, isTrue);
      expect(transport.bodies.length, 1);
      expect(status.orderIds, [_order]);
      expect(await _unresolved(service), isEmpty);
      expect(out(), isNot(contains('BACKEND ISSUE REPORT')));
    });

    test('verify 200 but wallet NOT credited -> pending, kept, backend report',
        () async {
      final transport = _Transport([() => _ok()]);
      final service = _service(transport,
          status: _Status((_) => _statusBody(
              {'walletCreditStatus': 'PENDING', 'paymentStatus': 'CAPTURED'})));
      final result = await _success(service);
      expect(result.success, isFalse);
      expect(result.pendingVerification, isTrue);
      final kept = await service.store.find(_order);
      expect(kept?.state, PendingVerificationState.pending);
      expect(kept?.canVerify, isTrue);
      expect(transport.bodies.length, 1); // not hammered within one run
      expect(out(), contains('BACKEND ISSUE REPORT'));
      expect(out(), contains('walletCreditStatus=PENDING'));
      expect(out(), contains(_order));
    });

    test('verify 200 + status 404 -> pending, never shown as credited',
        () async {
      final service =
          _service(_Transport([() => _ok()]), status: _Status.missing());
      final result = await _success(service);
      expect(result.success, isFalse);
      expect(result.pendingVerification, isTrue);
      expect(result.creditedAmount, isNull);
      expect((await service.store.loadAll()).single.orderId, _order);
    });

    test('verify 200 + CREDITED -> success with the backend credited amount',
        () async {
      final service = _service(_Transport([() => _ok()]));
      final result = await _success(service);
      expect(result.success, isTrue);
      expect(result.creditedAmount, 100);
      expect(await _unresolved(service), isEmpty);
    });

    test('internet lost after payment, recovered on the next trigger',
        () async {
      var online = false;
      final transport = _Transport([
        () => online
            ? _ok()
            : throw const SocketException('Network is unreachable'),
      ]);
      final service = _service(transport);
      final first = await _success(service);
      expect(first.pendingVerification, isTrue);
      expect((await service.store.find(_order))?.signature, _signature);

      online = true; // connectivity restored -> recovery runs
      expect(await service.recoverPending(), 1);
      expect(await _unresolved(service), isEmpty);
      // Every attempt sent the identical body.
      expect(transport.bodies.map(jsonEncode).toSet().length, 1);
    });

    test('backend 502 on verify: actual response printed, kept pending',
        () async {
      final transport = _Transport([
        () => http.Response(
            '{"success":false,"message":"Bad gateway from Razorpay"}', 502,
            headers: {'x-request-id': 'req-123'}),
      ]);
      final service = _service(transport);
      final result = await _success(service);
      expect(result.pendingVerification, isTrue);
      expect(transport.bodies.length, 3);
      expect(out(), contains('Response Status Code: 502'));
      expect(out(), contains('Bad gateway from Razorpay'));
      expect(out(), contains('Request/Correlation ID: x-request-id: req-123'));
      expect(out(), contains('BACKEND ISSUE REPORT'));
    });

    test('debug log masks the token and signature, keeps the IDs', () async {
      await _success(_service(_Transport([() => _ok()])));
      final text = out();
      expect(text, contains('API Name: Verify payment (wallet credit)'));
      expect(text, contains('API Name: Recharge status'));
      expect(text, contains('Razorpay Payment ID: $_payment'));
      expect(text, contains('"signature": "[MASKED]"'));
      expect(text, isNot(contains(_signature)));
      expect(text, isNot(contains(_fakeToken)));
      expect(text, contains('Authorization: Bearer <redacted'));
    });

    test('sanitizeJson masks nested personal and secret fields', () {
      final masked = WalletApiDebugLog.sanitizeJson({
        'success': true,
        'data': {
          'id': 7,
          'email': 'a@b.c',
          'mobileNumber': '9999999999',
          'password': 'x',
          'accessToken': 't',
          'balance': 10,
        },
      }) as Map;
      final data = masked['data'] as Map;
      expect(data['id'], 7);
      expect(data['balance'], 10);
      for (final key in ['email', 'mobileNumber', 'password', 'accessToken']) {
        expect(data[key], '[MASKED]', reason: key);
      }
    });

    test('app killed before callback but Razorpay captured -> blocks repay',
        () async {
      final status = _Status((_) => _statusBody(
          {'walletCreditStatus': 'PENDING', 'paymentStatus': 'CAPTURED'}));
      final transport = _Transport([() => _ok()]);
      final service = _service(transport, status: status);
      await service.recordCheckoutOpened(
          orderId: _order, amountPaise: 10000, userId: _user, plan: 0);

      final blocking = await service.unresolvedPaymentFor(_user);
      expect(blocking?.orderId, _order);
      expect(blocking?.lastOutcome, paymentReceivedAwaitingCredit);
      expect(transport.bodies, isEmpty); // no signature: never verified
      expect(out(), contains('BACKEND ISSUE REPORT'));

      status.respond = (_) => _statusBody(
          {'walletCreditStatus': 'CREDITED', 'paymentStatus': 'CAPTURED'});
      expect(await service.unresolvedPaymentFor(_user), isNull);
      expect(await _unresolved(service), isEmpty);
    });

    test('unpaid checkout (CREATED) or support cases do not block recharge',
        () async {
      final status = _Status((_) => _statusBody(
          {'walletCreditStatus': 'PENDING', 'paymentStatus': 'CREATED'}));
      final service = _service(_Transport([() => _ok()]), status: status);
      await service.recordCheckoutOpened(
          orderId: _order, amountPaise: 10000, userId: _user, plan: 0);
      expect(await service.unresolvedPaymentFor(_user), isNull);

      await PendingRazorpayVerificationStore().upsert(
          _pending(state: PendingVerificationState.needsReconciliation));
      expect(await service.unresolvedPaymentFor(_user), isNull);
    });

    test('paid but unverified payment blocks a new recharge until credited',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending());
      var backendUp = false;
      final transport = _Transport([
        () => backendUp ? _ok() : http.Response('Service Unavailable', 503),
      ]);
      final service = _service(transport);
      expect((await service.unresolvedPaymentFor(_user))?.orderId, _order);
      expect(await service.unresolvedPaymentFor(99), isNull);

      backendUp = true;
      expect(await service.unresolvedPaymentFor(_user), isNull);
      expect(await _unresolved(service), isEmpty);
    });

    test('payment failed / cancelled: nothing verified or credited', () async {
      final transport = _Transport([() => _ok()]);
      final status = _Status((id) => _statusBody({
            'orderId': id,
            'paymentStatus': 'FAILED',
            'walletCreditStatus': 'NOT_CREDITED',
          }));
      final service = _service(transport, status: status);
      await service.recordCheckoutOpened(
          orderId: _order, amountPaise: 10000, userId: _user, plan: 0);
      await service.recordCheckoutClosed(_order, reason: 'failed');
      expect(await service.recoverPending(), 0);
      expect(await service.unresolvedPaymentFor(_user), isNull);
      expect(transport.bodies, isEmpty);
      // Kept in local history as Payment Unsuccessful (not deleted).
      final kept = await service.store.find(_order);
      expect(kept?.state, PendingVerificationState.failed);
      expect(service.uiStatusOf(kept!), RechargeUiStatus.unsuccessful);
      // The closed order is re-checked once, never again.
      await service.recoverPending();
      expect(status.orderIds.length, 1);
    });

    test('a "failed" order the backend later captured blocks repay', () async {
      final service = _service(_Transport([() => _ok()]),
          status: _Status((id) => _statusBody({
                'orderId': id,
                'paymentStatus': 'CAPTURED',
                'walletCreditStatus': 'PENDING',
              })));
      await service.recordCheckoutOpened(
          orderId: _order, amountPaise: 10000, userId: _user, plan: 0);
      await service.recordCheckoutClosed(_order, reason: 'failed');
      await service.recoverPending();
      expect((await service.unresolvedPaymentFor(_user))?.orderId, _order);
      final record = await service.store.find(_order);
      expect(service.uiStatusOf(record!), RechargeUiStatus.confirmationPending);
    });

    test('duplicate callbacks / recovery never send a second verify', () async {
      final gate = Completer<http.Response>();
      final transport = _Transport([() => gate.future]);
      final service = _service(transport);
      final a = _success(service);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final b = service.recoverPending();
      gate.complete(_ok());
      expect((await a).success, isTrue);
      await b;
      expect(transport.bodies.length, 1);
    });
  });

  group('F. authentication expiry', () {
    test(
        '401 keeps the payment pending without retry loops, then recovers '
        'after sign-in', () async {
      var signedIn = false;
      final transport = _Transport([
        () => signedIn
            ? _ok()
            : http.Response(jsonEncode({'message': 'Unauthorized'}), 401),
      ]);
      final service = _service(transport);
      final result = await _success(service);
      expect(result.pendingVerification, isTrue);
      expect(transport.bodies.length, 1);
      expect((await service.store.find(_order))?.state,
          PendingVerificationState.pending);

      signedIn = true;
      expect(await service.recoverPending(), 1);
      expect(jsonEncode(transport.bodies[0]), jsonEncode(transport.bodies[1]));
    });
  });

  group('G. duplicate protection', () {
    test('repeated callbacks share one verification request', () async {
      final gate = Completer<http.Response>();
      final transport = _Transport([() => gate.future]);
      final service = _service(transport);
      final a = _success(service);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final b = _success(service);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      gate.complete(_ok());
      expect((await a).success, isTrue);
      expect((await b).success, isTrue);
      expect(transport.bodies.length, 1);
    });

    test('"already verified" with success=true is treated as verified',
        () async {
      final transport = _Transport([() => _ok('Payment already verified')]);
      final result = await _success(_service(transport));
      expect(result.success, isTrue);
    });

    test('success=false is a confirmed failure: not retried, not success',
        () async {
      final transport = _Transport([
        () => http.Response(
            jsonEncode({'success': false, 'message': 'Invalid signature'}),
            400),
      ]);
      final service = _service(transport);
      final result = await _success(service);
      expect(result.success, isFalse);
      expect(result.message, contains(_payment));
      expect(transport.bodies.length, 1);
      expect((await service.store.find(_order))?.state,
          PendingVerificationState.rejected);
      expect(await service.recoverPending(), 0);
      expect(transport.bodies.length, 1);
    });
  });

  group('H. amount and order validation', () {
    test('verify amount comes from integer paise without rounding drift', () {
      for (final entry in {
        10000: '100.0',
        1055: '10.55',
        1: '0.01',
        999999: '9999.99',
      }.entries) {
        final record = PendingRazorpayVerification(
          orderId: _order,
          paymentId: _payment,
          signature: _signature,
          amountPaise: entry.key,
          userId: _user,
          plan: 0,
          createdAt: DateTime.now().toUtc(),
          state: PendingVerificationState.pending,
        );
        expect(jsonEncode(record.verifyBody()['amount']), entry.value);
      }
    });

    test('order ID mismatch is not verified and is kept for reconciliation',
        () async {
      final transport = _Transport([() => _ok()]);
      final service = _service(transport);
      final result =
          await _success(service, callbackOrderId: 'order_DIFFERENT00001');
      expect(transport.bodies, isEmpty);
      expect(result.success, isFalse);
      expect(result.pendingVerification, isTrue);
      expect((await service.store.find('order_DIFFERENT00001'))?.state,
          PendingVerificationState.needsReconciliation);
    });

    test('missing order ID or signature with a payment ID is kept, not sent',
        () async {
      final transport = _Transport([() => _ok()]);
      final service = _service(transport);
      await _success(service, callbackOrderId: null);
      await _success(service, signature: null);
      expect(transport.bodies, isEmpty);
      final records = await service.store.loadAll();
      expect(
          records.every(
              (r) => r.state == PendingVerificationState.needsReconciliation),
          isTrue);
    });

    test('missing payment ID is reported as incomplete, nothing stored',
        () async {
      final service = _service(_Transport([() => _ok()]));
      final result = await _success(service, paymentId: null);
      expect(result.success, isFalse);
      expect(result.pendingVerification, isFalse);
      expect(await _unresolved(service), isEmpty);
    });
  });

  group('response classification', () {
    test('maps statuses to retryable / final outcomes', () {
      RazorpayVerificationStatus of(int code, String body) =>
          RazorpayWalletVerificationService.classifyResponse(code, body).status;
      expect(of(200, '{"success":true}'), RazorpayVerificationStatus.verified);
      expect(of(200, '{"success":false}'), RazorpayVerificationStatus.rejected);
      expect(of(200, '<html>'), RazorpayVerificationStatus.server);
      expect(of(502, ''), RazorpayVerificationStatus.server);
      expect(of(429, ''), RazorpayVerificationStatus.server);
      expect(of(401, ''), RazorpayVerificationStatus.unauthenticated);
      expect(of(400, '{}'), RazorpayVerificationStatus.rejected);
      expect(of(409, '{}'), RazorpayVerificationStatus.server);
      expect(of(404, '{}'), RazorpayVerificationStatus.unresolved);
    });

    test('platform gate: non-Android is a no-op', () async {
      RazorpayWalletVerificationService.debugPlatformOverride = false;
      final service = _service(_Transport([() => _ok()]));
      await service.recordCheckoutOpened(
          orderId: _order, amountPaise: 100, userId: _user, plan: 0);
      expect(await _unresolved(service), isEmpty);
      expect(await service.recoverPending(), 0);
    });

    test('PaymentResult exposes pendingVerification in its map', () {
      const result = PaymentResult(
          success: false, message: 'm', pendingVerification: true);
      expect(result.toMap()['pendingVerification'], isTrue);
      expect(const PaymentResult(success: true, message: 'm').toMap(),
          isNot(contains('pendingVerification')));
    });
  });

  group('M. reconciliation, status checks and pending list', () {
    http.Response credited(String orderId, {String? paymentId}) => _statusBody({
          'orderId': orderId,
          'paymentStatus': 'CAPTURED',
          'walletCreditStatus': 'CREDITED',
          'paymentId': paymentId ?? _payment,
          'creditedAmount': 98.5,
          'creditedAt': '2026-12-07T10:00:00Z',
          'walletHistoryId': 'wh_1',
        });

    test('status for another order is never accepted as a credit', () async {
      final service = _service(
        _Transport([() => _ok()]),
        status: _Status((_) => credited('order_SOMEONE_ELSE')),
      );
      final result = await _success(service);
      expect(result.success, isFalse);
      expect(result.pendingVerification, isTrue);
    });

    test('CREDITED for a different payment ID is not this payment', () async {
      final service = _service(
        _Transport([() => _ok()]),
        status: _Status((id) => credited(id, paymentId: 'pay_OTHER')),
      );
      expect((await _success(service)).success, isFalse);
      expect((await service.store.loadAll()).single.orderId, _order);
    });

    test('credited amount comes only from the backend', () async {
      final service = _service(
        _Transport([() => _ok()]),
        status: _Status((id) => credited(id)),
      );
      final result = await _success(service);
      expect(result.success, isTrue);
      expect(result.creditedAmount, 98.5);
    });

    test('recovery reconciles via POST when available and credits once',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending(
        state: PendingVerificationState.needsReconciliation,
      ));
      final transport = _Transport([() => _ok()]);
      final reconcile = _Status((id) => credited(id));
      final service = _service(
        transport,
        status: _Status((id) => _statusBody({
              'orderId': id,
              'paymentStatus': 'CAPTURED',
              'walletCreditStatus': 'PENDING',
            })),
        reconcile: reconcile,
      );
      expect(await service.recoverPending(), 1);
      expect(reconcile.orderIds, [_order], reason: 'original order only');
      expect(transport.bodies, isEmpty, reason: 'no verify needed');
      expect(await _unresolved(service), isEmpty);
    });

    test('POST missing (production today): falls back to GET, asked once',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending(
        state: PendingVerificationState.needsReconciliation,
      ));
      final reconcile = _Status(); // 404
      final service = _service(
        _Transport([() => _ok()]),
        reconcile: reconcile,
        status: _Status((id) => _statusBody({
              'orderId': id,
              'walletCreditStatus': 'PENDING',
            })),
      );
      await service.recoverPending();
      await service.recoverPending();
      await service.checkRechargeStatus(_order);
      expect(reconcile.orderIds.length, 1);
    });

    test('automatic reconcile is bounded by backoff; manual check is not',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending(
        state: PendingVerificationState.needsReconciliation,
      ));
      final reconcile = _Status((id) => _statusBody({
            'orderId': id,
            'walletCreditStatus': 'PENDING',
          }));
      final service = _service(
        _Transport([() => _ok()]),
        reconcile: reconcile,
        status: _Status((id) => _statusBody({
              'orderId': id,
              'walletCreditStatus': 'PENDING',
            })),
      );
      for (var i = 0; i < 5; i++) {
        await service.recoverPending();
      }
      expect(reconcile.orderIds.length, 1, reason: 'no loop within 1 min');
      await service.checkRechargeStatus(_order);
      expect(reconcile.orderIds.length, 2);
    });

    test('abandoned checkout (no payment) is never reconciled', () async {
      await PendingRazorpayVerificationStore().upsert(_pending(
        state: PendingVerificationState.awaitingCallback,
      ));
      final reconcile = _Status((id) => credited(id));
      final service = _service(
        _Transport([() => _ok()]),
        reconcile: reconcile,
        status: _Status((id) => _statusBody({
              'orderId': id,
              'paymentStatus': 'CREATED',
              'walletCreditStatus': 'NOT_CREDITED',
            })),
      );
      await service.recoverPending();
      expect(reconcile.orderIds, isEmpty);
    });

    test('check status: credited -> success with amount, record removed',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending(
        state: PendingVerificationState.needsReconciliation,
      ));
      final service = _service(
        _Transport([() => _ok()]),
        status: _Status((id) => credited(id)),
      );
      final result = await service.checkRechargeStatus(_order);
      expect(result.success, isTrue);
      expect(result.creditedAmount, 98.5);
      expect(await _unresolved(service), isEmpty);
    });

    test("check status never touches another account's payment", () async {
      await PendingRazorpayVerificationStore().upsert(_pending(userId: 99));
      final transport = _Transport([() => _ok()]);
      final status = _Status((id) => credited(id));
      final service = _service(transport, status: status);
      final result = await service.checkRechargeStatus(_order);
      expect(result.success, isFalse);
      expect(transport.bodies, isEmpty);
      expect(status.orderIds, isEmpty);
      expect((await service.store.loadAll()).single.userId, 99);
    });

    test('check status: unpaid order reported FAILED -> unsuccessful, cleared',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending(
        state: PendingVerificationState.awaitingCallback,
      ));
      final service = _service(
        _Transport([() => _ok()]),
        status: _Status((id) => _statusBody({
              'orderId': id,
              'paymentStatus': 'FAILED',
            })),
      );
      final result = await service.checkRechargeStatus(_order);
      expect(result.success, isFalse);
      expect(result.pendingVerification, isFalse);
      expect(await _unresolved(service), isEmpty);
    });

    test('check status: LEGACY_REVIEW -> under review, record kept', () async {
      await PendingRazorpayVerificationStore().upsert(_pending(
        state: PendingVerificationState.awaitingCallback,
      ));
      final service = _service(
        _Transport([() => _ok()]),
        status: _Status((id) => _statusBody({
              'orderId': id,
              'walletCreditStatus': 'LEGACY_REVIEW',
            })),
      );
      final result = await service.checkRechargeStatus(_order);
      expect(result.underReview, isTrue);
      expect((await service.store.loadAll()).single.state,
          PendingVerificationState.needsReconciliation);
    });

    test('pending list: own only, no abandoned checkouts, 24 h -> support',
        () async {
      final store = PendingRazorpayVerificationStore();
      final old = DateTime.now().toUtc().subtract(const Duration(hours: 25));
      await store.upsert(_pending());
      await store.upsert(PendingRazorpayVerification(
        orderId: 'order_OLD',
        paymentId: 'pay_OLD',
        signature: 's',
        amountPaise: 9900,
        userId: _user,
        plan: 0,
        createdAt: old,
        state: PendingVerificationState.pending,
      ));
      await store.upsert(PendingRazorpayVerification(
        orderId: 'order_REVIEW',
        amountPaise: 5000,
        userId: _user,
        plan: 0,
        createdAt: DateTime.now().toUtc(),
        state: PendingVerificationState.rejected,
        paymentId: 'pay_R',
      ));
      await store.upsert(PendingRazorpayVerification(
        orderId: 'order_ABANDONED',
        amountPaise: 5000,
        userId: _user,
        plan: 0,
        createdAt: DateTime.now().toUtc(),
        state: PendingVerificationState.awaitingCallback,
      ));
      await store.upsert(PendingRazorpayVerification(
        orderId: 'order_OTHER_USER',
        paymentId: 'pay_O',
        signature: 's',
        amountPaise: 5000,
        userId: 99,
        plan: 0,
        createdAt: DateTime.now().toUtc(),
        state: PendingVerificationState.pending,
      ));
      final service = _service(_Transport([() => _ok()]));
      final views = await service.pendingFor(_user);
      expect(
          views.map((v) => v.orderId), ['order_OLD', _order, 'order_REVIEW']);
      expect(views.first.display, PendingRechargeDisplay.needsSupport);
      expect(views.first.amountRupees, 99);
      expect(views.first.reference, 'pay_OLD');
      expect(views[1].display, PendingRechargeDisplay.confirming);
      expect(views[2].display, PendingRechargeDisplay.underReview);
    });

    test('store changes notify listeners (wallet page refresh)', () async {
      final service = _service(_Transport([() => _ok()]));
      final before = service.changes.value;
      await service.store.upsert(_pending());
      expect(service.changes.value, greaterThan(before));
    });
  });

  group('N. local recharge attempts (Proceed to Pay -> resolution)', () {
    http.Response creditedBody(String orderId) => _statusBody({
          'orderId': orderId,
          'paymentStatus': 'CAPTURED',
          'walletCreditStatus': 'CREDITED',
          'paymentId': _payment,
          'creditedAmount': 500,
          'walletHistoryId': '901',
        });

    test('Proceed to Pay creates one persistent attempt immediately', () async {
      final service = _service(_Transport([() => _ok()]));
      final attempt = await service.beginAttempt(
          userId: _user, amountPaise: 50000, plan: 0);
      expect(attempt.localId, startsWith('rcg_'));
      expect(attempt.attemptRef, attempt.localId);
      expect(attempt.hasOrder, isFalse);
      // Survives a restart: a new service instance reads it back.
      final restarted = _service(_Transport([() => _ok()]));
      final items = await restarted.historyFor(_user);
      expect(items.single.localId, attempt.localId);
      expect(items.single.amountRupees, 500);
      expect(items.single.status, RechargeUiStatus.interrupted,
          reason: 'not in progress in this (restarted) session');
      expect(await service.historyFor(_user).then((i) => i.single.status),
          RechargeUiStatus.processing);
      expect(await restarted.historyFor(99), isEmpty,
          reason: 'never shown to another account');
    });

    test('order, payment and credit update the same attempt', () async {
      final service =
          _service(_Transport([() => _ok()]), status: _Status(creditedBody));
      final attempt = await service.beginAttempt(
          userId: _user, amountPaise: 50000, plan: 0);
      await service.recordCheckoutOpened(
        localId: attempt.localId,
        orderId: _order,
        amountPaise: 50000,
        userId: _user,
        plan: 0,
      );
      var all = await service.store.loadAll();
      expect(all.single.localId, attempt.localId);
      expect(all.single.orderId, _order);
      expect(all.single.state, PendingVerificationState.awaitingCallback);
      expect(service.uiStatusOf(all.single), RechargeUiStatus.pending);

      final result = await _success(service, amountPaise: 50000);
      expect(result.success, isTrue);
      expect(result.creditedAmount, 500);
      all = await service.store.loadAll();
      expect(all.length, 1, reason: 'never a second record for one recharge');
      expect(all.single.localId, attempt.localId);
      expect(all.single.state, PendingVerificationState.credited);
      expect(all.single.walletHistoryId, '901');
      expect(service.uiStatusOf(all.single), RechargeUiStatus.successful);
      expect(await service.unresolvedPaymentFor(_user), isNull);
    });

    test('signatures are never written to SharedPreferences', () async {
      final service = _service(_Transport([() => http.Response('', 503)]),
          status: _Status.missing());
      await _success(service);
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(PendingRazorpayVerificationStore.storageKey)!;
      expect(raw, isNot(contains(_signature)));
      // Still available for the retry (secure storage).
      final restarted = _service(_Transport([() => _ok()]));
      expect((await restarted.store.find(_order))?.signature, _signature);
    });

    test('records saved by the current app version still load', () async {
      SharedPreferences.setMockInitialValues({
        PendingRazorpayVerificationStore.storageKey: jsonEncode([
          {
            'orderId': _order,
            'paymentId': _payment,
            'signature': _signature,
            'amountPaise': 10000,
            'userId': _user,
            'plan': 0,
            'createdAt': DateTime.now().toUtc().toIso8601String(),
            'state': 'pending',
            'attempts': 1,
          }
        ]),
      });
      final service = _service(_Transport([() => _ok()]));
      final record = (await service.store.loadAll()).single;
      expect(record.localId, 'order:$_order');
      expect(record.canVerify, isTrue);
      expect(await service.recoverPending(), 1);
    });

    test('interrupted order creation: Interrupted, never status-checked',
        () async {
      final status = _Status(creditedBody);
      final service = _service(_Transport([() => _ok()]), status: status);
      final attempt = await service.beginAttempt(
          userId: _user, amountPaise: 50000, plan: 0);
      await service.markOrderFailed(attempt.localId, ambiguous: true);
      final item = (await service.historyFor(_user)).single;
      expect(item.status, RechargeUiStatus.interrupted);
      expect(item.canCheckStatus, isFalse);
      expect(item.canDismiss, isTrue);
      final result = await service.checkRechargeStatus(attempt.localId);
      // Nothing was paid: reported as not started, never as Interrupted
      // (otherwise Check Payment Status would show the same pop-up again).
      expect(result.interrupted, isFalse);
      expect(result.success, isFalse);
      expect(result.pendingVerification, isFalse);
      expect(result.notice, 'not_started');
      expect(status.orderIds, isEmpty, reason: 'no order -> no status call');
      await service.recoverPending();
      expect(status.orderIds, isEmpty);
      expect(await service.unresolvedPaymentFor(_user), isNull,
          reason: 'nothing was paid: a new recharge is allowed');
      await service.cancelAttempt(attempt.localId);
      expect((await service.historyFor(_user)).single.status,
          RechargeUiStatus.cancelled);
    });

    test('definitive order failure: Payment Unsuccessful', () async {
      final service = _service(_Transport([() => _ok()]));
      final attempt = await service.beginAttempt(
          userId: _user, amountPaise: 50000, plan: 0);
      await service.markOrderFailed(attempt.localId, ambiguous: false);
      expect((await service.historyFor(_user)).single.status,
          RechargeUiStatus.unsuccessful);
    });

    test('blocked attempt (earlier payment unresolved) is discarded', () async {
      final service = _service(_Transport([() => _ok()]));
      final attempt = await service.beginAttempt(
          userId: _user, amountPaise: 50000, plan: 0);
      await service.discardUnstartedAttempt(attempt.localId);
      expect(await service.store.loadAll(), isEmpty);
    });

    test('Check Payment Status: no internet -> saved, nothing marked failed',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending(
        state: PendingVerificationState.awaitingCallback,
      ));
      final status = _Status(creditedBody);
      final service =
          _service(_Transport([() => _ok()]), status: status, online: false);
      final result = await service.checkRechargeStatus(_order);
      expect(result.notice, 'no_internet');
      expect(result.success, isFalse);
      expect(status.orderIds, isEmpty);
      expect((await service.store.find(_order))?.state,
          PendingVerificationState.awaitingCallback);
    });

    test('Check Payment Status: timeout -> saved, said so, still pending',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending(
        state: PendingVerificationState.awaitingCallback,
      ));
      final service = _service(
        _Transport([() => _ok()]),
        status: _Status((_) => Completer<http.Response>().future),
        timeout: const Duration(milliseconds: 20),
      );
      final result = await service.checkRechargeStatus(_order);
      expect(result.notice, 'timeout');
      expect(result.pendingVerification, isTrue);
      expect((await service.store.find(_order))?.isClosed, isFalse);
    });

    test('Check Payment Status: repeated taps share one request; cooldown',
        () async {
      await PendingRazorpayVerificationStore().upsert(_pending(
        state: PendingVerificationState.awaitingCallback,
      ));
      final status = _Status((id) => _statusBody({
            'orderId': id,
            'paymentStatus': 'AUTHORIZED',
            'walletCreditStatus': 'PENDING',
          }));
      final reconcile = _Status((id) => _statusBody({
            'orderId': id,
            'paymentStatus': 'AUTHORIZED',
            'walletCreditStatus': 'PENDING',
          }));
      final service = _service(_Transport([() => _ok()]),
          status: status, reconcile: reconcile);
      final a = service.checkRechargeStatus(_order);
      final b = service.checkRechargeStatus(_order);
      await Future.wait([a, b]);
      // One check = one GET + one POST (original order), shared by both taps.
      expect(status.orderIds, [_order], reason: 'concurrent taps share one');
      expect(reconcile.orderIds, [_order]);
      final c = await service.checkRechargeStatus(_order);
      expect(c.notice, 'cooldown');
      expect(status.orderIds.length, 1, reason: 'within the cooldown');
      expect(reconcile.orderIds.length, 1);
    });

    test('account switched during a check: result not shown', () async {
      await PendingRazorpayVerificationStore().upsert(_pending(
        state: PendingVerificationState.awaitingCallback,
      ));
      var user = _user;
      final gate = Completer<http.Response>();
      final service = RazorpayWalletVerificationService(
        transport: _Transport([() => _ok()]).call,
        statusTransport: (_) => gate.future,
        reconcileTransport: _Status().call,
        currentUserId: () async => user,
        hasAuthToken: () async => true,
        isOnline: () async => true,
        diagnosticHeaders: () async => {},
        retryDelays: const [],
        followUpDelays: const [],
      );
      final pending = service.checkRechargeStatus(_order);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      user = 99; // logout + another account signs in
      gate.complete(creditedBody(_order));
      expect((await pending).notice, 'account_changed');
    });

    test('create-order sends the attempt reference as idempotencyKey',
        () async {
      final api = _OrderApi(_order500);
      await RazorpayPaymentService(apiHelper: api).createOrder(
          amount: 500, userId: _user, idempotencyKey: 'rcg_123_ab');
      expect(api.urls.single.queryParameters['idempotencyKey'], 'rcg_123_ab');
      expect(api.methods, ['POST']);
    });
  });

  group('I. wallet refresh after a confirmed credit', () {
    Future<(Map<String, Object>, List<Uri>)> run(
        WalletProvider provider) async {
      final calls = <Uri>[];
      final result = await http.runWithClient(
        provider.onPaymentVerified,
        () => MockClient((request) async {
          calls.add(request.url);
          return _ok();
        }),
      );
      return (result, calls);
    }

    test('reloads once; never compares balances or calls add-amount', () async {
      // Balance does not change: the app must not "make up" the credit.
      final wallet = _ScriptedWalletService([0]);
      final provider = WalletProvider(
        walletService: wallet,
        balanceRefreshDelays: const [Duration.zero, Duration.zero],
      );
      final (result, calls) = await run(provider);
      expect(result['success'], isTrue);
      expect(wallet.refreshCount, 1);
      expect(calls, isEmpty, reason: 'no add-amount, no other credit call');
    });

    test('a failed reload is retried (bounded); the credit stays confirmed',
        () async {
      final wallet = _ScriptedWalletService([0], failures: 2);
      final provider = WalletProvider(
        walletService: wallet,
        balanceRefreshDelays: const [Duration.zero, Duration.zero],
      );
      final (result, calls) = await run(provider);
      expect(result['success'], isTrue);
      expect(wallet.refreshCount, 3);
      expect(calls, isEmpty);
    });

    test('reload still failing: "not updated yet", still no client credit',
        () async {
      final wallet = _ScriptedWalletService([0], failures: 99);
      final provider = WalletProvider(
        walletService: wallet,
        balanceRefreshDelays: const [Duration.zero, Duration.zero],
      );
      final (result, calls) = await run(provider);
      expect(result['success'], isTrue);
      expect(result['message'].toString(), contains('not updated yet'));
      expect(wallet.refreshCount, 3);
      expect(calls.where((u) => u.path.endsWith('add-amount')), isEmpty);
    });

    test('the app has no amount-only add-amount call anywhere', () {
      for (final file in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        if (file.path.contains('/l10n/')) continue;
        expect(file.readAsStringSync().contains('add-amount'), isFalse,
            reason: file.path);
      }
    });
  });

  group('K. closed Checkout (cancel/error callback) is decided by the backend',
      () {
    Future<RazorpayWalletVerificationService> opened(_Status status,
        {_Status? reconcile}) async {
      final service = _service(_Transport([() => _ok()]),
          status: status, reconcile: reconcile);
      await service.recordCheckoutOpened(
          orderId: _order, amountPaise: 10000, userId: _user, plan: 0);
      await service.recordCheckoutClosed(_order,
          reason: 'cancelled', cancelled: true);
      return service;
    }

    _Status answer(String payment, String credit, {double? amount}) =>
        _Status((id) => _statusBody({
              'orderId': id,
              'paymentStatus': payment,
              'walletCreditStatus': credit,
              if (amount != null) 'creditedAmount': amount,
              if (payment == 'CAPTURED') 'razorpayPaymentId': _payment,
            }));

    test('paid then closed, backend CREDITED: Successful with its amount',
        () async {
      final service = await opened(answer('CAPTURED', 'CREDITED', amount: 1));
      final r = await service.resolveClosedCheckout(_order, cancelled: true);
      expect(r.success, isTrue);
      expect(r.cancelled, isFalse);
      expect(r.creditedAmount, 1);
      expect((await service.store.find(_order))!.state,
          PendingVerificationState.credited);
    });

    test('paid then closed, captured but not credited: Processing, '
        'reconciled, duplicate payment blocked', () async {
      final reconcile = answer('CAPTURED', 'PENDING');
      final service =
          await opened(answer('CAPTURED', 'PENDING'), reconcile: reconcile);
      final r = await service.resolveClosedCheckout(_order, cancelled: true);
      expect(r.cancelled, isFalse);
      expect(r.pendingVerification, isTrue);
      expect(reconcile.orderIds, [_order], reason: 'active reconciliation');
      final record = (await service.store.find(_order))!;
      expect(record.lastOutcome, paymentReceivedAwaitingCredit);
      expect(await service.unresolvedPaymentFor(_user), isNotNull);
    });

    test('unpaid right after closing: stays Processing (not proof)',
        () async {
      final service = await opened(answer('CREATED', 'PENDING'));
      final r = await service.resolveClosedCheckout(_order, cancelled: true);
      expect(r.cancelled, isFalse);
      expect(r.pendingVerification, isTrue);
      final record = (await service.store.find(_order))!;
      expect(record.state, PendingVerificationState.awaitingCallback);
      expect(record.lastOutcome, checkoutClosedOutcome);
      expect(record.lastCheckedAt, isNotNull);
    });

    test('backend confirms CANCELLED: Cancelled', () async {
      final service = await opened(answer('CANCELLED', 'NOT_CREDITED'));
      final r = await service.resolveClosedCheckout(_order, cancelled: true);
      expect(r.cancelled, isTrue);
      expect((await service.store.find(_order))!.state,
          PendingVerificationState.cancelled);
    });

    test('backend confirms FAILED: Failed (not Cancelled)', () async {
      final service = await opened(answer('FAILED', 'NOT_CREDITED'));
      final r = await service.resolveClosedCheckout(_order);
      expect(r.cancelled, isFalse);
      expect(r.pendingVerification, isFalse);
      expect(r.success, isFalse);
      expect((await service.store.find(_order))!.state,
          PendingVerificationState.failed);
    });

    for (final code in [502, 503, 504]) {
      test('status API HTTP $code: kept Processing', () async {
        final service =
            await opened(_Status((_) => http.Response('<html/>', code)));
        final r = await service.resolveClosedCheckout(_order, cancelled: true);
        expect(r.cancelled, isFalse);
        expect(r.pendingVerification, isTrue);
        expect((await service.store.find(_order))!.isClosed, isFalse);
      });
    }

    test('status API timeout: kept Processing with a timeout notice',
        () async {
      final service = await opened(_Status(
          (_) => Completer<http.Response>().future)); // never answers
      final r = await service.resolveClosedCheckout(_order, cancelled: true);
      expect(r.pendingVerification, isTrue);
      expect(r.notice, 'timeout');
      expect((await service.store.find(_order))!.isClosed, isFalse);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('success callback after the cancel callback wins', () async {
      final service = await opened(answer('CREATED', 'PENDING'));
      await _success(service);
      final record = (await service.store.find(_order))!;
      expect(record.paymentId, _payment);
      expect(record.state, isNot(PendingVerificationState.cancelled));
      // A further (late) cancel callback cannot touch it.
      await service.recordCheckoutClosed(_order, cancelled: true);
      expect((await service.store.find(_order))!.state, record.state);
      final r = await service.resolveClosedCheckout(_order, cancelled: true);
      expect(r.cancelled, isFalse);
    });

    test('a late cancel callback never overwrites CREDITED', () async {
      final service = await opened(answer('CAPTURED', 'CREDITED', amount: 1));
      await service.resolveClosedCheckout(_order, cancelled: true);
      await service.recordCheckoutClosed(_order, cancelled: true);
      final r = await service.resolveClosedCheckout(_order, cancelled: true);
      expect(r.success, isTrue);
      expect((await service.store.find(_order))!.state,
          PendingVerificationState.credited);
    });

    test('still unpaid after the abandonment window: recovery cancels it '
        '(existing rule)', () async {
      final service = _service(_Transport([() => _ok()]),
          status: answer('CREATED', 'PENDING'));
      await service.store.upsert(PendingRazorpayVerification(
        orderId: _order,
        amountPaise: 10000,
        userId: _user,
        plan: 0,
        createdAt: DateTime.now().toUtc().subtract(const Duration(hours: 1)),
        state: PendingVerificationState.awaitingCallback,
        lastOutcome: checkoutClosedOutcome,
      ));
      await service.recoverPending();
      final record = (await service.store.find(_order))!;
      expect(record.state, PendingVerificationState.cancelled);
      expect(record.lastOutcome, 'abandoned');
    });
  });

}

/// Returns scripted balances on each refresh (last value repeats).
class _ScriptedWalletService extends WalletService {
  _ScriptedWalletService(this.balances, {this.failures = 0});

  final List<double> balances;

  /// The first [failures] refreshes fail.
  int failures;
  int refreshCount = 0;

  @override
  Future<Map<String, Object>> refreshWalletSnapshot() async {
    if (failures > 0) {
      failures--;
      refreshCount++;
      return {'success': false, 'message': 'offline'};
    }
    final balance = balances[
        refreshCount < balances.length ? refreshCount : balances.length - 1];
    refreshCount++;
    return {
      'success': true,
      'wallet': Wallet(balance: balance),
      'balance': balance,
      'transactions': <Transactions>[],
      'historyUpdated': true,
      'message': 'ok',
    };
  }

  @override
  Future<WalletHistory> getTransactionHistory() async =>
      WalletHistory(success: true, message: 'ok', data: <Transactions>[]);
}

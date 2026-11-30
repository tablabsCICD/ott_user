import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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

  Future<http.Response> call(Map<String, dynamic> body) async {
    bodies.add(Map<String, dynamic>.of(body));
    final step = bodies.length <= script.length
        ? script[bodies.length - 1]
        : script.last;
    return step();
  }
}

RazorpayWalletVerificationService _service(
  _Transport transport, {
  int? userId = _user,
  bool hasToken = true,
  Duration timeout = const Duration(seconds: 5),
}) =>
    RazorpayWalletVerificationService(
      transport: transport.call,
      currentUserId: () async => userId,
      hasAuthToken: () async => hasToken,
      requestTimeout: timeout,
      retryDelays: const [Duration.zero, Duration.zero],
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

void main() {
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
      expect(await service.store.loadAll(), isEmpty);
    });

    test('payment details are persisted before the verify request is sent',
        () async {
      late PendingRazorpayVerification? seenDuringRequest;
      final service = RazorpayWalletVerificationService(
        currentUserId: () async => _user,
        hasAuthToken: () async => true,
        retryDelays: const [],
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
      expect(await service.store.loadAll(), isEmpty);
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
      expect(await service.store.loadAll(), isEmpty);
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
      expect(await restarted.store.loadAll(), isEmpty);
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
    test('failure/cancel removes only an awaiting record', () async {
      final service = _service(_Transport([() => _ok()]));
      await service.recordCheckoutOpened(
          orderId: _order, amountPaise: 10000, userId: _user, plan: 0);
      await service.recordCheckoutClosed(_order, reason: 'cancelled');
      expect(await service.store.loadAll(), isEmpty);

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
      expect(await service.store.loadAll(), isEmpty);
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
      expect(of(409, '{}'), RazorpayVerificationStatus.unresolved);
    });

    test('platform gate: non-Android is a no-op', () async {
      RazorpayWalletVerificationService.debugPlatformOverride = false;
      final service = _service(_Transport([() => _ok()]));
      await service.recordCheckoutOpened(
          orderId: _order, amountPaise: 100, userId: _user, plan: 0);
      expect(await service.store.loadAll(), isEmpty);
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

  group('I. wallet refresh after verification', () {
    test('Android: delayed balance is refreshed, add-amount is never called',
        () async {
      final wallet = _ScriptedWalletService([0, 0, 0, 100]);
      final provider = WalletProvider(
        walletService: wallet,
        clientCreditFallbackDisabled: true,
        balanceRefreshDelays: const [
          Duration.zero,
          Duration.zero,
          Duration.zero
        ],
      );
      final calls = <Uri>[];
      final result = await http.runWithClient(
        () => provider.onPaymentVerified(expectedAmount: 100),
        () => MockClient((request) async {
          calls.add(request.url);
          return _ok();
        }),
      );
      expect(result['success'], isTrue);
      expect(provider.walletBalance, 100);
      expect(calls, isEmpty);
    });

    test('Android: balance still behind -> verified/pending message, no credit',
        () async {
      final wallet = _ScriptedWalletService([0]);
      final provider = WalletProvider(
        walletService: wallet,
        clientCreditFallbackDisabled: true,
        balanceRefreshDelays: const [Duration.zero, Duration.zero],
      );
      final calls = <Uri>[];
      final result = await http.runWithClient(
        () => provider.onPaymentVerified(expectedAmount: 100),
        () => MockClient((request) async {
          calls.add(request.url);
          return _ok();
        }),
      );
      expect(result['success'], isTrue);
      expect(result['message'].toString(), contains('not updated yet'));
      expect(calls.where((u) => u.path.endsWith('add-amount')), isEmpty);
      expect(wallet.refreshCount, 3);
    });

    test('non-Android (iOS) keeps the existing fallback unchanged', () async {
      final wallet = _ScriptedWalletService([0]);
      final provider = WalletProvider(
        walletService: wallet,
        clientCreditFallbackDisabled: false,
      );
      final calls = <Uri>[];
      SharedPreferences.setMockInitialValues({
        'loggedUser': jsonEncode({'id': _user}),
      });
      await http.runWithClient(
        () => provider.onPaymentVerified(expectedAmount: 100),
        () => MockClient((request) async {
          calls.add(request.url);
          return http.Response(
              jsonEncode({
                'success': true,
                'data': {'balance': 100}
              }),
              200);
        }),
      );
      expect(calls.where((u) => u.path.endsWith('add-amount')).length, 1);
    }, timeout: const Timeout(Duration(seconds: 10)));
  });
}

/// Returns scripted balances on each refresh (last value repeats).
class _ScriptedWalletService extends WalletService {
  _ScriptedWalletService(this.balances);

  final List<double> balances;
  int refreshCount = 0;

  @override
  Future<Map<String, Object>> refreshWalletSnapshot() async {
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

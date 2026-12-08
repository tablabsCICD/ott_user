import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_payment_service.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/core/payment/razorpay/wallet_order_diagnostics.dart';
import 'package:ott/app/core/services/PaymentService.dart';
import 'package:ott/app/pages/wallet%20page/PaymentPage.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Create Order answers with [failure] (or an order when null). Checkout is
/// recorded, never opened.
class _OrderStub extends RazorpayPaymentService {
  _OrderStub(this.failure);

  final Object? failure;
  final List<String> calls = [];

  @override
  Future<PaymentOrder> createOrder({
    required double amount,
    required int userId,
    String? idempotencyKey,
  }) async {
    calls.add('createOrder');
    final error = failure;
    if (error != null) throw error;
    return PaymentOrder(
      orderId: 'order_ok',
      amount: (amount * 100).round(),
      currency: 'INR',
      receipt: 'r',
    );
  }

  @override
  Future<PaymentResult> openCheckout({
    required PaymentOrder order,
    required double amount,
    String description = 'Add Money to Wallet',
    int plan = 0,
    VoidCallback? onConfirming,
    String? localId,
  }) async {
    calls.add('openCheckout');
    return PaymentResult(
      success: true,
      message: 'ok',
      orderId: order.orderId,
      creditedAmount: amount,
      gateway: PaymentGatewayType.razorpay,
    );
  }

  @override
  void dispose() {}
}

WalletOrderException _orderError(
  WalletOrderFailureKind kind, {
  int? status,
  String? exceptionType,
}) {
  final attempt = WalletOrderAttempt(
    attempt: 1,
    method: 'POST',
    url: 'https://example.invalid/api/razorpay/create-order',
    requestedAt: DateTime.now(),
    requestHeaders: const {},
  )
    ..statusCode = status
    ..exceptionType = exceptionType
    ..duration = const Duration(milliseconds: 120);
  return WalletOrderException(
    kind: kind,
    attempts: [attempt],
    amountRupees: 99,
    currency: 'INR',
    purpose: 'WALLET_RECHARGE',
    operatingSystem: 'Android',
  );
}

class _Case {
  const _Case(this.name, this.failure, this.expected,
      {this.offline = false, this.keptUnresolved = false});

  final String name;
  final Object? failure;
  final PaymentStatusKind? expected;
  final bool offline;

  /// Order outcome uncertain (no response / 5xx): the attempt stays open.
  final bool keptUnresolved;
}

const _channel = MethodChannel('dev.fluttercommunity.plus/connectivity');

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    // PaymentPage builds a debug report (app version) on order failures.
    PackageInfo.setMockInitialValues(
      appName: 'Filmytell',
      packageName: 'com.filmytell.ott',
      version: '2.0.6',
      buildNumber: '76',
      buildSignature: '',
    );
  });

  // One widget test for all cases: RazorpayWalletVerificationService is an
  // app-wide singleton (see payment_gateway_country_test.dart).
  testWidgets(
    'create-order failures are classified; none is "Payment Interrupted"',
    (tester) async {
      final cases = <_Case>[
        _Case('HTTP 502', _orderError(WalletOrderFailureKind.upstreamOrGateway,
            status: 502), PaymentStatusKind.serviceUnavailable,
            keptUnresolved: true),
        _Case('HTTP 503', _orderError(WalletOrderFailureKind.upstreamOrGateway,
            status: 503), PaymentStatusKind.serviceUnavailable,
            keptUnresolved: true),
        _Case('HTTP 500', _orderError(WalletOrderFailureKind.backendError,
            status: 500), PaymentStatusKind.serviceUnavailable,
            keptUnresolved: true),
        _Case('timeout while online', _orderError(
            WalletOrderFailureKind.network, exceptionType: 'TimeoutException'),
            PaymentStatusKind.serviceUnavailable, keptUnresolved: true),
        _Case('no response, device offline', _orderError(
            WalletOrderFailureKind.network, exceptionType: 'SocketException'),
            PaymentStatusKind.noInternet, offline: true, keptUnresolved: true),
        _Case('HTTP 401', _orderError(WalletOrderFailureKind.authentication,
            status: 401), PaymentStatusKind.notStarted),
        _Case('HTTP 400', _orderError(WalletOrderFailureKind.requestRejected,
            status: 400), PaymentStatusKind.notStarted),
        _Case('HTTP 409', _orderError(WalletOrderFailureKind.requestRejected,
            status: 409), PaymentStatusKind.notStarted),
        _Case('HTTP 429', _orderError(WalletOrderFailureKind.requestRejected,
            status: 429), PaymentStatusKind.notStarted),
        _Case('invalid order response',
            _orderError(WalletOrderFailureKind.invalidOrder, status: 200),
            PaymentStatusKind.notStarted),
        _Case('unexpected app error', StateError('boom'),
            PaymentStatusKind.notStarted, keptUnresolved: true),
        _Case('working internet and payment service', null,
            PaymentStatusKind.success),
      ];

      final failures = <String>[];
      for (final c in cases) {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          _channel,
          (call) async =>
              call.method == 'check' ? [c.offline ? 'none' : 'wifi'] : null,
        );
        SharedPreferences.setMockInitialValues({
          'loggedUser': jsonEncode({'id': 501}),
          'authToken': 'test-token',
        });
        final stub = _OrderStub(c.failure);
        Object? result;
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        await tester.pumpWidget(MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await Navigator.of(context).push<Object?>(
                  MaterialPageRoute<Object?>(
                    builder: (_) => PaymentPage(
                      amount: 99,
                      paymentService: PaymentService(razorpayService: stub),
                    ),
                  ),
                );
              },
              child: const Text('pay'),
            ),
          ),
        ));
        await tester.tap(find.text('pay'));
        for (var i = 0; i < 60 && result == null; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        final map = result is Map ? result as Map : const {};
        final kind = paymentStatusKindFor(result);
        final problems = <String>[
          if (kind != c.expected) 'kind=$kind expected=${c.expected}',
          if (map['interrupted'] == true) 'reported as interrupted',
          if (c.failure != null && stub.calls.contains('openCheckout'))
            'checkout opened after a failed order',
          if (stub.calls.where((x) => x == 'createOrder').length != 1)
            'createOrder calls=${stub.calls}',
          if (tester.takeException() case final e?) 'exception $e',
        ];
        if (c.failure != null) {
          final localId = map['localId'];
          final history =
              await RazorpayWalletVerificationService.instance.historyFor(501);
          final item =
              history.where((h) => h.localId == localId).firstOrNull;
          if (item == null) {
            problems.add('local attempt $localId was removed');
          } else if (item.record.hasOrder) {
            problems.add('local reference used as an order ID');
          } else if (c.keptUnresolved !=
              (item.record.state == PendingVerificationState.initiated)) {
            problems.add('attempt state ${item.record.state.name}');
          }
        }
        // ignore: avoid_print
        print('${problems.isEmpty ? 'PASS' : 'FAIL'}  ${c.name} -> '
            '${kind?.name} notice=${map['notice']} $problems');
        if (problems.isNotEmpty) failures.add('${c.name}: $problems');
        await tester.pumpWidget(const SizedBox());
      }
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
      tester.view.reset();
      expect(failures, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_payment_service.dart';
import 'package:ott/app/core/services/PaymentService.dart';
import 'package:ott/app/flavor/app_flavor.dart';
import 'package:ott/app/pages/wallet%20page/PaymentPage.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Records calls; checkout reports success, then waits for [confirm].
class _GatedRazorpay extends RazorpayPaymentService {
  final List<String> calls = [];
  final Completer<PaymentResult> confirm = Completer<PaymentResult>();

  @override
  Future<PaymentOrder> createOrder({
    required double amount,
    required int userId,
    String? idempotencyKey,
  }) async {
    calls.add('createOrder:$amount');
    return PaymentOrder(
      orderId: 'order_1',
      amount: (amount * 100).round(),
      currency: 'INR',
      receipt: '',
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
    calls.add('openCheckout:${order.orderId}:${order.amount}');
    onConfirming?.call(); // Razorpay reported success
    return confirm.future; // backend confirmation still running
  }

  @override
  void dispose() {}
}

void main() {
  late FlavorConfig previous;
  setUp(() {
    previous = FlavorConfig.current;
    FlavorConfig.current = const FlavorConfig.forFlavor(FilmytellFlavor.tv);
    // The wallet-verification store (recovery of interrupted payments) uses
    // secure storage; same mocks as final_ott's payment page tests.
    FlutterSecureStorage.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Filmytell',
      packageName: 'com.filmytell.ott',
      version: '1.0.3',
      buildNumber: '79',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({
      'loggedUser': jsonEncode({'id': 7}),
    });
  });
  tearDown(() => FlavorConfig.current = previous);

  testWidgets(
    'TV: checkout starts only from Open Checkout, once; Back is blocked '
    'while confirming',
    (tester) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final razorpay = _GatedRazorpay();
      Object? result;
      var returned = false;

      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await Navigator.of(context).push<Object?>(
                  MaterialPageRoute<Object?>(
                    builder: (_) => PaymentPage(
                      amount: 500,
                      paymentService: PaymentService(razorpayService: razorpay),
                    ),
                  ),
                );
                returned = true;
              },
              child: const Text('Add money'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('Add money'));
      await tester.pumpAndSettle();

      // TV never auto-starts a payment.
      expect(razorpay.calls, isEmpty);
      expect(find.text('Open Checkout'), findsOneWidget);

      // Remote Select on the autofocused button, pressed twice.
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
          razorpay.calls, ['createOrder:500.0', 'openCheckout:order_1:50000']);
      expect(find.byKey(const ValueKey('payment-confirming-title')),
          findsOneWidget);

      // Back while confirming does not leave the page.
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 100));
      expect(returned, isFalse);
      expect(find.byType(PaymentPage), findsOneWidget);

      razorpay.confirm.complete(const PaymentResult(
        success: true,
        message: 'ok',
        orderId: 'order_1',
        creditedAmount: 500,
      ));
      for (var i = 0; i < 10 && !returned; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(returned, isTrue);
      final map = result as Map;
      expect(map['success'], isTrue);
      expect(map['creditedAmount'], 500);
    },
  );
}

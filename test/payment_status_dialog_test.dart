import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/payment/models/payment_gateway_type.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'package:ott/app/widgets/pending_recharge_section.dart';
import 'package:ott/l10n/app_localizations.dart';

Widget _app(Widget home, {Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: ThemeData(
        brightness: brightness,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFCD2027),
          brightness: brightness,
        ),
      ),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: home),
    );

Future<void> _open(
  WidgetTester tester,
  Map<String, Object?> result, {
  Future<PaymentResult> Function(String)? check,
  VoidCallback? onCredited,
  Brightness brightness = Brightness.light,
}) async {
  tester.view.physicalSize = const Size(360, 740);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_app(
    Builder(
      builder: (context) => TextButton(
        onPressed: () => showPaymentStatusDialog(
          context,
          result: result,
          checkStatus: check,
          onCredited: onCredited,
        ),
        child: const Text('open'),
      ),
    ),
    brightness: brightness,
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

const _pending = {
  'success': false,
  'pendingVerification': true,
  'orderId': 'order_1',
  'paymentId': 'pay_1',
  'message': 'x',
};

void main() {
  group('result -> state', () {
    test('maps every payment screen result', () {
      expect(paymentStatusKindFor({'success': true}), PaymentStatusKind.success);
      expect(paymentStatusKindFor(_pending), PaymentStatusKind.pending);
      expect(
          paymentStatusKindFor(
              {'pendingVerification': true, 'underReview': true}),
          PaymentStatusKind.underReview);
      expect(paymentStatusKindFor({'cancelled': true}),
          PaymentStatusKind.cancelled);
      expect(paymentStatusKindFor({'success': false}),
          PaymentStatusKind.unsuccessful);
      expect(paymentStatusKindFor(null), PaymentStatusKind.unsuccessful);
    });
  });

  for (final brightness in Brightness.values) {
    group('dialogs (${brightness.name})', () {
      testWidgets('success shows the backend credited amount and Done',
          (tester) async {
        await _open(
          tester,
          {'success': true, 'creditedAmount': 98.5, 'orderId': 'order_1'},
          brightness: brightness,
        );
        expect(find.text('Wallet Recharge Successful'), findsOneWidget);
        expect(find.textContaining('₹98.50 has been credited'), findsOneWidget);
        expect(find.text('Done'), findsOneWidget);
        expect(find.text('Check Recharge Status'), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('success without a backend amount invents none',
          (tester) async {
        await _open(tester, {'success': true}, brightness: brightness);
        expect(find.textContaining('₹'), findsNothing);
        expect(find.textContaining('the amount has been credited'),
            findsOneWidget);
      });

      testWidgets('pending: message, reference, Check + Close',
          (tester) async {
        await _open(tester, _pending,
            check: (_) async => const PaymentResult(
                success: false, message: 'm', pendingVerification: true),
            brightness: brightness);
        expect(find.text('Payment Confirmation Pending'), findsOneWidget);
        expect(find.textContaining('please do not make another payment'),
            findsOneWidget);
        expect(find.text('Transaction reference: pay_1'), findsOneWidget);
        expect(find.text('Check Recharge Status'), findsOneWidget);
        expect(find.text('Close'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('under review: reference and Contact Support',
          (tester) async {
        await _open(
            tester, {..._pending, 'underReview': true},
            check: (_) async =>
                const PaymentResult(success: false, message: 'm'),
            brightness: brightness);
        expect(find.text('Payment Under Review'), findsOneWidget);
        expect(find.text('Contact Support'), findsOneWidget);
        expect(find.text('Transaction reference: pay_1'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('unsuccessful and cancelled offer Check + Close',
          (tester) async {
        await _open(tester, {'success': false, 'orderId': 'order_1'},
            check: (_) async =>
                const PaymentResult(success: false, message: 'm'),
            brightness: brightness);
        expect(find.text('Payment Unsuccessful'), findsOneWidget);
        expect(find.text('Check Recharge Status'), findsOneWidget);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();

        await _open(tester,
            {'success': false, 'cancelled': true, 'orderId': 'order_1'},
            check: (_) async =>
                const PaymentResult(success: false, message: 'm'),
            brightness: brightness);
        expect(find.text('Payment Cancelled'), findsOneWidget);
        expect(find.text('Check Recharge Status'), findsOneWidget);
      });
    });
  }

  testWidgets('Check Recharge Status turns pending into success', (t) async {
    var credited = 0;
    final checked = <String>[];
    await _open(
      t,
      _pending,
      check: (orderId) async {
        checked.add(orderId);
        return const PaymentResult(
          success: true,
          message: 'ok',
          creditedAmount: 99,
          gateway: PaymentGatewayType.razorpay,
        );
      },
      onCredited: () => credited++,
    );
    await t.tap(find.text('Check Recharge Status'));
    await t.pumpAndSettle();
    expect(checked, ['order_1'], reason: 'the original order only');
    expect(find.text('Wallet Recharge Successful'), findsOneWidget);
    expect(find.textContaining('₹99 has been credited'), findsOneWidget);
    expect(credited, 1);
  });

  testWidgets('Check that is still pending keeps the pending dialog',
      (t) async {
    await _open(t, _pending,
        check: (_) async => const PaymentResult(
            success: false, message: 'm', pendingVerification: true));
    await t.tap(find.text('Check Recharge Status'));
    await t.pumpAndSettle();
    expect(find.text('Payment Confirmation Pending'), findsOneWidget);
  });

  testWidgets('Close calls nothing (pending reference is kept)', (t) async {
    var checks = 0;
    await _open(t, _pending, check: (_) async {
      checks++;
      return const PaymentResult(success: false, message: 'm');
    });
    await t.tap(find.text('Close'));
    await t.pumpAndSettle();
    expect(find.byType(PaymentStatusDialog), findsNothing);
    expect(checks, 0);
  });

  testWidgets('primary action has keyboard / D-pad focus first', (t) async {
    await _open(t, _pending,
        check: (_) async => const PaymentResult(success: false, message: 'm'));
    final button = t.widget<FilledButton>(
        find.byKey(const ValueKey('payment-status-check')));
    expect(button.autofocus, isTrue);
  });

  group('wallet page pending section', () {
    testWidgets('lists items; check shows the result dialog', (t) async {
      final service = _FakeService([
        PendingRechargeView(
          orderId: 'order_9',
          paymentId: 'pay_9',
          amountRupees: 499,
          createdAt: DateTime.utc(2026, 12, 7, 9, 30),
          display: PendingRechargeDisplay.confirming,
        ),
        PendingRechargeView(
          orderId: 'order_8',
          amountRupees: 99,
          createdAt: DateTime.utc(2026, 12, 5, 9, 30),
          display: PendingRechargeDisplay.needsSupport,
        ),
      ]);
      var credited = 0;
      t.view.physicalSize = const Size(360, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(_app(SingleChildScrollView(
        child: PendingRechargeSection(
          service: service,
          currentUserId: () async => 7,
          onCredited: () => credited++,
        ),
      )));
      await t.pumpAndSettle();
      expect(find.text('Pending recharges'), findsOneWidget);
      expect(find.text('₹499'), findsOneWidget);
      expect(find.text('Transaction reference: pay_9'), findsOneWidget);
      expect(find.text('Transaction reference: order_8'), findsOneWidget);
      expect(find.textContaining('over 24 hours'), findsOneWidget);
      expect(find.text('Contact Support'), findsOneWidget);
      expect(t.takeException(), isNull);

      await t.tap(find.byKey(const ValueKey('pending-recharge-check-order_9')));
      await t.pumpAndSettle();
      expect(service.checked, ['order_9']);
      expect(find.text('Wallet Recharge Successful'), findsOneWidget);
      expect(credited, 1);
    });

    testWidgets('nothing pending: section is hidden', (t) async {
      await t.pumpWidget(_app(PendingRechargeSection(
        service: _FakeService(const []),
        currentUserId: () async => 7,
      )));
      await t.pumpAndSettle();
      expect(find.text('Pending recharges'), findsNothing);
    });
  });
}

class _FakeService extends RazorpayWalletVerificationService {
  _FakeService(this.items);

  final List<PendingRechargeView> items;
  final List<String> checked = [];

  @override
  Future<List<PendingRechargeView>> pendingFor(int userId) async => items;

  @override
  Future<PaymentResult> checkRechargeStatus(String orderId) async {
    checked.add(orderId);
    return PaymentResult(
      success: true,
      message: 'ok',
      orderId: orderId,
      creditedAmount: 499,
      gateway: PaymentGatewayType.razorpay,
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/payment/models/payment_gateway_type.dart';
import 'package:ott/app/core/payment/models/payment_result.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'package:ott/app/widgets/pending_recharge_section.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  Object? result, {
  Future<PaymentResult> Function(String)? check,
  VoidCallback? onCredited,
  Brightness brightness = Brightness.light,
  bool userInitiated = false,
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
          userInitiated: userInitiated,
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
  'localId': 'rcg_1',
  'message': 'x',
};

PaymentResult _stillPending() => const PaymentResult(
    success: false, message: 'm', pendingVerification: true);

void main() {
  setUp(() {
    PaymentDialogManager.instance.reset();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  group('result -> state', () {
    test('maps results; no result (screen left early) shows nothing', () {
      expect(
          paymentStatusKindFor({'success': true}), PaymentStatusKind.success);
      expect(paymentStatusKindFor(_pending), PaymentStatusKind.pending);
      expect(
          paymentStatusKindFor(
              {'pendingVerification': true, 'underReview': true}),
          PaymentStatusKind.underReview);
      expect(paymentStatusKindFor({'interrupted': true}),
          PaymentStatusKind.interrupted);
      expect(paymentStatusKindFor({'cancelled': true}),
          PaymentStatusKind.cancelled);
      expect(paymentStatusKindFor({'success': false}),
          PaymentStatusKind.unsuccessful);
      // Root cause of the stale "Payment Unsuccessful" pop-up: a null result
      // used to be mapped to unsuccessful.
      expect(paymentStatusKindFor(null), isNull);
      expect(paymentStatusKindFor({'notice': 'account_changed'}), isNull);
    });
  });

  testWidgets('leaving the payment screen early shows no dialog', (t) async {
    await _open(t, null);
    expect(find.byType(PaymentStatusDialog), findsNothing);
  });

  for (final brightness in Brightness.values) {
    group('dialogs (${brightness.name})', () {
      testWidgets('success: backend credited amount and OK', (tester) async {
        await _open(
          tester,
          {'success': true, 'creditedAmount': 98.5, 'orderId': 'order_1'},
          brightness: brightness,
        );
        expect(find.text('Wallet Recharge Successful'), findsOneWidget);
        expect(find.textContaining('₹98.50 has been successfully credited'),
            findsOneWidget);
        expect(find.text('OK'), findsOneWidget);
        expect(find.text('Check Payment Status'), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('success without a backend amount invents none',
          (tester) async {
        await _open(tester, {'success': true}, brightness: brightness);
        expect(find.textContaining('₹'), findsNothing);
        expect(find.textContaining('the amount has been successfully'),
            findsOneWidget);
      });

      testWidgets('pending: message, reference, Check Payment Status + Close',
          (tester) async {
        await _open(tester, _pending,
            check: (_) async => _stillPending(), brightness: brightness);
        expect(find.text('Payment Confirmation Pending'), findsOneWidget);
        expect(
            find.textContaining(
                'deducted from your account but is not reflected'),
            findsOneWidget);
        expect(find.textContaining('Thank you for your patience.'),
            findsOneWidget);
        expect(find.text('Transaction reference: pay_1'), findsOneWidget);
        expect(find.text('Check Payment Status'), findsOneWidget);
        expect(find.text('Close'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('interrupted: saved, Check + Close', (tester) async {
        await _open(
            tester,
            {
              'success': false,
              'interrupted': true,
              'localId': 'rcg_2',
              'orderId': 'order_2'
            },
            check: (_) async => _stillPending(),
            brightness: brightness);
        expect(find.text('Payment Interrupted'), findsOneWidget);
        expect(find.textContaining('Your transaction has been saved'),
            findsOneWidget);
        expect(find.text('Check Payment Status'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('under review: reference and Contact Support',
          (tester) async {
        await _open(tester, {..._pending, 'underReview': true},
            check: (_) async =>
                const PaymentResult(success: false, message: 'm'),
            brightness: brightness);
        expect(find.text('Payment Under Review'), findsOneWidget);
        expect(find.textContaining('We are reviewing your payment'),
            findsOneWidget);
        expect(find.text('Contact Support'), findsOneWidget);
        expect(find.text('Transaction reference: pay_1'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('unsuccessful: Check only with an order reference',
          (tester) async {
        await _open(tester, {'success': false, 'orderId': 'order_3'},
            check: (_) async =>
                const PaymentResult(success: false, message: 'm'),
            brightness: brightness);
        expect(find.text('Payment Unsuccessful'), findsOneWidget);
        expect(find.text('Check Payment Status'), findsOneWidget);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();

        await _open(tester, {'success': false},
            check: (_) async =>
                const PaymentResult(success: false, message: 'm'),
            brightness: brightness);
        expect(find.text('Payment Unsuccessful'), findsOneWidget);
        expect(find.text('Check Payment Status'), findsNothing);
      });

      testWidgets('cancelled: Close only', (tester) async {
        await _open(
            tester, {'success': false, 'cancelled': true, 'orderId': 'order_4'},
            check: (_) async =>
                const PaymentResult(success: false, message: 'm'),
            brightness: brightness);
        expect(find.text('Payment Cancelled'), findsOneWidget);
        expect(
            find.text('Your wallet recharge was cancelled.'), findsOneWidget);
        expect(find.text('Check Payment Status'), findsNothing);
        expect(find.text('Close'), findsOneWidget);
      });
    });
  }

  testWidgets('Check Payment Status checks the same transaction only',
      (t) async {
    var credited = 0;
    final checked = <String>[];
    await _open(
      t,
      _pending,
      check: (id) async {
        checked.add(id);
        return const PaymentResult(
          success: true,
          message: 'ok',
          creditedAmount: 99,
          gateway: PaymentGatewayType.razorpay,
        );
      },
      onCredited: () => credited++,
    );
    await t.tap(find.text('Check Payment Status'));
    await t.pumpAndSettle();
    expect(checked, ['rcg_1'], reason: 'the local attempt, not another');
    expect(find.text('Wallet Recharge Successful'), findsOneWidget);
    expect(find.textContaining('₹99 has been successfully credited'),
        findsOneWidget);
    expect(credited, 1);
  });

  testWidgets('still pending: dialog kept, Check paused for the cooldown',
      (t) async {
    var calls = 0;
    await _open(t, _pending, check: (_) async {
      calls++;
      return _stillPending();
    });
    await t.tap(find.text('Check Payment Status'));
    await t.pumpAndSettle();
    expect(find.text('Payment Confirmation Pending'), findsOneWidget);
    await t.tap(find.text('Check Payment Status'));
    await t.pump();
    expect(calls, 1, reason: 'cooldown blocks an immediate repeat');
    await t.pump(const Duration(seconds: 11));
    await t.tap(find.text('Check Payment Status'));
    await t.pumpAndSettle();
    expect(calls, 2);
  });

  testWidgets('timeout / no internet: saved, said so, state unchanged',
      (t) async {
    await _open(t, _pending,
        check: (_) async => const PaymentResult(
            success: false,
            pendingVerification: true,
            notice: 'timeout',
            message: 'm'));
    await t.tap(find.text('Check Payment Status'));
    await t.pumpAndSettle();
    expect(find.text('Payment Confirmation Pending'), findsOneWidget);
    expect(find.textContaining('unable to confirm your payment status'),
        findsOneWidget);
    await t.pump(const Duration(seconds: 11));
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

  testWidgets('the same transaction event is shown once', (t) async {
    await _open(t, _pending, check: (_) async => _stillPending());
    expect(find.byType(PaymentStatusDialog), findsOneWidget);
    await t.tap(find.text('Close'));
    await t.pumpAndSettle();
    // Duplicate callback / rebuild with the same result: no second dialog.
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.byType(PaymentStatusDialog), findsNothing);
    // A check the user asks for is always answered.
    await _open(t, _pending,
        check: (_) async => _stillPending(), userInitiated: true);
    expect(find.byType(PaymentStatusDialog), findsOneWidget);
  });

  testWidgets('primary action has keyboard / D-pad focus first', (t) async {
    await _open(t, _pending, check: (_) async => _stillPending());
    final button = t.widget<FilledButton>(
        find.byKey(const ValueKey('payment-status-check')));
    expect(button.autofocus, isTrue);
  });

  group('wallet history: local recharge attempts', () {
    PendingRazorpayVerification record(
      String localId, {
      String orderId = '',
      required PendingVerificationState state,
      String? lastOutcome,
      int amountPaise = 50000,
      String? walletHistoryId,
    }) =>
        PendingRazorpayVerification(
          localId: localId,
          orderId: orderId,
          amountPaise: amountPaise,
          userId: 7,
          plan: 0,
          createdAt: DateTime.utc(2026, 12, 7, 9, 30),
          state: state,
          lastOutcome: lastOutcome,
          walletHistoryId: walletHistoryId,
        );

    testWidgets(
        'statuses, references and actions; credited hidden once in '
        'backend history', (t) async {
      final service = _FakeService([
        record('rcg_a',
            orderId: 'order_a',
            state: PendingVerificationState.awaitingCallback,
            lastOutcome: paymentReceivedAwaitingCredit),
        record('rcg_b', state: PendingVerificationState.initiated),
        record('rcg_c',
            orderId: 'order_c', state: PendingVerificationState.failed),
        record('rcg_d',
            orderId: 'order_d',
            state: PendingVerificationState.credited,
            walletHistoryId: '901'),
        record('rcg_e',
            orderId: 'order_e',
            state: PendingVerificationState.needsReconciliation),
      ]);
      t.view.physicalSize = const Size(400, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(_app(SingleChildScrollView(
        child: PendingRechargeSection(
          service: service,
          currentUserId: () async => 7,
          backendHistoryIds: const {'901'},
          reconcileOnOpen: false,
        ),
      )));
      await t.pumpAndSettle();
      expect(find.text('₹500.00'), findsNWidgets(4));
      expect(find.text('Payment Confirmation Pending'), findsOneWidget);
      expect(find.text('Interrupted'), findsOneWidget);
      expect(find.text('Payment Unsuccessful'), findsOneWidget);
      expect(find.text('Under Review'), findsOneWidget);
      expect(find.text('Successful'), findsNothing,
          reason: 'credited and already in the backend history');
      expect(find.textContaining('No amount was charged'), findsOneWidget);
      expect(find.byKey(const ValueKey('pending-recharge-dismiss-rcg_b')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('pending-recharge-check-rcg_b')),
          findsNothing,
          reason: 'no order: never call recharge-status without one');
      expect(find.byKey(const ValueKey('pending-recharge-check-rcg_a')),
          findsOneWidget);
      expect(find.text('Contact Support'), findsOneWidget);
      expect(t.takeException(), isNull);

      await t.tap(find.byKey(const ValueKey('pending-recharge-check-rcg_a')));
      await t.pumpAndSettle();
      expect(service.checked, ['rcg_a']);
      expect(find.text('Wallet Recharge Successful'), findsOneWidget);
    });

    testWidgets('nothing local: section is hidden', (t) async {
      await t.pumpWidget(_app(PendingRechargeSection(
        service: _FakeService(const []),
        currentUserId: () async => 7,
        reconcileOnOpen: false,
      )));
      await t.pumpAndSettle();
      expect(
          find.byKey(const ValueKey('pending-recharge-section')), findsNothing);
    });
  });
}

class _FakeService extends RazorpayWalletVerificationService {
  _FakeService(this.records);

  final List<PendingRazorpayVerification> records;
  final List<String> checked = [];

  @override
  Future<List<RechargeHistoryItem>> historyFor(int userId) async => [
        for (final r in records)
          RechargeHistoryItem(
            record: r,
            status: uiStatusOf(r),
            busy: false,
            needsSupport: false,
          ),
      ];

  @override
  Future<PaymentResult> checkRechargeStatus(String id) async {
    checked.add(id);
    return PaymentResult(
      success: true,
      message: 'ok',
      localId: id,
      creditedAmount: 500,
      gateway: PaymentGatewayType.razorpay,
    );
  }
}

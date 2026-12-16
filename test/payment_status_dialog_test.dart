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
      // Create-order failures before checkout are never "interrupted".
      expect(
          paymentStatusKindFor(
              {'success': false, 'notice': 'offline_before_payment'}),
          PaymentStatusKind.noInternet);
      expect(
          paymentStatusKindFor(
              {'success': false, 'notice': 'service_unavailable'}),
          PaymentStatusKind.serviceUnavailable);
      expect(paymentStatusKindFor({'success': false, 'notice': 'not_started'}),
          PaymentStatusKind.notStarted);
      // Status-check notices keep their existing meaning.
      expect(paymentStatusKindFor({..._pending, 'notice': 'timeout'}),
          PaymentStatusKind.pending);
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
        expect(find.text('Payment Processing'), findsOneWidget);
        expect(
            find.textContaining(
                'If the amount has been deducted from your bank account'),
            findsOneWidget);
        expect(find.textContaining('We aim to resolve your payment within 24'),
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

      testWidgets('offline before payment: Internet Connection Unavailable',
          (tester) async {
        await _open(
            tester,
            {
              'success': false,
              'notice': 'offline_before_payment',
              'localId': 'rcg_3'
            },
            check: (_) async => _stillPending(),
            brightness: brightness);
        expect(find.text('Internet Connection Unavailable'), findsOneWidget);
        expect(find.textContaining('Please reconnect to the internet'),
            findsOneWidget);
        expect(find.text('Payment Interrupted'), findsNothing);
        expect(find.text('Check Payment Status'), findsNothing);
        expect(find.text('Close'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('server error / timeout: Payment Service Unavailable',
          (tester) async {
        await _open(
            tester,
            {
              'success': false,
              'notice': 'service_unavailable',
              'errorCode': 502,
              'localId': 'rcg_4'
            },
            check: (_) async => _stillPending(),
            brightness: brightness);
        expect(find.text('Payment Service Temporarily Unavailable'),
            findsOneWidget);
        expect(find.textContaining('unable to connect to our payment service'),
            findsOneWidget);
        expect(find.textContaining('internet'), findsNothing,
            reason: 'a server error is not a connectivity problem');
        expect(find.text('Check Payment Status'), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('rejected request: Recharge Not Started with the reason',
          (tester) async {
        await _open(
            tester,
            {
              'success': false,
              'notice': 'not_started',
              'message': 'Wallet recharge could not start because your '
                  'session has expired.',
              'localId': 'rcg_5'
            },
            check: (_) async => _stillPending(),
            brightness: brightness);
        expect(find.text('Recharge Not Started'), findsOneWidget);
        expect(find.textContaining('session has expired'), findsOneWidget);
        expect(find.text('Payment Interrupted'), findsNothing);
        expect(find.text('Check Payment Status'), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('interrupted without an order: Check ends the loop',
          (tester) async {
        var checks = 0;
        await _open(
            tester,
            {'success': false, 'interrupted': true, 'localId': 'rcg_6'},
            check: (_) async {
              checks++;
              return const PaymentResult(
                  success: false, notice: 'not_started', message: 'm');
            },
            brightness: brightness);
        expect(find.text('Payment Interrupted'), findsOneWidget);
        await tester.tap(find.text('Check Payment Status'));
        await tester.pumpAndSettle();
        expect(checks, 1);
        expect(find.text('Recharge Not Started'), findsOneWidget);
        expect(find.text('Payment Interrupted'), findsNothing);
        expect(find.text('Check Payment Status'), findsNothing);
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
            find.text('Your payment was cancelled before completion. You can '
                'recharge your wallet again whenever you are ready.'),
            findsOneWidget);
        expect(find.text('Check Payment Status'), findsNothing);
        expect(find.text('Close'), findsOneWidget);
        expect(find.byIcon(Icons.cancel_outlined), findsOneWidget);
      });

      testWidgets('cancelled: Recharge Wallet starts a new recharge',
          (tester) async {
        var recharges = 0;
        await tester.pumpWidget(_app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showPaymentStatusDialog(
                context,
                result: const {
                  'success': false,
                  'cancelled': true,
                  'orderId': 'order_5'
                },
                onRechargeWallet: () => recharges++,
              ),
              child: const Text('open'),
            ),
          ),
          brightness: brightness,
        ));
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Recharge Wallet'));
        await tester.pumpAndSettle();
        expect(recharges, 1);
        expect(find.byType(PaymentStatusDialog), findsNothing);
      });

      testWidgets('processing: clock icon, never a failure icon',
          (tester) async {
        await _open(tester, _pending,
            check: (_) async => _stillPending(), brightness: brightness);
        expect(find.text('Payment Processing'), findsOneWidget);
        expect(find.textContaining('track your payment status in Pending '
            'Transactions'), findsOneWidget);
        expect(find.byIcon(Icons.schedule_rounded), findsOneWidget);
        expect(find.byIcon(Icons.error_outline_rounded), findsNothing);
        expect(find.byIcon(Icons.cancel_outlined), findsNothing);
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
    expect(find.text('Payment Processing'), findsOneWidget);
    expect(
        find.text('Your payment is still being processed. We will continue '
            'checking its status automatically.'),
        findsOneWidget);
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
    expect(find.text('Payment Processing'), findsOneWidget);
    expect(find.textContaining('could not check your payment status'),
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

    Future<void> pumpSection(WidgetTester t, _FakeService service,
        {Brightness brightness = Brightness.light}) async {
      t.view.physicalSize = const Size(360, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(_app(
        SingleChildScrollView(
          child: PendingRechargeSection(
            service: service,
            currentUserId: () async => 7,
            reconcileOnOpen: false,
          ),
        ),
        brightness: brightness,
      ));
      await t.pumpAndSettle();
    }

    final all = [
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
      record('rcg_f',
          orderId: 'order_f',
          state: PendingVerificationState.awaitingCallback,
          lastOutcome: checkoutClosedOutcome),
      record('rcg_g',
          orderId: 'order_g', state: PendingVerificationState.cancelled),
    ];

    for (final brightness in Brightness.values) {
      testWidgets('Active Payments vs Previous Attempts ($brightness)',
          (t) async {
        final service = _FakeService(all);
        await pumpSection(t, service, brightness: brightness);
        expect(find.text('Active Payments'), findsOneWidget);
        expect(find.text('Previous Attempts'), findsOneWidget);
        // Processing (money taken) and Processing (closed Checkout).
        expect(find.text('Processing'), findsNWidgets(2));
        expect(find.text('Interrupted'), findsOneWidget);
        expect(find.text('Under Review'), findsOneWidget);
        expect(find.text('Failed'), findsOneWidget);
        expect(find.text('Cancelled'), findsOneWidget);
        expect(find.text('Successful'), findsNothing,
            reason: 'credits belong to Completed Transactions');
        expect(find.text('Payment Confirmation Pending'), findsNothing);
        expect(find.text('Payment Unsuccessful'), findsNothing);
        // Active cards come before the Previous Attempts heading.
        final previousTop =
            t.getTopLeft(find.byKey(const ValueKey('pending-recharge-previous'))).dy;
        for (final id in ['rcg_a', 'rcg_b', 'rcg_e', 'rcg_f']) {
          expect(
              t.getTopLeft(find.byKey(ValueKey('pending-recharge-$id'))).dy,
              lessThan(previousTop));
        }
        for (final id in ['rcg_c', 'rcg_g']) {
          expect(
              t.getTopLeft(find.byKey(ValueKey('pending-recharge-$id'))).dy,
              greaterThan(previousTop));
          expect(find.byKey(ValueKey('pending-recharge-check-$id')),
              findsNothing,
              reason: 'terminal attempts: no active check');
        }
        expect(find.textContaining('Payment gateway: Razorpay'),
            findsNWidgets(6));
        expect(find.text('Razorpay order: order_a'), findsOneWidget);
        expect(find.text('Transaction reference: rcg_b'), findsOneWidget);
        expect(find.byKey(const ValueKey('pending-recharge-check-rcg_b')),
            findsNothing,
            reason: 'no order: never call recharge-status without one');
        expect(find.byKey(const ValueKey('pending-recharge-dismiss-rcg_b')),
            findsOneWidget);
        expect(find.text('Contact Support'), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('Check Payment Status checks only the selected attempt',
        (t) async {
      final service = _FakeService(all);
      await pumpSection(t, service);
      await t.tap(find.byKey(const ValueKey('pending-recharge-check-rcg_f')));
      await t.pumpAndSettle();
      expect(service.checked, ['rcg_f']);
      expect(find.text('Wallet Recharge Successful'), findsOneWidget);
    });

    testWidgets('no active payments: "No Pending Payments", previous kept',
        (t) async {
      await pumpSection(
          t,
          _FakeService([
            record('rcg_g',
                orderId: 'order_g', state: PendingVerificationState.cancelled),
          ]));
      expect(find.text('No Payments In Progress'), findsOneWidget);
      expect(find.text('Previous Attempts'), findsOneWidget);
      expect(find.text('Cancelled'), findsOneWidget);
    });

    testWidgets('nothing local: empty state, no Previous Attempts', (t) async {
      await pumpSection(t, _FakeService(const []));
      expect(find.text('No Payments In Progress'), findsOneWidget);
      expect(find.text('Previous Attempts'), findsNothing);
    });

    test('controller: active count and confirmed credits not in history',
        () async {
      final c = PendingRechargeController(
        service: _FakeService(all),
        currentUserId: () async => 7,
      );
      await c.reload();
      expect(c.activeCount, 4, reason: 'Cancelled/Failed are not counted');
      expect(
          c.confirmedNotInHistory(
              backendHistoryIds: const {'901'}, historyLoaded: true),
          isEmpty);
      expect(
          c
              .confirmedNotInHistory(
                  backendHistoryIds: const {}, historyLoaded: false)
              .map((i) => i.localId),
          ['rcg_d'],
          reason: 'confirmed credit stays visible while history is missing');
      c.dispose();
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

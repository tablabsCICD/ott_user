import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_payment_service.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:ott/app/core/services/PaymentService.dart';
import 'package:ott/app/flavor/app_flavor.dart';
import 'package:ott/app/pages/wallet%20page/PaymentPage.dart';
import 'package:ott/app/route/tv_dialog_focus_observer.dart';
import 'package:ott/app/widgets/ott_tv_app_shell.dart';
import 'package:ott/app/widgets/payment_status_dialog.dart';
import 'package:ott/app/widgets/pending_recharge_section.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Jio STB / Android TV: the wallet recharge status dialogs and the pending
/// recharges section must work with the remote only (D-pad, Select, Back).
void main() {
  late FlavorConfig previousFlavor;

  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    previousFlavor = FlavorConfig.current;
    FlavorConfig.current = const FlavorConfig.forFlavor(FilmytellFlavor.jio);
  });

  tearDown(() => FlavorConfig.current = previousFlavor);

  /// Same app-level remote shell, focus theme and dialog focus observer as
  /// the Jio build. The surface is larger than the 960x540 device canvas
  /// only because the test font (Ahem) is much wider than the real fonts.
  Future<BuildContext> pumpTvApp(WidgetTester tester, {Widget? body}) async {
    await tester.binding.setSurfaceSize(const Size(1600, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      navigatorObservers: [TvDialogFocusObserver()],
      builder: (context, child) => Theme(
        data: tvFocusTheme(Theme.of(context)),
        child: OttTvAppShell(child: child!),
      ),
      home: Builder(builder: (c) {
        ctx = c;
        return Scaffold(body: body ?? const SizedBox());
      }),
    ));
    await tester.pump();
    return ctx;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(TvDialogFocusObserver.settleDelay);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
  }

  /// Whether the remote's focus is on the button with [key].
  bool focused(WidgetTester tester, Key key) {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    if (context.widget.key == key) return true;
    var found = false;
    context.visitAncestorElements((element) {
      if (element.widget.key == key) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  Future<void> remoteBack(WidgetTester tester) async {
    // Android delivers the remote's Back to Flutter as a route pop.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  const pending = {
    'success': false,
    'pendingVerification': true,
    'orderId': 'order_tv_1',
    'paymentId': 'pay_tv_1',
    'message': 'x',
  };

  const checkKey = ValueKey('payment-status-check');
  const closeKey = ValueKey('payment-status-close');
  const doneKey = ValueKey('payment-status-done');
  const supportKey = ValueKey('payment-status-support');

  testWidgets(
      'pending: Check autofocused, D-pad reaches Close, Select checks, '
      'Back is ignored while checking and focus moves to Done', (tester) async {
    final ctx = await pumpTvApp(tester);
    final check = Completer<PaymentResult>();
    unawaited(showPaymentStatusDialog(
      ctx,
      result: pending,
      checkStatus: (_) => check.future,
    ));
    await settle(tester);

    expect(find.text('Payment Confirmation Pending'), findsOneWidget);
    expect(focused(tester, checkKey), isTrue);
    // TV: the reference is plain text (SelectableText would take focus).
    expect(find.byType(SelectableText), findsNothing);
    expect(
        find.byKey(const ValueKey('payment-status-reference')), findsOneWidget);
    // Landscape-width panel on the TV canvas.
    expect(tester.getSize(find.byType(AlertDialog)).width,
        greaterThanOrEqualTo(460));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(focused(tester, closeKey), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(focused(tester, checkKey), isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(find.text('Checking recharge status…'), findsOneWidget);
    // The focused button stays enabled (and focused) while checking.
    expect(focused(tester, checkKey), isTrue);

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(PaymentStatusDialog), findsOneWidget,
        reason: 'Back must not close the dialog while a check runs');

    // A second Select while checking does nothing (no second request).
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();

    check.complete(const PaymentResult(
      success: true,
      message: 'ok',
      orderId: 'order_tv_1',
      creditedAmount: 250,
    ));
    await tester.pumpAndSettle();
    expect(find.text('Wallet Recharge Successful'), findsOneWidget);
    expect(find.textContaining('₹250'), findsOneWidget);
    expect(focused(tester, doneKey), isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(PaymentStatusDialog), findsNothing);
  });

  testWidgets('Back closes the dialog when no check is running',
      (tester) async {
    final ctx = await pumpTvApp(tester);
    unawaited(showPaymentStatusDialog(
      ctx,
      result: pending,
      checkStatus: (_) async =>
          const PaymentResult(success: false, message: 'm'),
    ));
    await settle(tester);
    expect(find.byType(PaymentStatusDialog), findsOneWidget);
    await remoteBack(tester);
    expect(find.byType(PaymentStatusDialog), findsNothing);
  });

  testWidgets('under review: every button is reachable with the D-pad',
      (tester) async {
    final ctx = await pumpTvApp(tester);
    unawaited(showPaymentStatusDialog(
      ctx,
      result: {...pending, 'underReview': true},
      checkStatus: (_) async =>
          const PaymentResult(success: false, message: 'm'),
    ));
    await settle(tester);
    expect(find.text('Payment Under Review'), findsOneWidget);
    expect(focused(tester, checkKey), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(focused(tester, closeKey), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(focused(tester, supportKey), isTrue);
  });

  testWidgets('no order to check: Close is the focused action', (tester) async {
    final ctx = await pumpTvApp(tester);
    unawaited(showPaymentStatusDialog(
      ctx,
      result: const {'success': false, 'cancelled': true, 'message': 'x'},
    ));
    await settle(tester);
    expect(find.text('Payment Cancelled'), findsOneWidget);
    expect(find.byKey(checkKey), findsNothing);
    expect(focused(tester, closeKey), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(PaymentStatusDialog), findsNothing);
  });

  testWidgets('pending recharges section: compact, remote-operable',
      (tester) async {
    final service = _FakeService([
      PendingRechargeView(
        orderId: 'order_tv_9',
        paymentId: 'pay_tv_9',
        amountRupees: 499,
        createdAt: DateTime.utc(2026, 12, 7, 9, 30),
        display: PendingRechargeDisplay.confirming,
      ),
    ]);
    var credited = 0;
    await pumpTvApp(
      tester,
      body: Center(
        child: SizedBox(
          width: 300,
          child: SingleChildScrollView(
            child: PendingRechargeSection(
              service: service,
              currentUserId: () async => 7,
              onCredited: () => credited++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Pending recharges'), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);

    const sectionCheck = ValueKey('pending-recharge-check-order_tv_9');
    // The remote reaches the section's button with the D-pad.
    if (!focused(tester, sectionCheck)) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(focused(tester, sectionCheck), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await settle(tester);
    expect(service.checked, ['order_tv_9']);
    expect(credited, 1);
    expect(find.text('Wallet Recharge Successful'), findsOneWidget);
    expect(focused(tester, doneKey), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(PaymentStatusDialog), findsNothing);
  });

  testWidgets(
      'PaymentPage (TV): Open Checkout is focused; Back is blocked while the '
      'payment is being confirmed', (tester) async {
    SharedPreferences.setMockInitialValues({
      'loggedUser': jsonEncode({'id': 77}),
    });
    RazorpayWalletVerificationService.debugPlatformOverride = false;
    addTearDown(
        () => RazorpayWalletVerificationService.debugPlatformOverride = null);
    final razorpay = _ConfirmingRazorpay();
    Object? popped = 'not popped';
    final ctx = await pumpTvApp(tester);
    unawaited(Navigator.of(ctx)
        .push(MaterialPageRoute<Object?>(
          builder: (_) => PaymentPage(
            amount: 100,
            paymentService: PaymentService(razorpayService: razorpay),
          ),
        ))
        .then((value) => popped = value));
    await settle(tester);

    expect(find.text('Open Checkout'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(razorpay.calls, ['createOrder:77', 'openCheckout:order_77']);
    expect(
        find.byKey(const ValueKey('payment-confirming-title')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(PaymentPage), findsOneWidget,
        reason: 'Back must not leave while the payment is confirmed');

    razorpay.result.complete(const PaymentResult(
      success: false,
      pendingVerification: true,
      message: 'pending',
      orderId: 'order_77',
    ));
    await tester.pumpAndSettle();
    expect(find.byType(PaymentPage), findsNothing);
    expect(popped, isA<Map>());
    expect((popped as Map)['pendingVerification'], isTrue);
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

/// Reports "Razorpay success, confirming" and then waits for the test.
class _ConfirmingRazorpay extends RazorpayPaymentService {
  final List<String> calls = [];
  final Completer<PaymentResult> result = Completer<PaymentResult>();

  @override
  Future<PaymentOrder> createOrder({
    required double amount,
    required int userId,
  }) async {
    calls.add('createOrder:$userId');
    return PaymentOrder(
      orderId: 'order_$userId',
      amount: (amount * 100).round(),
      currency: 'INR',
      receipt: 'rcpt',
    );
  }

  @override
  Future<PaymentResult> openCheckout({
    required PaymentOrder order,
    required double amount,
    String description = 'Add Money to Wallet',
    int plan = 0,
    VoidCallback? onConfirming,
  }) {
    calls.add('openCheckout:${order.orderId}');
    onConfirming?.call();
    return result.future;
  }

  @override
  void dispose() {}
}

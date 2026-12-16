import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_payment_service.dart';
import 'package:ott/app/core/services/PaymentService.dart';
import 'package:ott/app/pages/wallet%20page/PaymentPage.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Records calls instead of contacting the backend or opening Checkout.
class _RecordingRazorpay extends RazorpayPaymentService {
  final List<String> calls = [];

  @override
  Future<PaymentOrder> createOrder({
    required double amount,
    required int userId,
    String? idempotencyKey,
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
    String? localId,
  }) async {
    calls.add('openCheckout:${order.orderId}');
    return PaymentResult(
      success: true,
      message: 'ok',
      orderId: order.orderId,
      gateway: PaymentGatewayType.razorpay,
    );
  }

  @override
  void dispose() {}
}

/// The user profiles from the brief. Location and mobile number are the only
/// country-like data the app stores (there is no country-code field).
final Map<String, Map<String, Object?>> _users = {
  'Indian user with a valid address': {
    'id': 101,
    'mobileNumber': '9876543210',
    'location': {'country': 'India', 'state': 'Maharashtra', 'city': 'Pune'},
  },
  'Indian user without an address': {
    'id': 102,
    'mobileNumber': '9876543211',
  },
  'International user with a valid address': {
    'id': 103,
    'mobileNumber': '4155550134',
    'location': {
      'country': 'United States',
      'state': 'California',
      'city': 'San Francisco',
    },
  },
  'International user without an address': {
    'id': 104,
    'mobileNumber': '447700900123',
  },
  'User with a null country': {
    'id': 105,
    'mobileNumber': '9876543215',
    'location': {'country': null, 'city': 'Pune'},
  },
  'User with an empty country': {
    'id': 106,
    'mobileNumber': '9876543216',
    'location': {'country': '', 'state': '', 'city': ''},
  },
  'User with an invalid country': {
    'id': 107,
    'mobileNumber': '+999-000',
    'location': {'country': 'ZZ-not-a-country'},
  },
  // The payment flow never requests location; a user who denied permission
  // simply has no saved location.
  'User with location permission disabled': {
    'id': 108,
    'mobileNumber': '9876543218',
    'location': null,
  },
  'Newly registered user (only an ID, nothing else)': {
    'id': 109,
  },
};

Future<Object?> _runPayment(
  WidgetTester tester,
  Map<String, Object?> user,
  _RecordingRazorpay razorpay,
) async {
  SharedPreferences.setMockInitialValues({'loggedUser': jsonEncode(user)});
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  Object? result;
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              result = await Navigator.of(context).push<Object?>(
                MaterialPageRoute<Object?>(
                  builder: (_) => PaymentPage(
                    amount: 99,
                    paymentService: PaymentService(razorpayService: razorpay),
                  ),
                ),
              );
            },
            child: const Text('Add money'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Add money'));
  // PaymentPage shows a spinning progress indicator, so pumpAndSettle never
  // settles: advance frames until the page returns its result.
  for (var i = 0; i < 60 && result == null; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return result;
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  // One widget test for all profiles: RazorpayWalletVerificationService is an
  // app-wide singleton whose store keeps futures from the test zone that
  // created it, so it cannot be shared across separate widget tests.
  testWidgets(
    'every user goes to Razorpay on Android (all country/address profiles)',
    (tester) async {
      final failures = <String>[];
      for (final entry in _users.entries) {
        final razorpay = _RecordingRazorpay();
        final result = await _runPayment(tester, entry.value, razorpay);
        final id = entry.value['id'];
        final ok = razorpay.calls.join(',') ==
                'createOrder:$id,openCheckout:order_$id' &&
            result is Map &&
            result['success'] == true &&
            result['gateway'] == 'razorpay' &&
            tester.takeException() == null;
        // ignore: avoid_print
        print('${ok ? 'PASS' : 'FAIL'}  ${entry.key}  '
            'calls=${razorpay.calls} gateway=${result is Map ? result['gateway'] : null}');
        if (!ok) {
          failures.add('${entry.key}: calls=${razorpay.calls} result=$result');
        }
        await tester.pumpWidget(const SizedBox());
      }
      expect(failures, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  test('Razorpay is the only gateway type', () {
    expect(PaymentGatewayType.values, [PaymentGatewayType.razorpay]);
  });

  test('payment code has no country, location or Stripe routing', () {
    final files = [
      'lib/app/core/services/PaymentService.dart',
      'lib/app/pages/wallet page/PaymentPage.dart',
      ...Directory('lib/app/core/payment')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .map((f) => f.path),
    ];
    final forbidden = RegExp(
      r'stripe|\.location\b|\bcountry|isIndia|countryCode|dialCode|'
      r'geolocat|placemark|Platform\.localeName|\.locale\b',
      caseSensitive: false,
    );
    for (final path in files) {
      final lines = File(path).readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final code = lines[i].split('//').first; // ignore comments
        expect(
          forbidden.hasMatch(code),
          isFalse,
          reason: '$path:${i + 1}: ${lines[i].trim()}',
        );
      }
    }
  });
}

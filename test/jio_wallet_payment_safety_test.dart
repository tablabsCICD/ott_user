import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/payment/razorpay/razorpay_wallet_verification.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Jio STB branch: the production payment-safety rules ported from the
/// mobile app, checked against this branch's sources.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('removed legacy payment paths', () {
    test('Stripe and the country gateway selector are gone', () {
      expect(Directory('lib/app/core/payment/stripe').existsSync(), isFalse);
      expect(Directory('lib/app/core/payment/selector').existsSync(), isFalse);
      expect(File('test/payment_gateway_selector_test.dart').existsSync(),
          isFalse);
      for (final file in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart') || f.path.endsWith('.arb'))) {
        final text = file.readAsStringSync();
        expect(RegExp('stripe', caseSensitive: false).hasMatch(text), isFalse,
            reason: file.path);
        expect(text.contains('PaymentGatewaySelector'), isFalse,
            reason: file.path);
      }
    });

    test('no client-side wallet credit remains', () {
      final provider =
          File('lib/app/provider/wallet_provider.dart').readAsStringSync();
      expect(provider.contains('addBalance('), isFalse);
      expect(provider.contains('_addBalanceAfterVerifiedPayment'), isFalse);
      expect(provider.contains('clientCreditFallbackDisabled'), isFalse);
      expect(provider.contains('expectedAmount'), isFalse);
      final constants =
          File('lib/app/core/constant/api_constant.dart').readAsStringSync();
      expect(constants.contains('addMoneyToWallet'), isFalse);
      expect(constants.contains('add-amount'), isFalse);
    });

    test('wallet orders are created with the auth token only', () {
      final service =
          File('lib/app/core/payment/razorpay/razorpay_payment_service.dart')
              .readAsStringSync();
      expect(service.contains('postApiWithoutAuthToken'), isFalse);
      expect(service.contains('paiseAmount'), isFalse);
    });
  });

  test('create-order URL: rupees, WALLET_RECHARGE, Android, customer ID', () {
    final uri = Uri.parse(
        ApiConstant.createWalletOrder(250, 42, operatingSystem: 'Android'));
    expect(uri.path, endsWith('/api/razorpay/create-order'));
    expect(uri.queryParameters, {
      'amount': '250',
      'purpose': 'WALLET_RECHARGE',
      'customerId': '42',
      'operatingSystem': 'Android',
    });
    expect(
        Uri.parse(ApiConstant.walletRechargeStatus('order_A&B'))
            .queryParameters,
        {'orderId': 'order_A&B'});
  });

  test('the TV wallet layout shows pending recharges', () {
    final page =
        File('lib/app/pages/wallet page/WalletPage.dart').readAsStringSync();
    final tvPanel = page.substring(
      page.indexOf('Widget _buildTvBalancePanel('),
      page.indexOf('Widget _tvMetricRow('),
    );
    expect(tvPanel.contains('PendingRechargeSection('), isTrue);
    // And the mobile layout.
    expect(
        page.substring(0, page.indexOf('void _showBuyDialog(')).contains(
              'PendingRechargeSection(',
            ),
        isTrue);
  });

  group('recovery triggers', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      RazorpayWalletVerificationService.debugPlatformOverride = true;
    });
    tearDown(
        () => RazorpayWalletVerificationService.debugPlatformOverride = null);

    test('startRecovery also listens for connectivity being restored',
        () async {
      final service = RazorpayWalletVerificationService(
        transport: (_) async => http.Response(jsonEncode({}), 500),
        statusTransport: (_) async => http.Response('', 404),
        reconcileTransport: (_) async => http.Response('', 404),
        currentUserId: () async => null,
        hasAuthToken: () async => false,
        diagnosticHeaders: () async => const {},
      );
      expect(service.isListeningForConnectivity, isFalse);
      service.startRecovery();
      expect(service.isListeningForConnectivity, isTrue);
    });
  });
}

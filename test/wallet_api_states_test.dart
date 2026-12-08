import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/services/WalletService.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/app/widgets/wallet_balance_state.dart';
import 'package:ott/data/models/response/getWalletAmount.dart';
import 'package:ott/data/models/response/walletHistory.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:ott/l10n/app_localizations_en.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Answers balance/history with queued results (values or errors to throw).
class _FakeWallet extends WalletService {
  final List<Object> balances = [];
  final List<Object> histories = [];
  int balanceCalls = 0;

  @override
  Future<GetWalletAmountResponse> getBalance() async {
    balanceCalls++;
    final next = balances.removeAt(0);
    if (next is GetWalletAmountResponse) return next;
    throw next;
  }

  @override
  Future<WalletHistory> getTransactionHistory() async {
    final next = histories.removeAt(0);
    if (next is WalletHistory) return next;
    throw next;
  }
}

GetWalletAmountResponse _balance(double value) => GetWalletAmountResponse(
    success: true, message: 'ok', data: Wallet(balance: value));

WalletHistory _history(int count) => WalletHistory(
    success: true,
    message: 'ok',
    data: [for (var i = 0; i < count; i++) Transactions(id: i, amount: 10)]);

/// Records the URLs; answers with [response].
class _FakeHelper extends ApiHelper {
  _FakeHelper(this.response);
  final http.Response response;

  @override
  Future<dynamic> getApi(String url) async => response;

  @override
  Future<Map<String, String>> headersForDiagnostics() async => const {};
}

void main() {
  final lang = AppLocalizationsEn();

  group('WalletProvider balance', () {
    test('initially unknown: not loaded, no error (UI shows a loader)', () {
      final p = WalletProvider(walletService: _FakeWallet());
      expect(p.balanceLoaded, isFalse);
      expect(p.balanceError, isNull);
      expect(p.historyLoaded, isFalse);
      expect(p.historyError, isNull);
    });

    test('a failure never turns a known balance into 0', () async {
      final fake = _FakeWallet()
        ..balances.addAll([
          _balance(250),
          const ApiException(ApiFailure(
              kind: ApiErrorKind.serviceUnavailable, statusCode: 503)),
        ]);
      final p = WalletProvider(walletService: fake);
      expect((await p.getBalance())['success'], isTrue);
      expect(p.walletBalance, 250);

      final r = await p.getBalance();
      expect(r['success'], isFalse);
      expect(r['message'], lang.apiErrServiceUnavailable);
      expect(p.walletBalance, 250, reason: 'previous balance kept');
      expect(p.balanceLoaded, isTrue);
      expect(p.balanceError?.kind, ApiErrorKind.serviceUnavailable);
    });

    test('first load failure: error set, balance stays unknown', () async {
      final fake = _FakeWallet()..balances.add(TimeoutException('slow'));
      final p = WalletProvider(walletService: fake);
      final r = await p.getBalance();
      expect(r['message'], lang.apiErrTimeout);
      expect(p.balanceLoaded, isFalse);
      expect(p.balanceError?.kind, ApiErrorKind.timeout);
    });

    test('HTTP 200 success:false shows the backend message', () async {
      final fake = _FakeWallet()
        ..balances.add(GetWalletAmountResponse(
            success: false, message: 'Wallet is temporarily locked'));
      final p = WalletProvider(walletService: fake);
      final r = await p.getBalance();
      expect(r['message'], 'Wallet is temporarily locked');
      expect(p.balanceLoaded, isFalse);
    });

    test('success with a missing balance is invalid, not ₹0', () async {
      final fake = _FakeWallet()
        ..balances.add(GetWalletAmountResponse(success: true, data: Wallet()));
      final p = WalletProvider(walletService: fake);
      final r = await p.getBalance();
      expect(r['success'], isFalse);
      expect(r['message'], lang.apiErrInvalidResponse);
      expect(p.balanceLoaded, isFalse);
    });

    test('retryBalance repeats only the balance request', () async {
      final fake = _FakeWallet()
        ..balances.addAll([TimeoutException('t'), _balance(40)]);
      final p = WalletProvider(walletService: fake);
      await p.getBalance();
      expect(p.balanceError, isNotNull);
      await p.retryBalance();
      expect(fake.balanceCalls, 2);
      expect(p.balanceError, isNull);
      expect(p.walletBalance, 40);
    });
  });

  group('WalletProvider history', () {
    test('a failed refresh keeps the loaded transactions', () async {
      final fake = _FakeWallet()
        ..histories.addAll([
          _history(3),
          WalletHistory(success: false, message: 'History unavailable'),
          const ApiException(ApiFailure(kind: ApiErrorKind.badGateway)),
        ]);
      final p = WalletProvider(walletService: fake);
      await p.getTransactionHistory();
      expect(p.filteredTransactionHistory, hasLength(3));
      expect(p.historyLoaded, isTrue);

      final r = await p.getTransactionHistory();
      expect(r['message'], 'History unavailable');
      expect(p.filteredTransactionHistory, hasLength(3));

      await p.getTransactionHistory();
      expect(p.historyError?.kind, ApiErrorKind.badGateway);
      expect(p.transactionHistory, hasLength(3));
    });

    test('a genuinely empty list is loaded (empty state allowed)', () async {
      final fake = _FakeWallet()..histories.add(_history(0));
      final p = WalletProvider(walletService: fake);
      await p.getTransactionHistory();
      expect(p.historyLoaded, isTrue);
      expect(p.historyError, isNull);
      expect(p.filteredTransactionHistory, isEmpty);
    });
  });

  group('WalletService HTTP errors', () {
    setUp(() => SharedPreferences.setMockInitialValues({
          'loggedUser': jsonEncode({'id': 7}),
        }));

    test('HTML 502 becomes a classified ApiException', () async {
      final service = WalletService(
          apiHelper: _FakeHelper(http.Response('<html>502</html>', 502)));
      await expectLater(
        service.getBalance(),
        throwsA(isA<ApiException>().having(
            (e) => e.failure.kind, 'kind', ApiErrorKind.badGateway)),
      );
    });

    test('backend message on 400 is kept', () async {
      final service = WalletService(
          apiHelper: _FakeHelper(http.Response(
              jsonEncode({'success': false, 'message': 'Invalid user'}),
              400)));
      await expectLater(
        service.getTransactionHistory(),
        throwsA(isA<ApiException>().having((e) => e.failure.message(lang),
            'message', 'Invalid user')),
      );
    });

    test('invalid JSON on 200 is an invalid response, not a crash', () async {
      final service = WalletService(
          apiHelper: _FakeHelper(http.Response('not json', 200)));
      await expectLater(
        service.getBalance(),
        throwsA(isA<ApiException>().having(
            (e) => e.failure.kind, 'kind', ApiErrorKind.invalidResponse)),
      );
    });

    test('refresh snapshot never reports a missing balance as 0', () async {
      final service = WalletService(
          apiHelper: _FakeHelper(http.Response(
              jsonEncode({'success': true, 'data': {}}), 200)));
      final r = await service.refreshWalletSnapshot();
      expect(r['success'], isFalse);
    });
  });

  for (final brightness in Brightness.values) {
    testWidgets('balance widgets: loader, error + retry, value ($brightness)',
        (tester) async {
      final fake = _FakeWallet()
        ..balances.addAll([
          const ApiException(ApiFailure(kind: ApiErrorKind.serverError)),
          _balance(99.5),
        ]);
      final provider = WalletProvider(walletService: fake);
      await tester.pumpWidget(ChangeNotifierProvider.value(
        value: provider,
        child: MaterialApp(
          theme: ThemeData(brightness: brightness),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Consumer<WalletProvider>(
              builder: (_, p, __) => Column(children: [
                Container(
                  color: const Color(0xFFCD2027),
                  child: WalletBalanceAmount(provider: p),
                ),
                if (!p.balanceLoaded) WalletBalancePending(provider: p),
              ]),
            ),
          ),
        ),
      ));
      // Not loaded yet: loaders, never ₹0.
      expect(find.byType(CircularProgressIndicator), findsNWidgets(2));
      expect(find.textContaining('0.00'), findsNothing);

      await provider.getBalance();
      await tester.pump();
      expect(find.text('₹ --'), findsOneWidget);
      expect(find.text(lang.apiErrServer), findsNWidgets(2));

      await tester.tap(find.byKey(const ValueKey('wallet-balance-retry')));
      await tester.pumpAndSettle();
      expect(find.text('₹ 99.50'), findsOneWidget);
      expect(find.byType(WalletBalancePending), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}

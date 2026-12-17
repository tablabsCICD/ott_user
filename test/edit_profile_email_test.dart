import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ott/app/core/constant/prefrense_constant.dart';
import 'package:ott/app/core/utils/email_validator.dart';
import 'package:ott/app/pages/profile%20page/ProfilePage.dart';
import 'package:ott/app/pages/profile%20page/component/EditProfilePage.dart';
import 'package:ott/app/pages/wallet%20page/WalletPage.dart';
import 'package:ott/app/provider/localeLanguageProvider.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/userProvider.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/data/models/user.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Edit Profile email validation and the Profile "Recharge Wallet" entry.
/// All HTTP is mocked; nothing here verifies the live backend.
void main() {
  const error = 'Enter valid email';
  late List<Map<String, dynamic>> puts;
  late Map<String, dynamic> stored;
  late http.Response Function(Map<String, dynamic> body)? updateAnswer;

  User user(String? email) =>
      User(id: 5, firstName: 'Swati', lastName: 'N', emailId: email, dob: 'May 1995');

  http.Response okUser(Map<String, dynamic> u) => http.Response(
      jsonEncode({'success': true, 'statusCode': 200, 'data': {'user': u}}), 200);

  MockClient client() => MockClient((request) async {
        if (request.method == 'PUT') {
          expect(request.url.path, endsWith('/userNew/updateUserBy/5'));
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          puts.add(body);
          final answer = updateAnswer;
          if (answer != null) return answer(body);
          stored = {...stored, ...body};
          return okUser(stored);
        }
        if (request.url.path.endsWith('/user/getUser/5')) return okUser(stored);
        return http.Response(jsonEncode({'success': false}), 404);
      });

  Future<UserProvider> openEdit(WidgetTester tester, {String? email}) async {
    stored = user(email).toJson();
    SharedPreferences.setMockInitialValues({
      SharedPreferencesConstant.currentUser: jsonEncode(stored),
    });
    final provider = UserProvider();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeProvider(isDark: true)),
        ChangeNotifierProvider<UserProvider>.value(value: provider),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const EditProfilePage())),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return provider;
  }

  Finder field(int i) => find.byType(TextFormField).at(i);
  Future<void> save(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  }

  setUp(() {
    puts = [];
    updateAnswer = null;
  });

  test('accepts valid addresses, rejects malformed ones', () {
    for (final ok in [
      'swati@gmail.com',
      'swati.navale@gmail.com',
      'swati123@gmail.com',
      'swati+test@gmail.com',
      'swati@company.co.in',
      'a@studio.technology',
      '  swati@gmail.com  ',
    ]) {
      expect(isValidEmail(ok), isTrue, reason: ok);
    }
    for (final bad in [
      '', 'swati', 'swati@', '@gmail.com', 'swati@gmail', 'swati@@gmail.com',
      'swati @gmail.com', 'swati..n@gmail.com', '.swati@gmail.com',
      'swati@gmail..com', 'swati@-gmail.com', r'swati@gmail.com$',
      'swati@gmail.com,x@y.com',
    ]) {
      expect(isValidEmail(bad), isFalse, reason: bad);
    }
  });

  testWidgets('trims, submits, refreshes and persists a new email', (tester) async {
    await http.runWithClient(() async {
      final provider = await openEdit(tester, email: 'old@gmail.com');
      await tester.enterText(field(1), '  swati+test@gmail.com ');
      await save(tester);
      expect(puts.single['emailId'], 'swati+test@gmail.com');
      expect(provider.userObj.emailId, 'swati+test@gmail.com');
      await finish(tester);
      expect(find.byType(EditProfilePage), findsNothing, reason: 'closes on success');
      // A new provider is what a restarted app starts from.
      final restarted = UserProvider();
      await restarted.hydrateFromCache();
      expect(restarted.userObj.emailId, 'swati+test@gmail.com');
    }, client);
  });

  testWidgets('invalid email is blocked; error clears once corrected', (tester) async {
    await http.runWithClient(() async {
      await openEdit(tester, email: 'old@gmail.com');
      await tester.enterText(field(1), 'swati@gmail');
      await tester.pump();
      expect(find.text(error), findsNothing, reason: 'no error while first typing');
      await save(tester);
      expect(find.text(error), findsOneWidget);
      expect(puts, isEmpty);
      await tester.enterText(field(1), 'swati@gmail.com');
      await tester.pump();
      expect(find.text(error), findsNothing);
      await save(tester);
      expect(puts.single['emailId'], 'swati@gmail.com');
      await finish(tester);
    }, client);
  });

  testWidgets('other details save with the existing email unchanged', (tester) async {
    await http.runWithClient(() async {
      // Saved long ago in a form the validator would not accept today.
      await openEdit(tester, email: 'legacy@localhost');
      await tester.enterText(field(0), 'Swati Navale');
      await save(tester);
      expect(puts.single['emailId'], 'legacy@localhost');
      expect(puts.single['lastName'], 'Navale');
      await finish(tester);
    }, client);
  });

  testWidgets('email stays optional', (tester) async {
    await http.runWithClient(() async {
      await openEdit(tester);
      await tester.enterText(field(0), 'Swati Navale');
      await save(tester);
      expect(find.text(error), findsNothing);
      expect(puts.single['emailId'], isNull);
      await finish(tester);
    }, client);
  });

  testWidgets('a backend rejection is shown and the page stays open', (tester) async {
    updateAnswer = (_) => http.Response(
        jsonEncode({'success': false, 'message': 'Email already in use'}), 409);
    await http.runWithClient(() async {
      final provider = await openEdit(tester, email: 'old@gmail.com');
      await tester.enterText(field(1), 'taken@gmail.com');
      await save(tester);
      expect(find.textContaining('Email already in use'), findsOneWidget);
      expect(provider.userObj.emailId, 'old@gmail.com');
      expect(find.byType(EditProfilePage), findsOneWidget);
      await finish(tester);
    }, client);
  });

  for (final dark in [true, false]) {
    for (final locale in ['en', 'ta', 'ur']) {
      testWidgets('Recharge Wallet entry: $locale dark=$dark, 320 px', (tester) async {
        tester.view.physicalSize = const Size(320, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        stored = user('old@gmail.com').toJson();
        SharedPreferences.setMockInitialValues({
          SharedPreferencesConstant.currentUser: jsonEncode(stored),
        });
        Widget? opened;
        await http.runWithClient(() async {
          await tester.pumpWidget(MultiProvider(
            providers: [
              ChangeNotifierProvider(create: (_) => ThemeProvider(isDark: dark)),
              ChangeNotifierProvider(create: (_) => UserProvider()),
              ChangeNotifierProvider(create: (_) => WalletProvider()),
              ChangeNotifierProvider(create: (_) => LocaleLanguageProvider()),
            ],
            child: MaterialApp(
              theme: ThemeProvider(isDark: dark).getTheme,
              locale: Locale(locale),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ProfilePage(onOpenDetail: (_, page) => opened = page),
            ),
          ));
          await tester.pump(const Duration(seconds: 1));
          await tester.pump();
          final lang = lookupAppLocalizations(Locale(locale));
          final tile = find.widgetWithText(ProfileOption, lang.rechargeWallet);
          expect(tile, findsOneWidget);
          if (locale == 'en') expect(lang.rechargeWallet, 'Recharge Wallet');
          expect(find.widgetWithText(ProfileOption, lang.wallet), findsNothing);
          expect(
              find.descendant(
                  of: tile, matching: find.byIcon(Icons.account_balance_wallet)),
              findsOneWidget);
          await tester.tap(tile);
          expect(opened, isA<WalletPage>());
          expect(tester.takeException(), isNull, reason: 'no overflow');
        }, client);
      });
    }
  }
}

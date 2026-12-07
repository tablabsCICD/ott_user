import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl_phone_field/intl_phone_field.dart';
import 'package:ott/app/pages/sign%20in%20page/LoginCard.dart';
import 'package:ott/app/provider/language_provider.dart';
import 'package:ott/app/provider/localeLanguageProvider.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/userProvider.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:pin_code_fields/pin_code_fields.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Filmytell primary red (AppTheme primaryColor, light and dark).
const _brandRed = Color(0xFFCD2027);

/// Flutter's default dark colorScheme.error, the pink that was shown.
const _defaultDarkError = Color(0xFFCF6679);

/// sendOTP succeeds without any network call.
class _FakeUserProvider extends UserProvider {
  final List<String> sent = [];

  @override
  sendOTP(String mobile) async {
    sent.add(mobile);
    return {'success': true, 'message': 'sent'};
  }
}

Widget _app({required bool isDark, required UserProvider users}) =>
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeProvider(isDark: isDark)),
        ChangeNotifierProvider(create: (_) => LanguageProvider()),
        ChangeNotifierProvider<UserProvider>.value(value: users),
        ChangeNotifierProvider(create: (_) => LocaleLanguageProvider()),
      ],
      child: Builder(
        builder: (context) => MaterialApp(
          theme: context.watch<ThemeProvider>().getTheme,
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const LoginCard(),
        ),
      ),
    );

Future<void> _pump(WidgetTester tester, Widget app) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  for (final isDark in [true, false]) {
    final mode = isDark ? 'dark' : 'light';

    testWidgets('validation error uses primary red, not pink ($mode)',
        (tester) async {
      await _pump(tester, _app(isDark: isDark, users: _FakeUserProvider()));

      // Too-short mobile number: the form's validation error appears.
      await tester.enterText(
          find.descendant(
              of: find.byType(IntlPhoneField),
              matching: find.byType(TextField)),
          '123');
      await tester.tap(find.text('Send OTP'));
      await tester.pumpAndSettle();

      final errorText = find.text('Invalid Mobile Number');
      expect(errorText, findsWidgets);
      final decorator = tester.widget<InputDecorator>(find
          .ancestor(of: errorText.first, matching: find.byType(InputDecorator))
          .first);
      final decoration = decorator.decoration;
      expect(decoration.errorText, isNotNull);
      expect(decoration.errorStyle?.color, _brandRed);
      expect((decoration.errorBorder as OutlineInputBorder).borderSide.color,
          _brandRed);
      expect(
          (decoration.focusedErrorBorder as OutlineInputBorder)
              .borderSide
              .color,
          _brandRed);

      // The rendered error text is red, never the default pink.
      final rendered = tester.widget<Text>(errorText.first);
      final color = rendered.style?.color ??
          DefaultTextStyle.of(tester.element(errorText.first)).style.color;
      expect(color, _brandRed);
      expect(color, isNot(_defaultDarkError));
      expect(tester.takeException(), isNull);
    });

    testWidgets('OTP boxes use primary red for errors ($mode)', (tester) async {
      final users = _FakeUserProvider();
      await _pump(tester, _app(isDark: isDark, users: users));

      // Enter a valid number and send the OTP (fake, no network).
      final phoneInput = find.descendant(
          of: find.byType(IntlPhoneField), matching: find.byType(TextField));
      await tester.enterText(phoneInput, '9876543210');
      await tester.tap(find.text('Send OTP'));
      // The resend countdown keeps animating: advance time in steps.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(users.sent, isNotEmpty);

      final pin =
          tester.widget<PinCodeTextField>(find.byType(PinCodeTextField));
      expect(pin.pinTheme.errorBorderColor, _brandRed);
      // Existing (non-error) colours are unchanged.
      expect(pin.pinTheme.activeColor, _brandRed);
      expect(pin.pinTheme.selectedColor, _brandRed);
      expect(pin.length, 6);

      // Stop the resend countdown and autofill timers before teardown.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 3));
    });
  }
}

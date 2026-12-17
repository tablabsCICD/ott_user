import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ott/app/pages/shorts%20page/component/mini_series_commerce_sheets.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/wallet_provider.dart';
import 'package:ott/app/widgets/coupon_section_widget.dart';
import 'package:ott/app/widgets/customtextfield.dart';
import 'package:ott/app/widgets/review_input_field.dart';
import 'package:ott/data/themes/custom_theme.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Text-field errors use the theme's primary red; everything else about a
/// field stays exactly as it was without the field theme.
void main() {
  setUp(() => GoogleFonts.config.allowRuntimeFetching = false);

  for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
    final mode = theme.brightness.name;
    final red = theme.primaryColor;
    // The same theme as it was before the field theme was added.
    final before =
        theme.copyWith(inputDecorationTheme: const InputDecorationTheme());

    Future<void> pump(WidgetTester tester, ThemeData t, Widget child) async {
      await tester.pumpWidget(ChangeNotifierProvider<WalletProvider>(
        key: UniqueKey(),
        create: (_) => WalletProvider(),
        child: MaterialApp(
        theme: t,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: Center(child: child)),
      )));
      await tester.pumpAndSettle();
    }

    // The border InputDecorator actually paints, after all defaults.
    BorderSide painted(WidgetTester tester) {
      final dynamic box = tester.widget(find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_BorderContainer'));
      return (box.border as InputBorder).borderSide;
    }

    Color? textColor(WidgetTester tester, String text) => tester
        .renderObject<RenderParagraph>(find.text(text))
        .text
        .style
        ?.color;

    Color? iconColor(WidgetTester tester, IconData icon) =>
        IconTheme.of(tester.element(find.byIcon(icon))).color;

    test('primary red is the existing brand colour ($mode)', () {
      expect(red, const Color(0xFFCD2027));
      expect(theme.colorScheme.primary, red);
      expect(theme.colorScheme.error, isNot(red),
          reason: 'the general error colour is deliberately unchanged');
    });

    testWidgets('CustomTextField error is primary red ($mode)', (tester) async {
      final form = GlobalKey<FormState>();
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await pump(
        tester,
        theme,
        Form(
          key: form,
          child: CustomTextField(
            controller: TextEditingController(),
            focusNode: focus,
            hintText: 'h',
            textInputType: TextInputType.text,
            validator: (_) => 'bad value',
          ),
        ),
      );
      expect(painted(tester).color, Colors.transparent, reason: 'no error yet');
      form.currentState!.validate();
      await tester.pumpAndSettle();
      expect(textColor(tester, 'bad value'), red);
      expect(painted(tester).color, red);
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(painted(tester), BorderSide(color: red, width: 2));
      expect(tester.widget<EditableText>(find.byType(EditableText)).cursorColor,
          red);
    });

    testWidgets('labels and trailing icons turn primary red ($mode)',
        (tester) async {
      await pump(
        tester,
        theme,
        const TextField(
          decoration: InputDecoration(
            filled: true,
            labelText: 'Label',
            errorText: 'bad value',
            suffixIcon: Icon(Icons.error),
          ),
        ),
      );
      for (final text in ['Label', 'bad value']) {
        expect(textColor(tester, text), red, reason: text);
      }
      expect(iconColor(tester, Icons.error), red);
      expect(painted(tester).color, red);
    });

    testWidgets('review box error borders are primary red ($mode)',
        (tester) async {
      await pump(tester, theme,
          ReviewInputField(controller: TextEditingController(), hintText: 'h'));
      final d = tester.widget<TextField>(find.byType(TextField)).decoration!;
      expect(d.errorBorder!.borderSide.color, red);
      expect(d.focusedErrorBorder!.borderSide.color, red);
      expect(d.errorStyle!.color, red);
    });

    testWidgets('coupon error box, icon and message are primary red ($mode)',
        (tester) async {
      SharedPreferences.setMockInitialValues({}); // signed out: inline error
      await pump(
        tester,
        theme,
        ChangeNotifierProvider(
          create: (_) =>
              ThemeProvider(isDark: theme.brightness == Brightness.dark),
          child: CouponSectionWidget(
            purchaseKind: 'CONTENT',
            targetId: 1,
            originalPrice: 100,
            onCouponChanged: (_) {},
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), 'SAVE');
      await tester.pump();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(textColor(tester, 'Please sign in to apply coupons.'), red);
      expect(tester.widget<Icon>(find.byIcon(Icons.error_outline)).color, red);
      expect(painted(tester).color, red);
    });

    testWidgets('gift quantity error is primary red ($mode)', (tester) async {
      SharedPreferences.setMockInitialValues({'authToken': 't'});
      await http.runWithClient(() async {
        await pump(
          tester,
          theme,
          MultiProvider(
            providers: [
              ChangeNotifierProvider(
                  create: (_) => ThemeProvider(
                      isDark: theme.brightness == Brightness.dark)),
            ],
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showMiniSeriesGiftSheet(context, shortId: 1, title: 'T'),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '99');
        await tester.pumpAndSettle();
      }, () => MockClient((request) async => http.Response(
          jsonEncode({
            'success': true,
            'statusCode': 200,
            'data': {
              'giftAvailable': true,
              'giftUnitPrice': 10,
              'minQuantity': 1,
              'maxQuantity': 20,
            },
          }),
          200)));
      final decorator =
          tester.widget<InputDecorator>(find.byType(InputDecorator));
      expect(textColor(tester, decorator.decoration.errorText!), red);
      expect(painted(tester), BorderSide(color: red, width: 2)); // focused
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();
      expect(painted(tester), BorderSide(color: red));
      expect(tester.takeException(), isNull);
    });

    for (final filled in [true, false]) {
      testWidgets('fields without an error are unchanged ($mode filled=$filled)',
          (tester) async {
        Future<List<Object?>> look(ThemeData t,
            {required bool enabled, required bool focused}) async {
          await pump(
            tester,
            t,
            TextField(
              enabled: enabled,
              autofocus: focused,
              decoration: InputDecoration(
                filled: filled,
                labelText: 'Label',
                helperText: 'help',
                suffixIcon: const Icon(Icons.info),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(7)),
              ),
            ),
          );
          final label = tester
              .renderObject<RenderParagraph>(find.text('Label'))
              .text
              .style;
          return [
            painted(tester),
            label,
            textColor(tester, 'help'),
            iconColor(tester, Icons.info),
            tester.getSize(find.byType(TextField)),
          ];
        }

        for (final (enabled, focused) in [
          (true, false),
          (true, true),
          (false, false),
        ]) {
          expect(
            await look(theme, enabled: enabled, focused: focused),
            await look(before, enabled: enabled, focused: focused),
            reason: 'enabled=$enabled focused=$focused',
          );
        }
      });
    }
  }
}

// Android TV: remote + hardware keyboard (e.g. a MacBook keyboard on the
// Android TV emulator). Login number entry, Back / Escape, first-arrow focus.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/flavor/app_flavor.dart';
import 'package:ott/app/pages/sign%20in%20page/LoginCard.dart';
import 'package:ott/app/provider/language_provider.dart';
import 'package:ott/app/provider/localeLanguageProvider.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/userProvider.dart';
import 'package:ott/app/route/navigation_service.dart';
import 'package:ott/app/widgets/ott_tv_app_shell.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late FlavorConfig previous;

  setUp(() {
    previous = FlavorConfig.current;
    FlavorConfig.current = const FlavorConfig.forFlavor(FilmytellFlavor.tv);
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });
  tearDown(() => FlavorConfig.current = previous);

  // A 1080p TV at density 2: the TV layout's 960 x 540 design size.
  void tvScreen(WidgetTester tester) {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
  }

  Future<void> settle(WidgetTester tester) async {
    // LoginCard runs a repeating pulse animation: no pumpAndSettle.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pumpLogin(WidgetTester tester) async {
    tvScreen(tester);
    // The test font (Ahem: every glyph a full square) is wider than the
    // app font, so long TV texts report a few pixels of overflow here that
    // do not occur on a device (checked on the Android TV emulator). These
    // tests check keys, not layout: ignore overflow reports only.
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.exceptionAsString().contains('overflowed')) return;
      previousOnError?.call(details);
    };
    addTearDown(() => FlutterError.onError = previousOnError);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeProvider(isDark: true)),
        ChangeNotifierProvider(create: (_) => LanguageProvider()),
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => LocaleLanguageProvider()),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const LoginCard(),
      ),
    ));
    await settle(tester);
  }

  String shownNumber(WidgetTester tester) {
    // The TV card shows the number grouped as "98765 43210".
    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? '')
        .where((s) => RegExp(r'^[0-9 ]+$').hasMatch(s) && s.trim().length > 1)
        .toList();
    return texts.isEmpty ? '' : texts.first.replaceAll(' ', '');
  }

  testWidgets('hardware digits (top row and numpad) type the mobile number',
      (tester) async {
    await pumpLogin(tester);
    for (final key in [
      LogicalKeyboardKey.digit9,
      LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.numpad7,
      LogicalKeyboardKey.numpad6,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }
    await settle(tester);
    expect(shownNumber(tester), '9876');
  });

  testWidgets('Backspace and Delete remove digits; one press is one digit',
      (tester) async {
    await pumpLogin(tester);
    for (final key in [
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(shownNumber(tester), '12');
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    await settle(tester);
    // Only "1" is left (a single digit is not shown as a grouped number).
    expect(find.text('1'), findsWidgets);
    expect(shownNumber(tester), '');
  });

  testWidgets('the number stops at 10 digits', (tester) async {
    await pumpLogin(tester);
    for (var i = 0; i < 12; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.digit5);
      await tester.pump();
    }
    await settle(tester);
    expect(shownNumber(tester), '5555555555');
  });

  testWidgets('Numpad Enter activates the focused keypad key like OK',
      (tester) async {
    await pumpLogin(tester);
    // The keypad's "1" key is focused when the TV login opens.
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await settle(tester);
    expect(shownNumber(tester), '11');
  });

  group('TV shell', () {
    Future<void> pumpShell(WidgetTester tester, Widget home) async {
      tvScreen(tester);
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigatorKey,
        builder: (context, child) =>
            OttTvAppShell(child: child ?? const SizedBox()),
        home: home,
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('Escape goes back like the remote Back button',
        (tester) async {
      await pumpShell(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('details')),
            )),
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('details'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('details'), findsNothing);
      expect(find.text('open'), findsOneWidget);
    });

    testWidgets('first arrow press focuses a control when nothing is focused',
        (tester) async {
      final a = FocusNode(debugLabel: 'a');
      final b = FocusNode(debugLabel: 'b');
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      await pumpShell(
        tester,
        Scaffold(
          body: Column(children: [
            TextButton(focusNode: a, onPressed: () {}, child: const Text('A')),
            TextButton(focusNode: b, onPressed: () {}, child: const Text('B')),
          ]),
        ),
      );
      expect(a.hasFocus || b.hasFocus, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(a.hasFocus || b.hasFocus, isTrue);
    });
  });
}

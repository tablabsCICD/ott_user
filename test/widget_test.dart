// App-level smoke test.
//
// This replaces Flutter's default "Counter increments" template, which
// pumped MyApp without its providers and looked for a counter this app does
// not have. MyApp itself cannot be pumped in a unit test: its initState
// subscribes to Firebase Messaging, which needs the native Firebase plugin.
// This test builds the app-level pieces MyApp composes instead: the
// ThemeProvider-driven light/dark themes and the localization delegates.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
  });

  for (final isDark in [false, true]) {
    testWidgets('app shell builds with ThemeProvider (dark: $isDark)',
        (tester) async {
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ChangeNotifierProvider(
          create: (_) => ThemeProvider(isDark: isDark, prefs: prefs),
          child: Builder(
            builder: (context) {
              final theme = context.watch<ThemeProvider>();
              return MaterialApp(
                theme: theme.getTheme,
                localizationsDelegates:
                    AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Builder(
                  builder: (context) => Scaffold(
                    body: Text(AppLocalizations.of(context)!.payStatusDone),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Done'), findsOneWidget);
      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.theme!.brightness, isDark ? Brightness.dark : Brightness.light);
      expect(app.theme!.colorScheme.primary, const Color(0xFFCD2027));
    });
  }
}

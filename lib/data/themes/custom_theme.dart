import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

class AppTheme {
  static const String _fontFamily = 'Inter';

  /// Default foreground for AppBars that keep their theme (surface) background:
  /// black in Light theme, white in Dark theme. Backgrounds are unchanged.
  ///
  /// Only [AppBarTheme.foregroundColor] is set: Flutter derives the title,
  /// leading and action icon colours from it, and an AppBar's own
  /// `foregroundColor` (white on the red AppBars) still takes precedence.
  /// Setting `iconTheme`/`actionsIconTheme` here would override that.
  static AppBarTheme _foregroundAppBarTheme(Color foreground) => AppBarTheme(
        foregroundColor: foreground,
      );

  /// Dialog text keeps Flutter's default typography (whose colour is already
  /// onSurface: black in Light, white in Dark); only the icon colour is set.
  static DialogThemeData _foregroundDialogTheme(Color foreground) =>
      DialogThemeData(iconColor: foreground);

  static const ColorScheme _lightColors = ColorScheme.light(
    primary: Color(0xFFCD2027),
    surface: Color(0xFFFFFFFF),
    onSurface: Color(0xFF000000),
  );

  static const ColorScheme _darkColors = ColorScheme.dark(
    primary: Color(0xFFCD2027),
    surface: Color(0xFF000000),
    onSurface: Color(0xFFFFFFFF),
  );

  /// Material 3 disabled opacity (38%), rounded the way Flutter does.
  static const int _disabledAlpha = 97;

  /// Text-field errors (message, label, border, trailing icon) in the app's
  /// primary red. Without this they use [ColorScheme.error], which is
  /// Flutter's default pink in the dark theme; that colour is left alone
  /// because non-field widgets use it too.
  ///
  /// Every non-error value repeats Flutter's Material 3 default, so normal,
  /// focused and disabled fields look the same as before.
  ///
  /// Flutter ignores the theme's border colour for an *unfilled* outlined
  /// field; such a field must set `errorBorder`/`focusedErrorBorder` itself.
  static InputDecorationTheme _fieldErrorTheme(ColorScheme colors) =>
      InputDecorationTheme(
        errorStyle: TextStyle(color: colors.primary),
        labelStyle: WidgetStateTextStyle.resolveWith((states) =>
            states.contains(WidgetState.error) &&
                    !states.contains(WidgetState.disabled)
                ? TextStyle(color: colors.primary)
                : const TextStyle()),
        suffixIconColor: WidgetStateColor.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return colors.onSurface.withAlpha(_disabledAlpha);
          }
          return states.contains(WidgetState.error)
              ? colors.primary
              : colors.onSurfaceVariant;
        }),
        activeIndicatorBorder: WidgetStateBorderSide.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return BorderSide(color: colors.onSurface.withAlpha(_disabledAlpha));
          }
          final focused = states.contains(WidgetState.focused);
          if (focused || states.contains(WidgetState.error)) {
            return BorderSide(color: colors.primary, width: focused ? 2 : 1);
          }
          return BorderSide(
            color: states.contains(WidgetState.hovered)
                ? colors.onSurface
                : colors.onSurfaceVariant,
          );
        }),
      );

  static final ThemeData lightTheme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: _lightColors,
      inputDecorationTheme: _fieldErrorTheme(_lightColors),
      fontFamily: _fontFamily,
      textTheme: GoogleFonts.interTextTheme(),
      primaryTextTheme: GoogleFonts.interTextTheme(),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          textStyle: GoogleFonts.inter(
            fontSize: 15,
            fontWeight: FontWeight.w800,
            letterSpacing: 0,
          ),
        ),
      ),
      primaryColor: const Color(0xFFCD2027), // Netflix Red
      scaffoldBackgroundColor:
          const Color(0xFFFFFFFF), // White background for light mode
      canvasColor: const Color(0xFF000000), // Black canvas color for light mode
      cardColor: Colors.grey[100], // Medium dark card color
      iconTheme: const IconThemeData(color: Color(0xFF000000)),
      appBarTheme: _foregroundAppBarTheme(const Color(0xFF000000)),
      dialogTheme: _foregroundDialogTheme(const Color(0xFF000000)),
      listTileTheme: const ListTileThemeData(
        iconColor: Color(0xFF000000),
        textColor: Color(0xFF000000),
      ),
      popupMenuTheme: const PopupMenuThemeData(
        iconColor: Color(0xFF000000),
      ),
      );

  static final ThemeData darkTheme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: _darkColors,
      inputDecorationTheme: _fieldErrorTheme(_darkColors),
      fontFamily: _fontFamily,
      textTheme: GoogleFonts.interTextTheme(ThemeData.dark().textTheme),
      primaryTextTheme: GoogleFonts.interTextTheme(ThemeData.dark().textTheme),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          textStyle: GoogleFonts.inter(
            fontSize: 15,
            fontWeight: FontWeight.w800,
            letterSpacing: 0,
          ),
        ),
      ),
      primaryColor: const Color(0xFFCD2027), // Netflix Red
      scaffoldBackgroundColor:
          const Color(0xFF000000), // Dark background for dark mode
      canvasColor: const Color(0xFFFFFFFF), // White canvas color for dark mode
      cardColor: Colors.grey[900], // Medium dark card color
      iconTheme: const IconThemeData(color: Color(0xFFFFFFFF)),
      appBarTheme: _foregroundAppBarTheme(const Color(0xFFFFFFFF)),
      dialogTheme: _foregroundDialogTheme(const Color(0xFFFFFFFF)),
      listTileTheme: const ListTileThemeData(
        iconColor: Color(0xFFFFFFFF),
        textColor: Color(0xFFFFFFFF),
      ),
      popupMenuTheme: const PopupMenuThemeData(
        iconColor: Color(0xFFFFFFFF),
      ),
      );
}

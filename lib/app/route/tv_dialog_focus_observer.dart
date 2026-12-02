import 'package:flutter/widgets.dart';

/// TV / Jio STB only: makes sure every screen, dialog or bottom sheet has a
/// focused control once it opens (default focus on every screen).
///
/// Flutter gives a new popup route's focus scope the focus but focuses none
/// of its children unless a widget sets `autofocus`. With a remote that
/// leaves OK doing nothing and no visible highlight until an arrow key is
/// pressed. Screens that already focus a control (autofocus, or focus set
/// once their data loads) are left untouched.
class TvDialogFocusObserver extends NavigatorObserver {
  /// Long enough for the route to build and for `autofocus` to resolve.
  static const Duration settleDelay = Duration(milliseconds: 320);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! ModalRoute) return;
    Future<void>.delayed(settleDelay, () => focusFirstIfUnfocused(route));
  }

  @visibleForTesting
  static void focusFirstIfUnfocused(ModalRoute<dynamic> route) {
    if (!route.isActive || !route.isCurrent) return;
    final context = route.subtreeContext;
    if (context == null || !context.mounted) return;
    final scope = FocusScope.of(context);
    if (scope.focusedChild != null) return; // already has a focused control
    // Moves focus to the first focusable control in reading order.
    scope.nextFocus();
  }
}

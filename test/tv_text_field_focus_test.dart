import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/flavor/app_flavor.dart';
import 'package:ott/app/widgets/ott_tv_app_shell.dart';

/// A TV remote must be able to leave a plain TextField with the D-pad.
void main() {
  final previous = FlavorConfig.current;
  setUp(() => FlavorConfig.current =
      const FlavorConfig.forFlavor(FilmytellFlavor.jio));
  tearDown(() => FlavorConfig.current = previous);

  late FocusNode above, field, below;

  Future<TextEditingController> pump(WidgetTester tester) async {
    above = FocusNode(debugLabel: 'above');
    field = FocusNode(debugLabel: 'field');
    below = FocusNode(debugLabel: 'below');
    final controller = TextEditingController(text: 'abc');
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => OttTvAppShell(child: child!),
      home: Scaffold(
        body: Column(children: [
          TextButton(focusNode: above, onPressed: () {}, child: const Text('A')),
          TextField(focusNode: field, controller: controller),
          TextButton(focusNode: below, onPressed: () {}, child: const Text('B')),
        ]),
      ),
    ));
    field.requestFocus();
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets('Down leaves a plain text field', (tester) async {
    await pump(tester);
    expect(field.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(below.hasFocus, isTrue);
  });

  testWidgets('Up leaves a plain text field', (tester) async {
    await pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(above.hasFocus, isTrue);
  });

  testWidgets('Left/Right move the caret until the text edge', (tester) async {
    final controller = await pump(tester);
    controller.selection = const TextSelection.collapsed(offset: 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(field.hasFocus, isTrue, reason: 'caret moves inside the text');
    expect(controller.selection.baseOffset, 2);
  });

  testWidgets('Down still moves between buttons', (tester) async {
    await pump(tester);
    above.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(field.hasFocus, isTrue);
  });
}

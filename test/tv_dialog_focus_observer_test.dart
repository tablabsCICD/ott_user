import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/route/tv_dialog_focus_observer.dart';

void main() {
  Future<BuildContext> pumpApp(WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [TvDialogFocusObserver()],
      home: Builder(builder: (c) {
        ctx = c;
        return const Scaffold(body: SizedBox());
      }),
    ));
    return ctx;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(TvDialogFocusObserver.settleDelay);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
  }

  bool hasFocus(WidgetTester tester, String label) {
    final element = tester.element(find.text(label));
    return Focus.of(element).hasFocus;
  }

  testWidgets('dialog without autofocus gets its first control focused',
      (tester) async {
    final ctx = await pumpApp(tester);
    showDialog<void>(
      context: ctx,
      builder: (_) => AlertDialog(actions: [
        TextButton(onPressed: () {}, child: const Text('Cancel')),
        TextButton(onPressed: () {}, child: const Text('Continue')),
      ]),
    );
    await settle(tester);
    expect(hasFocus(tester, 'Cancel'), isTrue);
  });

  testWidgets('dialog that autofocuses its primary action is left as is',
      (tester) async {
    final ctx = await pumpApp(tester);
    showDialog<void>(
      context: ctx,
      builder: (_) => AlertDialog(actions: [
        TextButton(onPressed: () {}, child: const Text('Cancel')),
        TextButton(
          autofocus: true,
          onPressed: () {},
          child: const Text('Continue'),
        ),
      ]),
    );
    await settle(tester);
    expect(hasFocus(tester, 'Continue'), isTrue);
    expect(hasFocus(tester, 'Cancel'), isFalse);
  });

  testWidgets('bottom sheets are covered too', (tester) async {
    final ctx = await pumpApp(tester);
    showModalBottomSheet<void>(
      context: ctx,
      builder: (_) => Column(mainAxisSize: MainAxisSize.min, children: [
        ElevatedButton(onPressed: () {}, child: const Text('Buy all')),
      ]),
    );
    await settle(tester);
    expect(hasFocus(tester, 'Buy all'), isTrue);
  });

  testWidgets('pushed screens get default focus too', (tester) async {
    final ctx = await pumpApp(tester);
    Navigator.of(ctx).push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        body: Column(children: [
          TextButton(onPressed: () {}, child: const Text('First card')),
          TextButton(onPressed: () {}, child: const Text('Second card')),
        ]),
      ),
    ));
    await settle(tester);
    expect(hasFocus(tester, 'First card'), isTrue);
  });
}

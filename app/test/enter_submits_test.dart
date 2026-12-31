import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fuzzmark_app/screens/enter_submits.dart';

import 'frame_helpers.dart';

class _Dialog extends StatefulWidget {
  const _Dialog({required this.submit});

  final VoidCallback? submit;

  @override
  State<_Dialog> createState() => _DialogState();
}

class _DialogState extends State<_Dialog> with EnterSubmits<_Dialog> {
  @override
  VoidCallback? get onSubmit => widget.submit;

  @override
  Widget build(BuildContext context) => AlertDialog(
        content: const Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(key: Key('one')),
          TextField(key: Key('many'), maxLines: 4),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        ],
      );
}

Future<void> _open(WidgetTester tester, VoidCallback? submit) async {
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => TextButton(
        onPressed: () =>
            showDialog<void>(context: context, builder: (_) => _Dialog(submit: submit)),
        child: const Text('open'),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Enter submits with the focus nowhere or in a field of one line', (tester) async {
    var submits = 0;
    await _open(tester, () => submits++);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(submits, 1);
    await tester.tap(find.byKey(const Key('one')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
    expect(submits, 2);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    expect(submits, 3, reason: 'holding it submits once');
  });

  testWidgets('a field of several lines keeps Enter, and ⌘Enter submits', (tester) async {
    var submits = 0;
    await _open(tester, () => submits++);
    await tester.tap(find.byKey(const Key('many')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(submits, 0);
    await pressCommand(tester, LogicalKeyboardKey.enter);
    expect(submits, 1);
  });

  testWidgets('a button with the focus is pressed instead', (tester) async {
    var submits = 0;
    await _open(tester, () => submits++);
    Focus.of(tester.element(find.text('Cancel'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(submits, 0);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('Enter does nothing while the main button is off', (tester) async {
    await _open(tester, null);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
  });
}

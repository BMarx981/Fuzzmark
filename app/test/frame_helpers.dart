import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// [finder] on the screen inside the frame, without the sidebar and top bar.
Finder onScreen(Finder finder) =>
    find.descendant(of: find.byKey(const ValueKey('frame-screen')), matching: finder);

/// Presses [key] with ⌘.
Future<void> pressCommand(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await tester.pump();
}

/// Presses ⌘[, the way back from a screen in the frame.
Future<void> goBack(WidgetTester tester) => pressCommand(tester, LogicalKeyboardKey.bracketLeft);

/// Opens a section from the sidebar, such as `pages`.
Future<void> openSection(WidgetTester tester, String name) async {
  await tester.tap(find.byKey(Key('nav-$name')));
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

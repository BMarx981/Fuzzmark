import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// [finder] on the screen inside the frame, without the sidebar and top bar.
Finder onScreen(Finder finder) =>
    find.descendant(of: find.byKey(const ValueKey('frame-screen')), matching: finder);

/// Presses ⌘[, the way back from a screen in the frame.
Future<void> goBack(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await tester.pump();
}

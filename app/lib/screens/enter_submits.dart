import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Enter presses a dialog's main button, wherever the focus is in it. A
/// button or choice reached with the Tab key keeps Enter for itself, and a
/// field of several lines keeps it for a new line: there ⌘Enter submits.
///
/// A dialog that asks before something that can't be undone does without
/// this, so Enter alone never goes through with it.
mixin EnterSubmits<T extends StatefulWidget> on State<T> {
  /// What the main button does; null while it is off.
  VoidCallback? get onSubmit;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    if (event is! KeyDownEvent ||
        (event.logicalKey != LogicalKeyboardKey.enter &&
            event.logicalKey != LogicalKeyboardKey.numpadEnter) ||
        keys.isControlPressed ||
        keys.isAltPressed ||
        keys.isShiftPressed ||
        !(ModalRoute.isCurrentOf(context) ?? true) ||
        !keys.isMetaPressed && _focusKeepsEnter()) {
      return false;
    }
    final submit = onSubmit;
    if (submit == null) return false;
    submit();
    return true;
  }

  static bool _focusKeepsEnter() {
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null) return false;
    final field = focused.findAncestorWidgetOfExactType<EditableText>();
    if (field != null) {
      return field.maxLines != 1 || field.controller.value.isComposingRangeValid;
    }
    return Actions.maybeFind<ActivateIntent>(focused) != null;
  }
}

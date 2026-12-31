import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// What one of a screen's keys does now, or why it does nothing.
typedef ScreenKey = ({VoidCallback? press, String? whyOff});

/// A screen's keys, wherever the focus is on it: ⌘Z and ⇧⌘Z, ⌘S to save, ⌘R
/// to run, and ⌘. to cancel. While a text field has the focus, ⌘Z and ⇧⌘Z
/// stay the field's own. Under a dialog none of them do anything.
mixin ScreenKeys<T extends StatefulWidget> on State<T> {
  VoidCallback? get onUndo;
  VoidCallback? get onRedo;

  /// Null on a screen the key means nothing on.
  ScreenKey? get onSave => null;
  ScreenKey? get onRun => null;
  ScreenKey? get onCancel => null;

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
        !keys.isMetaPressed ||
        keys.isControlPressed ||
        keys.isAltPressed ||
        !(ModalRoute.isCurrentOf(context) ?? true) ||
        !(ModalRoute.isCurrentOf(Navigator.of(context).context) ?? true)) {
      return false;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyZ) return _undoOrRedo(keys.isShiftPressed);
    if (keys.isShiftPressed) return false;
    final key = switch (event.logicalKey) {
      LogicalKeyboardKey.keyS => onSave,
      LogicalKeyboardKey.keyR => onRun,
      LogicalKeyboardKey.period => onCancel,
      _ => null,
    };
    if (key == null) return false;
    if (key.press case final press?) {
      press();
    } else if (key.whyOff case final why?) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(why)));
    }
    return true;
  }

  bool _undoOrRedo(bool redo) {
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused?.findAncestorWidgetOfExactType<EditableText>() != null) return false;
    final action = redo ? onRedo : onUndo;
    if (action == null) return false;
    action();
    return true;
  }
}

/// A builder's Undo and Redo. Resting on one says what it takes back or
/// makes again.
class UndoButtons extends StatelessWidget {
  const UndoButtons({
    super.key,
    required this.onUndo,
    required this.onRedo,
    this.undoes,
    this.redoes,
    this.compact = false,
  });

  final VoidCallback? onUndo;
  final VoidCallback? onRedo;
  final String? undoes;
  final String? redoes;

  /// Leaves the word off Undo, where there is little room.
  final bool compact;

  static String _tip(String action, String keys, String? what) =>
      what == null ? '$action ($keys)' : '$action ($keys)\n$what';

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (compact)
            IconButton(
              key: const Key('undo'),
              tooltip: _tip('Undo', '⌘Z', undoes),
              onPressed: onUndo,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.undo, size: 16),
            )
          else
            Tooltip(
              message: _tip('Undo', '⌘Z', undoes),
              child: TextButton.icon(
                key: const Key('undo'),
                onPressed: onUndo,
                icon: const Icon(Icons.undo, size: 16),
                label: const Text('Undo'),
              ),
            ),
          IconButton(
            key: const Key('redo'),
            tooltip: _tip('Redo', '⇧⌘Z', redoes),
            onPressed: onRedo,
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.redo, size: 16),
          ),
        ],
      );
}

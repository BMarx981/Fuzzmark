import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// ⌘Z and ⇧⌘Z for a builder, wherever the focus is on its screen. While a
/// text field has the focus they stay the field's own, and under a dialog
/// they do nothing.
mixin UndoKeys<T extends StatefulWidget> on State<T> {
  VoidCallback? get onUndo;
  VoidCallback? get onRedo;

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
        event.logicalKey != LogicalKeyboardKey.keyZ ||
        !keys.isMetaPressed ||
        keys.isControlPressed ||
        !(ModalRoute.isCurrentOf(context) ?? true) ||
        !(ModalRoute.isCurrentOf(Navigator.of(context).context) ?? true)) {
      return false;
    }
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused?.findAncestorWidgetOfExactType<EditableText>() != null) return false;
    final action = keys.isShiftPressed ? onRedo : onUndo;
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

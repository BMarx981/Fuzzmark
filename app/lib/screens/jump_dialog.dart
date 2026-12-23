import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/fuzzmark_tokens.dart';

/// Something ⌘K can open.
class JumpTarget {
  const JumpTarget({
    required this.id,
    required this.kind,
    required this.icon,
    required this.label,
    this.detail = '',
    this.addresses = const [],
    required this.open,
  });

  /// Tells its row apart from every other.
  final String id;

  /// What it is, in a word: `Page`, `Run`.
  final String kind;
  final IconData icon;
  final String label;

  /// Said under the label.
  final String detail;

  /// Other names it goes by: a page's path and URL.
  final List<String> addresses;
  final VoidCallback open;
}

/// The [targets] that have every word of [query], those named most like it
/// first and otherwise in the order given.
List<JumpTarget> matchTargets(List<JumpTarget> targets, String query) {
  final text = query.trim().toLowerCase();
  if (text.isEmpty) return targets;
  final words = text.split(RegExp(r'\s+'));
  int rank(JumpTarget t) {
    var best = 3;
    for (final name in [t.label, ...t.addresses]) {
      final n = name.toLowerCase();
      final r = n == text
          ? 0
          : n.startsWith(text)
              ? 1
              : n.contains(text)
                  ? 2
                  : 3;
      if (r < best) best = r;
    }
    return best;
  }

  final ranks = List.generate(4, (_) => <JumpTarget>[]);
  for (final t in targets) {
    final all = [t.label, t.detail, t.kind, ...t.addresses].join('\n').toLowerCase();
    if (words.every(all.contains)) ranks[rank(t)].add(t);
  }
  return [for (final r in ranks) ...r];
}

/// Searches [targets] and pops with the one chosen: the arrow keys move
/// through them, and Enter or a click chooses.
class JumpDialog extends ConsumerStatefulWidget {
  const JumpDialog({super.key, required this.targets});

  /// Read on every build, so what a scan finds shows as it is found.
  final List<JumpTarget> Function(WidgetRef ref) targets;

  @override
  ConsumerState<JumpDialog> createState() => _JumpDialogState();
}

class _JumpDialogState extends ConsumerState<JumpDialog> {
  static const _rowHeight = 48.0;

  final _query = TextEditingController();
  final _scroll = ScrollController();
  var _shown = const <JumpTarget>[];
  int _at = 0;

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _typed(String _) {
    setState(() => _at = 0);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _move(int by) {
    if (_shown.isEmpty) return;
    setState(() => _at = (_at + by) % _shown.length);
    if (!_scroll.hasClients) return;
    final view = _scroll.position;
    final top = _at * _rowHeight;
    if (top < view.pixels) {
      _scroll.jumpTo(top);
    } else if (top + _rowHeight > view.pixels + view.viewportDimension) {
      _scroll.jumpTo(top + _rowHeight - view.viewportDimension);
    }
  }

  void _choose() {
    if (_shown.isNotEmpty) Navigator.of(context).pop(_shown[_at]);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    _shown = matchTargets(widget.targets(ref), _query.text);
    if (_at >= _shown.length) _at = 0;
    return Dialog(
      alignment: Alignment.topCenter,
      insetPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 72),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600, maxHeight: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(FuzzSpace.md),
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
                  const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
                },
                child: TextField(
                  key: const Key('jump-query'),
                  controller: _query,
                  autofocus: true,
                  autocorrect: false,
                  style: FuzzText.heading.copyWith(color: c.textPrimary),
                  decoration: const InputDecoration(
                    hintText: 'Jump to a page, test, or run',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onChanged: _typed,
                  // Keeps the focus here when there is nothing to open.
                  onEditingComplete: () {},
                  onSubmitted: (_) => _choose(),
                ),
              ),
            ),
            Divider(height: 1, color: c.border),
            if (_shown.isEmpty)
              Padding(
                padding: const EdgeInsets.all(FuzzSpace.xl),
                child: Text(
                  'Nothing in this project matches "${_query.text.trim()}".',
                  key: const Key('jump-none'),
                  style: FuzzText.body.copyWith(color: c.textMuted),
                ),
              )
            else
              Flexible(
                child: ListView.builder(
                  controller: _scroll,
                  shrinkWrap: true,
                  itemExtent: _rowHeight,
                  itemCount: _shown.length,
                  itemBuilder: (context, i) => _row(context, _shown[i], selected: i == _at),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, JumpTarget target, {required bool selected}) {
    final c = context.fuzz;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        key: Key('jump-${target.id}'),
        canRequestFocus: false,
        onTap: () => Navigator.of(context).pop(target),
        child: Ink(
          color: selected ? c.accentBg : null,
          padding: const EdgeInsets.symmetric(horizontal: FuzzSpace.lg),
          child: Row(
            children: [
              Icon(target.icon, size: 18, color: selected ? c.accentText : c.textSecondary),
              const SizedBox(width: FuzzSpace.md),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      target.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: FuzzText.heading
                          .copyWith(color: selected ? c.accentText : c.textPrimary),
                    ),
                    if (target.detail.isNotEmpty)
                      Text(
                        target.detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: FuzzText.caption.copyWith(color: c.textMuted),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: FuzzSpace.md),
              Text(target.kind, style: FuzzText.caption.copyWith(color: c.textMuted)),
            ],
          ),
        ),
      ),
    );
  }
}

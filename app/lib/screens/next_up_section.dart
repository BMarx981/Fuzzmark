import 'package:flutter/material.dart';

import '../api/client.dart';
import '../theme/fuzzmark_tokens.dart';

/// The project's next things to do, numbered, each with the button that
/// does it. The engine orders them: findings, captures to review, forms no
/// test submits, pages that need a login, and tests never run.
class NextUpSection extends StatelessWidget {
  const NextUpSection({
    super.key,
    required this.next,
    required this.onAction,
    this.loading = false,
    this.scanning = false,
  });

  /// Whether a scan is running, so an empty list only means it isn't done.
  final bool scanning;

  /// Null while the first answer is loading or when it could not be read.
  final NextUp? next;
  final ValueChanged<NextUpItem> onAction;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final next = this.next;
    return Column(
      key: const Key('next-up'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Next up', style: FuzzText.title.copyWith(color: c.textPrimary)),
        const SizedBox(height: FuzzSpace.sm),
        Container(
          decoration: BoxDecoration(
            color: c.surface2,
            borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
            border: Border.all(color: c.border, width: 0.5),
          ),
          child: next == null
              ? Padding(
                  padding: const EdgeInsets.all(FuzzSpace.md),
                  child: loading
                      ? const Center(
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : Text(
                          'Could not read what to do next.',
                          style: FuzzText.caption.copyWith(color: c.textMuted),
                        ),
                )
              : next.items.isEmpty && scanning
              ? Padding(
                  key: const Key('next-scanning'),
                  padding: const EdgeInsets.all(FuzzSpace.md),
                  child: Text(
                    'Forms to test show up here as the scan finds them.',
                    style: FuzzText.body.copyWith(color: c.textSecondary),
                  ),
                )
              : next.items.isEmpty
              ? Padding(
                  key: const Key('next-empty'),
                  padding: const EdgeInsets.all(FuzzSpace.md),
                  child: Text(
                    'Nothing waiting: no findings, captures to review, or '
                    'untested forms.',
                    style: FuzzText.body.copyWith(color: c.textSecondary),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, item) in next.items.indexed) ...[
                      if (i > 0) Divider(height: 1, color: c.border),
                      _ItemRow(
                        index: i,
                        item: item,
                        onAction: () => onAction(item),
                      ),
                    ],
                    if (next.more > 0) ...[
                      Divider(height: 1, color: c.border),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: FuzzSpace.md,
                          vertical: FuzzSpace.sm,
                        ),
                        child: Text(
                          next.more == 1
                              ? '1 more after these'
                              : '${next.more} more after these',
                          key: const Key('next-more'),
                          style: FuzzText.caption.copyWith(color: c.textMuted),
                        ),
                      ),
                    ],
                  ],
                ),
        ),
      ],
    );
  }
}

/// The button label for an item's action.
String nextActionLabel(NextUpItem item) => switch (item.action) {
  'open-report' => item.kind == 'review' ? 'Review' : 'Open report',
  'test-form' => 'Test it',
  'log-in' => 'Log in',
  'run' => 'Run…',
  _ => 'Open',
};

IconData _icon(String kind) => switch (kind) {
  'findings' => Icons.bug_report_outlined,
  'review' => Icons.compare_outlined,
  'untested-form' => Icons.edit_note,
  'login' => Icons.lock_outline,
  _ => Icons.play_circle_outline,
};

class _ItemRow extends StatelessWidget {
  const _ItemRow({
    required this.index,
    required this.item,
    required this.onAction,
  });

  final int index;
  final NextUpItem item;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final color = item.kind == 'findings' ? c.dangerText : c.textSecondary;
    return Padding(
      key: Key('next-item-$index'),
      padding: const EdgeInsets.fromLTRB(
        FuzzSpace.md,
        FuzzSpace.sm,
        FuzzSpace.sm,
        FuzzSpace.sm,
      ),
      child: Row(
        children: [
          SizedBox(
            width: 18,
            child: Text(
              '${index + 1}',
              style: FuzzText.caption.copyWith(color: c.textMuted),
            ),
          ),
          Icon(_icon(item.kind), size: 18, color: color),
          const SizedBox(width: FuzzSpace.sm),
          Expanded(
            child: Text(
              item.title,
              style: FuzzText.body.copyWith(color: c.textPrimary),
            ),
          ),
          const SizedBox(width: FuzzSpace.sm),
          TextButton(
            key: Key('next-action-$index'),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            onPressed: onAction,
            child: Text(nextActionLabel(item)),
          ),
        ],
      ),
    );
  }
}

import 'package:flutter/material.dart';

import '../state/drafts.dart';
import '../theme/fuzzmark_tokens.dart';
import 'project_sidebar.dart';

/// Tests and journeys left before they were saved, and changes to saved ones,
/// each a click from where it was left. Nothing shows when there are none.
class DraftsSection extends StatelessWidget {
  const DraftsSection({
    super.key,
    required this.drafts,
    required this.onOpen,
    required this.onRemove,
  });

  final List<Draft> drafts;
  final ValueChanged<Draft> onOpen;
  final ValueChanged<Draft> onRemove;

  @override
  Widget build(BuildContext context) {
    if (drafts.isEmpty) return const SizedBox.shrink();
    final c = context.fuzz;
    final now = DateTime.now();
    return Container(
      key: const Key('drafts'),
      margin: const EdgeInsets.only(bottom: FuzzSpace.lg),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (final (i, d) in drafts.indexed) ...[
            if (i > 0) Divider(height: 1, thickness: 0.5, color: c.border),
            _row(context, d, now),
          ],
        ],
      ),
    );
  }

  Widget _row(BuildContext context, Draft d, DateTime now) {
    final c = context.fuzz;
    final journey = d.kind == DraftKind.journey;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: ValueKey('draft-${d.id}'),
        onTap: () => onOpen(d),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(FuzzSpace.md, 6, FuzzSpace.sm, 6),
          child: Row(
            children: [
              Icon(journey ? FrameSection.journeys.icon : FrameSection.tests.icon,
                  size: 18, color: c.textSecondary),
              const SizedBox(width: FuzzSpace.md),
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: d.title, style: FuzzText.body.copyWith(color: c.textPrimary)),
                    TextSpan(
                      text: '   ${d.test == null ? '' : 'changes '}not saved yet · ${agoLabel(d.at, now)}',
                      style: FuzzText.caption.copyWith(color: c.textMuted),
                    ),
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(onPressed: () => onOpen(d), child: const Text('Continue')),
              IconButton(
                tooltip: d.test == null ? 'Throw away this draft' : 'Throw away these changes',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.close, size: 16, color: c.textMuted),
                onPressed: () => onRemove(d),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

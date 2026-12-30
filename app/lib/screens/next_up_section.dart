import 'package:flutter/material.dart';

import '../api/client.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';
import 'page_thumb.dart';
import 'project_sidebar.dart';

/// The project's next things to do as cards, the most urgent first, each
/// with the button that does it. The engine orders them: findings, captures
/// to review, forms no test submits, pages that need a login, and tests never
/// run. The rest open below the first ones with a click.
class NextUpSection extends StatefulWidget {
  const NextUpSection({
    super.key,
    required this.next,
    required this.onAction,
    this.loading = false,
    this.scanning = false,
    this.pages = const {},
    this.leadWithForm = false,
    this.onRetry,
  });

  /// How many cards show before the user asks for the rest.
  static const shown = 5;

  /// Whether the first form to test is what the screen is for, which fills
  /// its button.
  final bool leadWithForm;

  /// Reads the list again when it could not be read.
  final VoidCallback? onRetry;

  /// The scan's pages, for the picture of the page each card is about.
  final PagesByUrl pages;

  /// Whether a scan is running, so an empty list only means it isn't done.
  final bool scanning;

  /// Null while the first answer is loading or when it could not be read.
  final NextUp? next;
  final ValueChanged<NextUpItem> onAction;
  final bool loading;

  @override
  State<NextUpSection> createState() => _NextUpSectionState();
}

class _NextUpSectionState extends State<NextUpSection> {
  bool _all = false;

  /// The narrowest a card gets before the cards take one column fewer.
  static const _cardWidth = 260.0;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final next = widget.next;
    final hidden = (next?.items.length ?? 0) - NextUpSection.shown;
    return Column(
      key: const Key('next-up'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Next up', style: FuzzText.title.copyWith(color: c.textPrimary)),
        const SizedBox(height: FuzzSpace.sm),
        switch (next) {
          null when widget.loading => const FuzzListCard(
              children: [
                Padding(
                  padding: EdgeInsets.all(FuzzSpace.lg),
                  child: Center(
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                ),
              ],
            ),
          null => _note(
              context,
              'Could not read what to do next.',
              action: widget.onRetry == null
                  ? null
                  : TextButton(
                      key: const Key('next-retry'),
                      onPressed: widget.onRetry,
                      child: const Text('Try again'),
                    ),
            ),
          NextUp(items: []) when widget.scanning => _note(
              context,
              'Forms to test show up here once the scan is done.',
              key: const Key('next-scanning'),
            ),
          NextUp(items: []) => _note(
              context,
              'Nothing waiting: no findings, captures to review, or untested '
              'forms.',
              key: const Key('next-empty'),
            ),
          final next => _cards(next),
        },
        if (hidden > 0)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('next-more'),
              onPressed: () => setState(() => _all = !_all),
              child: Text(_all ? 'Show fewer' : 'Show $hidden more'),
            ),
          ),
      ],
    );
  }

  Widget _note(BuildContext context, String text, {Key? key, Widget? action}) => FuzzListCard(
        key: key,
        children: [
          Padding(
            padding: const EdgeInsets.all(FuzzSpace.lg),
            child: Row(children: [
              Expanded(
                child: Text(
                  text,
                  style: FuzzText.body.copyWith(color: context.fuzz.textSecondary),
                ),
              ),
              ?action,
            ]),
          ),
        ],
      );

  /// Up to three cards to a row; the cards of a row are as tall as its
  /// tallest.
  Widget _cards(NextUp next) => LayoutBuilder(builder: (context, box) {
        const gap = FuzzSpace.lg;
        final columns = ((box.maxWidth + gap) / (_cardWidth + gap)).floor().clamp(1, 3);
        final tests = {for (final t in next.tests) t.path: t};
        final items = _all ? next.items : next.items.take(NextUpSection.shown).toList();
        final lead =
            widget.leadWithForm ? items.indexWhere((i) => i.action == 'test-form') : -1;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var start = 0; start < items.length; start += columns) ...[
              if (start > 0) const SizedBox(height: gap),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = start; i < start + columns; i++) ...[
                      if (i > start) const SizedBox(width: gap),
                      Expanded(
                        child: i < items.length
                            ? _ItemCard(
                                index: i,
                                item: items[i],
                                ranAt: tests[items[i].test]?.ranAt,
                                page: widget.pages[_pageOf(items[i], tests[items[i].test])],
                                filled: i == lead,
                                onAction: () => widget.onAction(items[i]),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      });
}

/// The page an item is about: its form's, the first its test visits, or the
/// first that needs a login.
String? _pageOf(NextUpItem item, ProjectTestFacts? test) =>
    item.page ?? test?.pages.firstOrNull ?? item.pageUrls.firstOrNull;

/// The button label for an item's action.
String nextActionLabel(NextUpItem item) => switch (item.action) {
  'open-report' => item.kind == 'review' ? 'Review' : 'Open results',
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

String _kindLabel(String kind) => switch (kind) {
  'findings' => 'Findings',
  'review' => 'Visual changes',
  'untested-form' => 'Form without a test',
  'login' => 'Login',
  'never-run' => 'Never run',
  _ => 'To do',
};

class _ItemCard extends StatelessWidget {
  const _ItemCard({
    required this.index,
    required this.item,
    required this.ranAt,
    required this.page,
    required this.filled,
    required this.onAction,
  });

  final ScannedPage? page;

  /// Whether its button is the screen's filled one.
  final bool filled;

  final int index;
  final NextUpItem item;

  /// When the item's test last ran, if it is about one that has.
  final DateTime? ranAt;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final color = switch (item.kind) {
      'findings' => c.dangerText,
      'review' => c.warningText,
      _ => c.textPrimary,
    };
    final about = [
      _kindLabel(item.kind),
      if (ranAt case final at?) agoLabel(at, DateTime.now()),
    ].join(' · ');
    final buttonKey = Key('next-action-$index');
    final label = Text(nextActionLabel(item));
    return Container(
      key: Key('next-item-$index'),
      padding: const EdgeInsets.fromLTRB(FuzzSpace.lg, FuzzSpace.lg, FuzzSpace.lg, FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(_icon(item.kind), size: 16, color: c.textMuted),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            about,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: FuzzText.caption.copyWith(color: c.textMuted),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(item.title, style: FuzzText.title.copyWith(color: color)),
                  ],
                ),
              ),
              const SizedBox(width: FuzzSpace.md),
              PageThumb(
                picture: page?.picture,
                icon: item.kind == 'login' ? Icons.lock_outline : placeholderIcon(page),
                width: 88,
              ),
            ],
          ),
          const SizedBox(height: FuzzSpace.md),
          const Spacer(),
          filled
              ? FilledButton(
                  key: buttonKey,
                  style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: onAction,
                  child: label,
                )
              : OutlinedButton(
                  key: buttonKey,
                  style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: onAction,
                  child: label,
                ),
        ],
      ),
    );
  }
}

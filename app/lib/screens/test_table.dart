import 'package:flutter/material.dart';

import '../api/client.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_verdicts.dart';
import '../theme/fuzzmark_widgets.dart';
import 'page_thumb.dart';
import 'paths.dart';
import 'project_sidebar.dart';

/// What a test is, in words: `Form · 15 variants`, `Journey · 7 captures`.
String testKindLabel(ProjectTestFacts test) {
  String some(int n, String one) => n == 1 ? '1 $one' : '$n ${one}s';
  final kind = switch (test.kind) { 'journey' => 'Journey', 'form' => 'Form', _ => 'Page' };
  if (test.variants > 0) return '$kind · ${some(test.variants, 'variant')}';
  if (test.journey) return '$kind · ${some(test.captures, 'capture')}';
  return kind;
}

/// A latest run as badges: what went wrong first, then what waits; one green
/// badge when there is neither.
List<Widget> resultBadges(BuildContext context, TestRunSummary r) {
  String some(int n, String one, [String? many]) => n == 1 ? '1 $one' : '$n ${many ?? '${one}s'}';
  final badges = [
    if (r.security > 0)
      VerdictBadge.outcome(context, 'script-executed', text: some(r.security, 'security finding')),
    if (r.findings > 0)
      VerdictBadge.outcome(context, 'accepted-invalid', text: some(r.findings, 'value mishandled', 'values mishandled')),
    if (r.failedChecks > 0)
      VerdictBadge.outcome(context, 'assertion-failed', text: some(r.failedChecks, 'failed check')),
    if (r.stopped > 0) VerdictBadge.outcome(context, 'stopped', text: '${r.stopped} stopped early'),
    if (r.review > 0)
      VerdictBadge.visual(context, 'content-change', text: '${r.review} to review'),
    if (r.unchecked > 0)
      VerdictBadge.outcome(context, 'undetermined', text: '${r.unchecked} not compared yet'),
    if (r.skipped > 0) VerdictBadge.outcome(context, 'undetermined', text: '${r.skipped} not run'),
  ];
  return badges.isEmpty ? [VerdictBadge.visual(context, 'pass', text: 'All pass')] : badges;
}

/// How a test's latest run went, or why there is nothing to say; empty until
/// the engine's answer is [known]. With [worstOnly], the first badge alone.
Widget latestResult(BuildContext context, ProjectTestFacts? test,
    {required bool known, bool worstOnly = false}) {
  final c = context.fuzz;
  Widget note(String text) => Text(text, style: FuzzText.label.copyWith(color: c.textMuted));
  if (test == null) return known ? note('Its file can\'t be read') : const SizedBox.shrink();
  if (test.ranAt == null) return note('Never run');
  return switch (test.result) {
    final r? when worstOnly => resultBadges(context, r).first,
    final r? => Wrap(spacing: 6, runSpacing: 4, children: resultBadges(context, r)),
    null => const SizedBox.shrink(),
  };
}

/// Tests with their kind, latest result, and when they ran. Overview, Tests,
/// Journeys, Runs, and a page's screen all list theirs this way.
class TestTable extends StatelessWidget {
  const TestTable({
    super.key,
    required this.tests,
    required this.facts,
    required this.onOpen,
    this.onRun,
    this.onEdit,
    this.pages,
  });

  /// Project-relative paths, in the order to show.
  final List<String> tests;

  /// What the engine says of each test; null until it has answered. A test
  /// it leaves out then has a file that can't be read.
  final List<ProjectTestFacts>? facts;

  /// Opens a test's results.
  final ValueChanged<String> onOpen;

  /// Opens a test's results ready to run; without it the rows have no Run
  /// button.
  final ValueChanged<String>? onRun;

  /// Opens a test in its builder; without it the rows have no Edit button.
  final ValueChanged<String>? onEdit;

  /// The scan's pages: with them each test shows the pages it goes through,
  /// in a column of their own or, where there is no room, under its name.
  final PagesByUrl? pages;

  static const _whenWidth = 116.0;

  /// Below this the pages join the kind, under the name.
  static const _pagesColumn = 800.0;
  static const _actionWidth = 84.0;
  static const _editWidth = 36.0;

  /// Below this the time joins the kind, under the name.
  static const _narrow = 560.0;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final byPath = {for (final f in facts ?? const <ProjectTestFacts>[]) f.path: f};
    final now = DateTime.now();
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= _narrow;
      final column = pages != null && box.maxWidth >= _pagesColumn;
      Widget? trail(ProjectTestFacts? test) => switch ((pages, test)) {
            (final pages?, ProjectTestFacts(pages: final urls)) when urls.isNotEmpty =>
              PageTrail(urls: urls, pages: pages),
            _ => null,
          };
      Widget row(Widget test, Widget? visits, Widget result, Widget when, Widget action) =>
          Row(children: [
            Expanded(flex: 5, child: test),
            if (column) ...[
              const SizedBox(width: FuzzSpace.md),
              SizedBox(
                width: PageTrail.fullWidth,
                child: Align(alignment: Alignment.centerLeft, child: visits),
              ),
            ],
            const SizedBox(width: FuzzSpace.md),
            Expanded(flex: 4, child: result),
            if (wide) ...[
              const SizedBox(width: FuzzSpace.md),
              SizedBox(width: _whenWidth, child: when),
            ],
            const SizedBox(width: FuzzSpace.sm),
            SizedBox(
              width: (onRun == null ? 18 : _actionWidth) + (onEdit == null ? 0 : _editWidth),
              child: Align(alignment: Alignment.centerRight, child: action),
            ),
          ]);
      Widget head(String text) => Text(text, style: FuzzText.caption.copyWith(color: c.textMuted));
      return FuzzListCard(children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: FuzzSpace.lg, vertical: FuzzSpace.sm),
          child: row(head('Test'), head('Pages it visits'), head('Latest result'), head('Last run'), const SizedBox.shrink()),
        ),
        for (final path in tests)
          InkWell(
            key: Key('test-$path'),
            onTap: () => onOpen(path),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: FuzzSpace.lg, vertical: 10),
              child: row(
                _name(context, path, byPath[path], wide ? null : now,
                    column ? null : trail(byPath[path])),
                trail(byPath[path]),
                latestResult(context, byPath[path], known: facts != null),
                Text(
                  switch (byPath[path]?.ranAt) { final at? => agoLabel(at, now), null => '' },
                  style: FuzzText.label.copyWith(color: c.textSecondary),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (onEdit case final edit? when byPath.containsKey(path))
                      IconButton(
                        key: Key('edit-$path'),
                        tooltip: 'Edit',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(width: _editWidth, height: 32),
                        icon: Icon(Icons.edit_outlined, size: 16, color: c.textSecondary),
                        onPressed: () => edit(path),
                      ),
                    if (onRun case final run?)
                      Flexible(
                        child: OutlinedButton(
                          key: Key('run-$path'),
                          style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                          onPressed: () => run(path),
                          child: const Text('Run…'),
                        ),
                      )
                    else
                      Icon(Icons.chevron_right, size: 18, color: c.textMuted),
                  ],
                ),
              ),
            ),
          ),
      ]);
    });
  }

  Widget _name(BuildContext context, String path, ProjectTestFacts? test, DateTime? now,
      Widget? trail) {
    final c = context.fuzz;
    final under = [
      if (test != null) testKindLabel(test),
      if (test?.ranAt case final at? when now != null) agoLabel(at, now),
    ].join(' · ');
    final name = Tooltip(
      message: path,
      waitDuration: const Duration(milliseconds: 600),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            test?.name ?? testNameOf(path),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: FuzzText.heading.copyWith(color: c.textPrimary),
          ),
          if (under.isNotEmpty)
            Text(
              under,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: FuzzText.caption.copyWith(color: c.textMuted),
            ),
        ],
      ),
    );
    if (trail == null) return name;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        name,
        const SizedBox(height: 6),
        FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: trail),
      ],
    );
  }

}

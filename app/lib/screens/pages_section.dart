import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api/client.dart';
import '../state/page_tree.dart';
import '../theme/fuzzmark_tokens.dart';
import 'project_sidebar.dart';

/// Past this depth pages stop indenting, so their titles keep their room.
const _maxIndentLevel = 6;
const _indent = 20.0;

/// The saved scan as a tree: each page with its form field and link counts,
/// the marks of what to do next there, and, under it, the tests that visit
/// it. Clicking a page opens it; its menu removes it from the tree. A page
/// no link led to is tagged with how it was found: "added" or "sitemap".
class PagesSection extends StatelessWidget {
  const PagesSection({
    super.key,
    required this.pages,
    required this.onOpenPage,
    required this.onRunTest,
    this.onRemovePage,
    this.removedPages = const [],
    this.onRestorePages,
    this.onAddPage,
    this.marks = const {},
  });

  final List<ScannedPage> pages;

  /// Adds a page by its address; null while that can't be done.
  final VoidCallback? onAddPage;

  /// What to do next on each page, by URL, as `/api/projects/next` marks it.
  final Map<String, List<String>> marks;
  final ValueChanged<ScannedPage> onOpenPage;
  final ValueChanged<String> onRunTest;
  final ValueChanged<ScannedPage>? onRemovePage;

  /// Pages the user removed, which the tree and later scans leave out.
  final List<String> removedPages;
  final VoidCallback? onRestorePages;

  String _summary() {
    final total = pages.length == 1 ? '1 page' : '${pages.length} pages';
    if (pages.every((p) => p.fieldCount == null)) {
      return '$total · re-scan to see which have form fields';
    }
    final withFields = pages.where((p) => (p.fieldCount ?? 0) > 0).length;
    return '$total · $withFields with form fields';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Pages', style: FuzzText.title.copyWith(color: c.textPrimary)),
        const SizedBox(height: 2),
        Row(children: [
          Flexible(
            child: Text(_summary(), style: FuzzText.caption.copyWith(color: c.textMuted)),
          ),
          if (removedPages.isNotEmpty) ...[
            Text(
              ' · ${removedPages.length} removed',
              style: FuzzText.caption.copyWith(color: c.textMuted),
            ),
            if (onRestorePages != null)
              TextButton(
                key: const Key('restore-pages'),
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: onRestorePages,
                child: const Text('Restore…'),
              ),
          ],
          const Spacer(),
          TextButton.icon(
            key: const Key('add-page'),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            onPressed: onAddPage,
            icon: const Icon(Icons.add_link, size: 16),
            label: const Text('Add a page'),
          ),
        ]),
        const SizedBox(height: FuzzSpace.sm),
        if (pages.isNotEmpty)
          _Card(children: [
            for (final (:page, :level) in buildPageTree(pages))
              _PageRow(
                page: page,
                level: level,
                marks: marks[page.url] ?? const [],
                onOpen: () => onOpenPage(page),
                onRunTest: onRunTest,
                onRemove: onRemovePage == null ? null : () => onRemovePage!(page),
              ),
          ]),
      ],
    );
  }
}

/// Journeys the saved scan suggests. Opening one walks its steps in the
/// journey builder before anything is saved.
class JourneyIdeasSection extends StatelessWidget {
  const JourneyIdeasSection({super.key, required this.ideas, required this.onOpenIdea});

  final List<JourneyIdea> ideas;
  final ValueChanged<JourneyIdea> onOpenIdea;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Journey ideas', style: FuzzText.title.copyWith(color: c.textPrimary)),
        const SizedBox(height: 2),
        Text(
          'From the scan: open one to walk it, then save it as a test.',
          style: FuzzText.caption.copyWith(color: c.textMuted),
        ),
        const SizedBox(height: FuzzSpace.sm),
        _Card(children: [
          for (final idea in ideas)
            InkWell(
              key: Key('idea-${idea.name}'),
              onTap: () => onOpenIdea(idea),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(FuzzSpace.md, 10, FuzzSpace.sm, 10),
                child: Row(children: [
                  Icon(idea.testsForm ? Icons.edit_note : Icons.route,
                      size: 18, color: c.textSecondary),
                  const SizedBox(width: FuzzSpace.sm),
                  Expanded(
                    child: Tooltip(
                      message: idea.page,
                      waitDuration: const Duration(milliseconds: 600),
                      child: Text(
                        idea.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: FuzzText.body.copyWith(color: c.textPrimary),
                      ),
                    ),
                  ),
                  Text(
                    idea.testsForm ? 'form' : 'list',
                    style: FuzzText.caption.copyWith(color: c.textMuted),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right, size: 18, color: c.textMuted),
                ]),
              ),
            ),
        ]),
      ],
    );
  }
}

/// Tests as a plain list, for the ones no scanned page can show.
class TestsSection extends StatelessWidget {
  const TestsSection({
    super.key,
    this.title,
    required this.tests,
    required this.onRunTest,
    this.note,
  });

  final String? title;
  final String? note;
  final List<String> tests;
  final ValueChanged<String> onRunTest;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title case final title?)
          Text(title, style: FuzzText.title.copyWith(color: c.textPrimary)),
        if (note case final note?) ...[
          const SizedBox(height: 2),
          Text(note, style: FuzzText.caption.copyWith(color: c.textMuted)),
        ],
        if (title != null || note != null) const SizedBox(height: FuzzSpace.sm),
        _Card(children: [
          for (final t in tests)
            Padding(
              padding: const EdgeInsets.symmetric(
                  horizontal: FuzzSpace.md, vertical: 4),
              child: _TestRow(test: t, onRun: () => onRunTest(t)),
            ),
        ]),
      ],
    );
  }
}

/// Each test's latest run, opening its report.
class RunsSection extends StatelessWidget {
  const RunsSection({super.key, required this.runs, required this.onOpen});

  final List<ProjectTestFacts> runs;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final now = DateTime.now();
    return _Card(children: [
      for (final run in runs)
        InkWell(
          key: Key('run-${run.path}'),
          onTap: () => onOpen(run.path),
          child: Padding(
            padding: const EdgeInsets.all(FuzzSpace.md),
            child: Row(children: [
              Expanded(
                child: Text(run.name,
                    overflow: TextOverflow.ellipsis,
                    style: FuzzText.heading.copyWith(color: c.textPrimary)),
              ),
              if (run.attention) ...[
                const SizedBox(width: FuzzSpace.sm),
                Text('something to look at',
                    style: FuzzText.label.copyWith(color: c.dangerText)),
              ],
              const SizedBox(width: FuzzSpace.lg),
              Text(agoLabel(run.ranAt!, now),
                  style: FuzzText.label.copyWith(color: c.textMuted)),
              const SizedBox(width: FuzzSpace.sm),
              Icon(Icons.chevron_right, size: 16, color: c.textMuted),
            ]),
          ),
        ),
    ]);
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Container(
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Material(
        type: MaterialType.transparency,
        clipBehavior: Clip.antiAlias,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, child) in children.indexed) ...[
              if (i > 0) Divider(height: 1, color: c.border),
              child,
            ],
          ],
        ),
      ),
    );
  }
}

class _PageRow extends StatelessWidget {
  const _PageRow({
    required this.page,
    required this.level,
    required this.onOpen,
    required this.onRunTest,
    this.onRemove,
    this.marks = const [],
  });

  final ScannedPage page;
  final int level;
  final List<String> marks;
  final VoidCallback onOpen;
  final ValueChanged<String> onRunTest;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final left = FuzzSpace.md + _indent * math.min(level, _maxIndentLevel);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: onOpen,
          child: Padding(
            padding: EdgeInsets.fromLTRB(left, 10, FuzzSpace.sm, 10),
            child: Row(children: [
              if (level > 0) ...[
                Icon(Icons.subdirectory_arrow_right,
                    size: 14, color: c.textMuted),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Tooltip(
                  message: page.url,
                  waitDuration: const Duration(milliseconds: 600),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        page.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: FuzzText.body.copyWith(color: c.textPrimary),
                      ),
                      if (page.label != page.path)
                        Text(
                          page.path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: FuzzText.mono.copyWith(color: c.textMuted),
                        ),
                    ],
                  ),
                ),
              ),
              if (_source(context) case final tag?) ...[
                const SizedBox(width: 6),
                tag,
              ],
              for (final mark in marks)
                if (_mark(context, mark) case final icon?) ...[
                  const SizedBox(width: 6),
                  icon,
                ],
              if (_status(context) case final status?) ...[
                const SizedBox(width: FuzzSpace.sm),
                status,
              ],
              if (page.linkCount case final links? when page.isReachable) ...[
                const SizedBox(width: FuzzSpace.sm),
                SizedBox(
                  width: 60,
                  child: Text(
                    links == 1 ? '1 link' : '$links links',
                    textAlign: TextAlign.right,
                    style: FuzzText.caption.copyWith(color: c.textMuted),
                  ),
                ),
              ],
              if (onRemove != null)
                PopupMenuButton<String>(
                  key: Key('page-menu-${page.url}'),
                  tooltip: 'More',
                  icon: Icon(Icons.more_vert, size: 18, color: c.textMuted),
                  onSelected: (_) => onRemove!(),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'remove', child: Text('Remove from the tree')),
                  ],
                )
              else ...[
                const SizedBox(width: 4),
                Icon(Icons.chevron_right, size: 18, color: c.textMuted),
              ],
            ]),
          ),
        ),
        if (page.tests.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(left, 0, FuzzSpace.md, 6),
            child: Column(children: [
              for (final t in page.tests)
                _TestRow(test: t, onRun: () => onRunTest(t)),
            ]),
          ),
      ],
    );
  }

  /// How the scan found a page no link led to; null for a page reached by
  /// links, or a source this app does not know.
  Widget? _source(BuildContext context) {
    final c = context.fuzz;
    final tip = switch (page.source) {
      'added' => 'You added this page; every scan visits it',
      'sitemap' => 'Found in the site\'s sitemap; no scanned page links to it',
      _ => null,
    };
    if (tip == null) return null;
    return Tooltip(
      message: tip,
      child: Container(
        key: Key('source-${page.source}-${page.url}'),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          border: Border.all(color: c.border),
          borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
        ),
        child: Text(page.source!, style: FuzzText.caption.copyWith(color: c.textSecondary)),
      ),
    );
  }

  /// The icon for one of the page's marks; null for a mark this app does
  /// not know.
  Widget? _mark(BuildContext context, String mark) {
    final c = context.fuzz;
    final (icon, color, tip) = switch (mark) {
      'finding' => (Icons.bug_report_outlined, c.dangerText, 'A test on this page has findings'),
      'review' => (Icons.compare_outlined, c.warningText, 'A test on this page has captures to review'),
      'untested-form' => (Icons.error_outline, c.warningText, 'A form here that no test submits'),
      'login' => (Icons.lock_outline, c.textSecondary, 'Needs a login'),
      _ => (null, null, null),
    };
    if (icon == null) return null;
    return Tooltip(
      message: tip!,
      child: Icon(icon, key: Key('mark-$mark-${page.url}'), size: 16, color: color),
    );
  }

  /// The field count, or why there is none; null for a page from a scan that
  /// did not count fields.
  Widget? _status(BuildContext context) {
    final c = context.fuzz;
    Widget note(String text) =>
        Text(text, style: FuzzText.caption.copyWith(color: c.textMuted));
    if (page.access == 'login-required') return note('needs a login');
    if (page.access == 'access-denied') return note('access denied');
    return switch (page.fieldCount) {
      null => null,
      0 => note('no fields'),
      final n => Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: c.accentBg,
            borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
          ),
          child: Text(
            n == 1 ? '1 field' : '$n fields',
            style: FuzzText.caption
                .copyWith(color: c.accentText, fontWeight: FontWeight.w500),
          ),
        ),
    };
  }
}

class _TestRow extends StatelessWidget {
  const _TestRow({required this.test, required this.onRun});

  final String test;
  final VoidCallback onRun;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: onRun,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Icon(Icons.description_outlined,
                      size: 16, color: c.textSecondary),
                  const SizedBox(width: FuzzSpace.sm),
                  Expanded(
                    child: Text(
                      test,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: FuzzText.mono.copyWith(color: c.textPrimary),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: 'Run test',
          visualDensity: VisualDensity.compact,
          icon: Icon(Icons.play_arrow, color: c.accentText),
          onPressed: onRun,
        ),
      ],
    );
  }
}

/// Lists the pages the user removed; pops with the ones to put back.
class RemovedPagesDialog extends StatefulWidget {
  const RemovedPagesDialog({super.key, required this.urls});

  final List<String> urls;

  @override
  State<RemovedPagesDialog> createState() => _RemovedPagesDialogState();
}

class _RemovedPagesDialogState extends State<RemovedPagesDialog> {
  final _picked = <String>{};

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return AlertDialog(
      title: const Text('Removed pages'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Scans skip these pages and the links on them. A restored page '
              'shows again if the saved scan has it, or after the next scan.',
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
            const SizedBox(height: FuzzSpace.sm),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final url in widget.urls)
                    CheckboxListTile(
                      key: Key('removed-$url'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _picked.contains(url),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          _picked.add(url);
                        } else {
                          _picked.remove(url);
                        }
                      }),
                      title: Text(url, style: FuzzText.mono.copyWith(color: c.textPrimary)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('restore-go'),
          onPressed: _picked.isEmpty
              ? null
              : () => Navigator.of(context).pop(widget.urls.where(_picked.contains).toList()),
          child: Text(_picked.length > 1 ? 'Restore ${_picked.length} pages' : 'Restore'),
        ),
      ],
    );
  }
}

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/errors.dart';
import '../state/page_tree.dart';
import '../state/pages_view.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';
import 'enter_submits.dart';
import 'page_thumb.dart';
import 'paths.dart';
import 'project_frame.dart';
import 'test_table.dart';

/// Past this depth pages stop indenting, so their titles keep their room.
const _maxIndentLevel = 6;
const _indent = 20.0;

/// The saved scan as a tree: each page with its form field and link counts,
/// the marks of what to do next there, and, under it, the tests that visit
/// it. Clicking a page opens it; its menu removes it from the tree. A page
/// no link led to is tagged with how it was found: "added" or "sitemap".
/// The same pages also show as a grid of pictures, without their tests; the
/// user's choice of the two is remembered. A site with many pages can be
/// searched, and narrowed to the pages with form fields.
class PagesSection extends ConsumerStatefulWidget {
  const PagesSection({
    super.key,
    required this.pages,
    required this.onOpenPage,
    required this.onOpenTest,
    required this.onRunTest,
    this.facts,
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

  /// What the engine says of each test; null until it has answered.
  final List<ProjectTestFacts>? facts;

  /// Opens a test's results: its latest run, when it has one.
  final ValueChanged<String> onOpenTest;

  /// Opens a test's results ready to run.
  final ValueChanged<String> onRunTest;
  final ValueChanged<ScannedPage>? onRemovePage;

  /// Pages the user removed, which the tree and later scans leave out.
  final List<String> removedPages;
  final VoidCallback? onRestorePages;

  /// From this many pages on there is a search: fewer are seen at a glance.
  static const searchFrom = 8;

  @override
  ConsumerState<PagesSection> createState() => _PagesSectionState();
}

class _PagesSectionState extends ConsumerState<PagesSection> {
  final _query = TextEditingController();
  bool _formsOnly = false;

  List<ScannedPage> get pages => widget.pages;

  bool get _narrowed => _formsOnly || _query.text.trim().isNotEmpty;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _showAll() => setState(() {
        _query.clear();
        _formsOnly = false;
      });

  /// The pages the search and the filter leave, in the scan's order.
  List<ScannedPage> get _shown {
    final query = _query.text.trim().toLowerCase();
    return [
      for (final p in pages)
        if ((!_formsOnly || (p.fieldCount ?? 0) > 0) &&
            (p.label.toLowerCase().contains(query) || p.url.toLowerCase().contains(query)))
          p,
    ];
  }

  String _summary(int shown) {
    if (pages.isEmpty) return 'No pages';
    if (_narrowed) return '$shown of ${pages.length} pages';
    final total = pages.length == 1 ? '1 page' : '${pages.length} pages';
    final failed = pages.where((p) => p.failed).length;
    final errors = failed == 0 ? '' : ' · $failed with an error';
    if (pages.every((p) => p.fieldCount == null && !p.failed)) {
      return '$total · re-scan to see which have form fields';
    }
    final withFields = pages.where((p) => (p.fieldCount ?? 0) > 0).length;
    return '$total · $withFields with form fields$errors';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final view = ref.watch(pagesViewProvider);
    final removedPages = widget.removedPages;
    final onRestorePages = widget.onRestorePages;
    final shown = _shown;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ScreenHeader(title: 'Pages', actions: [
          if (pages.isEmpty)
            OutlinedButton.icon(
              key: const Key('add-page'),
              onPressed: widget.onAddPage,
              icon: const Icon(Icons.add_link, size: 18),
              label: const Text('Add a page'),
            )
          else
            FilledButton.icon(
              key: const Key('add-page'),
              onPressed: widget.onAddPage,
              icon: const Icon(Icons.add_link, size: 18),
              label: const Text('Add a page'),
            ),
        ]),
        const SizedBox(height: FuzzSpace.sm),
        Row(children: [
          Expanded(
            child: Row(children: [
              Flexible(
                child: Text(_summary(shown.length), style: FuzzText.caption.copyWith(color: c.textMuted)),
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
            ]),
          ),
          const SizedBox(width: FuzzSpace.sm),
          SegmentedButton<PagesView>(
            key: const Key('pages-view'),
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.all(FuzzSpace.controlRadius),
              ),
            ),
            segments: const [
              ButtonSegment(value: PagesView.tree, label: Text('Tree')),
              ButtonSegment(value: PagesView.grid, label: Text('Grid')),
            ],
            selected: {view},
            onSelectionChanged: (v) => ref.read(pagesViewProvider.notifier).set(v.single),
          ),
        ]),
        const SizedBox(height: FuzzSpace.sm),
        if (pages.length >= PagesSection.searchFrom || _narrowed) ...[
          _search(c),
          const SizedBox(height: FuzzSpace.sm),
        ],
        if (pages.isEmpty)
          FuzzStateCard(
            kind: FuzzStateKind.empty,
            title: 'Every page is removed',
            message: 'Scans skip removed pages. Restore the ones you want to test.',
            actionLabel: 'Restore…',
            onAction: onRestorePages,
          )
        else if (shown.isEmpty)
          Row(key: const Key('no-page-matches'), children: [
            Flexible(
              child: Text(
                _query.text.trim().isEmpty
                    ? 'The scan found no form fields on these pages.'
                    : _formsOnly
                        ? 'No page with form fields matches "${_query.text.trim()}".'
                        : 'No page matches "${_query.text.trim()}".',
                style: FuzzText.body.copyWith(color: c.textSecondary),
              ),
            ),
            TextButton(onPressed: _showAll, child: const Text('Show all pages')),
          ])
        else if (view == PagesView.grid)
          _grid(shown)
        else
          FuzzListCard(children: [
            for (final (:page, :level) in buildPageTree(shown))
              _PageRow(
                page: page,
                level: level,
                marks: widget.marks[page.url] ?? const [],
                facts: widget.facts,
                onOpen: () => widget.onOpenPage(page),
                onOpenTest: widget.onOpenTest,
                onRunTest: widget.onRunTest,
                onRemove: _removeOf(page),
              ),
          ]),
      ],
    );
  }

  VoidCallback? _removeOf(ScannedPage page) {
    final remove = widget.onRemovePage;
    return remove == null ? null : () => remove(page);
  }

  Widget _search(FuzzColors c) => Row(children: [
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: TextField(
              key: const Key('pages-query'),
              controller: _query,
              autocorrect: false,
              style: FuzzText.body.copyWith(color: c.textPrimary),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Find a page by its title or address',
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: _query.text.isEmpty
                    ? null
                    : IconButton(
                        key: const Key('pages-query-clear'),
                        tooltip: 'Clear',
                        icon: const Icon(Icons.close, size: 16),
                        onPressed: () => setState(_query.clear),
                      ),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
        ),
        const SizedBox(width: FuzzSpace.md),
        FilterChip(
          key: const Key('pages-forms-only'),
          label: const Text('With form fields'),
          selected: _formsOnly,
          onSelected: (v) => setState(() => _formsOnly = v),
        ),
      ]);

  /// The narrowest a card gets before the grid takes one column fewer.
  static const _cardWidth = 220.0;

  /// The pages in the tree's order, up to four to a row.
  Widget _grid(List<ScannedPage> shown) => LayoutBuilder(builder: (context, box) {
        const gap = FuzzSpace.lg;
        final columns = ((box.maxWidth + gap) / (_cardWidth + gap)).floor().clamp(1, 4);
        final width = ((box.maxWidth - gap * (columns - 1)) / columns).floorToDouble();
        return Wrap(
          key: const Key('pages-grid'),
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final (:page, level: _) in buildPageTree(shown))
              SizedBox(
                width: width,
                child: _PageCard(
                  page: page,
                  marks: widget.marks[page.url] ?? const [],
                  onOpen: () => widget.onOpenPage(page),
                  onRemove: _removeOf(page),
                ),
              ),
          ],
        );
      });
}

/// Journeys the saved scan suggests. Opening one walks its steps in the
/// journey builder before anything is saved.
class JourneyIdeasSection extends StatelessWidget {
  const JourneyIdeasSection({
    super.key,
    required this.ideas,
    required this.onOpenIdea,
    this.pages = const {},
  });

  /// The scan's pages, for the picture of the page each idea is for.
  final PagesByUrl pages;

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
        FuzzListCard(children: [
          for (final idea in ideas)
            InkWell(
              key: Key('idea-${idea.name}'),
              onTap: () => onOpenIdea(idea),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(FuzzSpace.md, 10, FuzzSpace.sm, 10),
                child: Row(children: [
                  PageThumb(
                    picture: pages[idea.page]?.picture,
                    icon: placeholderIcon(pages[idea.page]),
                    width: 52,
                  ),
                  const SizedBox(width: FuzzSpace.md),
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
                    idea.testsForm ? 'tests a form' : 'opens a list',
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

class _PageRow extends StatelessWidget {
  const _PageRow({
    required this.page,
    required this.level,
    required this.onOpen,
    required this.onOpenTest,
    required this.onRunTest,
    this.facts,
    this.onRemove,
    this.marks = const [],
  });

  final ScannedPage page;
  final int level;
  final List<String> marks;
  final VoidCallback onOpen;
  final List<ProjectTestFacts>? facts;
  final ValueChanged<String> onOpenTest;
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
              PagePeek(url: page.url, page: page, width: 52),
              const SizedBox(width: FuzzSpace.md),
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
              if (_sourceTag(context, page) case final tag?) ...[
                const SizedBox(width: 6),
                tag,
              ],
              for (final mark in marks)
                if (_markIcon(context, page, mark) case final icon?) ...[
                  const SizedBox(width: 6),
                  icon,
                ],
              if (_statusOf(context, page) case final status?) ...[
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
                _PageMenu(page: page, onRemove: onRemove!)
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
                _TestRow(
                  path: t,
                  test: facts?.where((f) => f.path == t).firstOrNull,
                  known: facts != null,
                  onOpen: () => onOpenTest(t),
                  onRun: () => onRunTest(t),
                ),
            ]),
          ),
      ],
    );
  }
}

/// How the scan found a page no link led to; null for a page reached by
/// links, or a source this app does not know.
Widget? _sourceTag(BuildContext context, ScannedPage page) {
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
Widget? _markIcon(BuildContext context, ScannedPage page, String mark) {
  final c = context.fuzz;
  final (icon, color, tip) = switch (mark) {
    'finding' => (Icons.bug_report_outlined, c.dangerText, 'A test on this page has findings'),
    'review' => (Icons.compare_outlined, c.warningText, 'A test on this page has captures to review'),
    'untested-form' => (Icons.edit_note, c.textSecondary, 'A form here that no test submits yet'),
    'login' => (Icons.lock_outline, c.textSecondary, 'Needs a login'),
    _ => (null, null, null),
  };
  if (icon == null) return null;
  return Tooltip(
    message: tip!,
    child: Icon(icon, key: Key('mark-$mark-${page.url}'), size: 16, color: color),
  );
}

/// The field count, or why there is none: a login, a refusal, or that the
/// page didn't load; null for a page from a scan that did not count fields.
Widget? _statusOf(BuildContext context, ScannedPage page) {
  final c = context.fuzz;
  Widget note(String text) =>
      Text(text, style: FuzzText.caption.copyWith(color: c.textMuted));
  if (page.access == 'login-required') return note('needs a login');
  if (page.access == 'access-denied') return note('access denied');
  Widget error(String text, String why) => Tooltip(
        message: why,
        child: Text(
          text,
          key: Key('page-error-${page.url}'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: FuzzText.caption.copyWith(color: c.warningText),
        ),
      );
  if (page.error case final why?) return error('didn\'t open', plainError(why));
  if (page.status case final status?) {
    return error('error $status', 'The site answered this page with an error ($status)');
  }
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

class _PageMenu extends StatelessWidget {
  const _PageMenu({required this.page, required this.onRemove});

  final ScannedPage page;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        key: Key('page-menu-${page.url}'),
        tooltip: 'More',
        icon: Icon(Icons.more_vert, size: 18, color: context.fuzz.textMuted),
        onSelected: (_) => onRemove(),
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'remove', child: Text('Remove from the tree')),
        ],
      );
}

/// A page in the grid: its picture, title, and path, then its form badge,
/// its marks, and how it was found.
class _PageCard extends StatelessWidget {
  const _PageCard({
    required this.page,
    required this.marks,
    required this.onOpen,
    this.onRemove,
  });

  final ScannedPage page;
  final List<String> marks;
  final VoidCallback onOpen;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return FuzzListCard(
      key: Key('page-card-${page.url}'),
      children: [
        InkWell(
          onTap: onOpen,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageThumb(
                picture: page.picture,
                icon: placeholderIcon(page),
                radius: 0,
                framed: false,
              ),
              Divider(height: 1, color: c.border),
              Padding(
                padding: const EdgeInsets.fromLTRB(FuzzSpace.md, 10, 4, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      page.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: FuzzText.heading.copyWith(color: c.textPrimary),
                    ),
                    Text(
                      page.path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: FuzzText.mono.copyWith(color: c.textMuted),
                    ),
                    SizedBox(
                      height: 40,
                      child: Row(children: [
                        Expanded(
                          child: ClipRect(
                            child: Row(children: [
                              if (_statusOf(context, page) case final status?)
                                Flexible(child: status),
                              if (_sourceTag(context, page) case final tag?) ...[
                                const SizedBox(width: 6),
                                tag,
                              ],
                              for (final mark in marks)
                                if (_markIcon(context, page, mark) case final icon?) ...[
                                  const SizedBox(width: 6),
                                  icon,
                                ],
                            ]),
                          ),
                        ),
                        if (onRemove case final remove?) _PageMenu(page: page, onRemove: remove),
                      ]),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A test under the page it visits: its name and its latest result.
class _TestRow extends StatelessWidget {
  const _TestRow({
    required this.path,
    required this.test,
    required this.known,
    required this.onOpen,
    required this.onRun,
  });

  final String path;

  /// What the engine says of the test, once it is [known].
  final ProjectTestFacts? test;
  final bool known;
  final VoidCallback onOpen;
  final VoidCallback onRun;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Row(
      children: [
        Expanded(
          child: InkWell(
            key: Key('page-test-$path'),
            onTap: onOpen,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Icon(Icons.description_outlined,
                      size: 16, color: c.textSecondary),
                  const SizedBox(width: FuzzSpace.sm),
                  Expanded(
                    child: Tooltip(
                      message: path,
                      waitDuration: const Duration(milliseconds: 600),
                      child: Text(
                        test?.name ?? testNameOf(path),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: FuzzText.label.copyWith(color: c.textPrimary),
                      ),
                    ),
                  ),
                  const SizedBox(width: FuzzSpace.sm),
                  latestResult(context, test, known: known, worstOnly: true),
                ],
              ),
            ),
          ),
        ),
        IconButton(
          key: Key('page-run-$path'),
          tooltip: 'Run…',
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

class _RemovedPagesDialogState extends State<RemovedPagesDialog> with EnterSubmits<RemovedPagesDialog> {
  final _picked = <String>{};

  @override
  VoidCallback? get onSubmit => _picked.isEmpty
      ? null
      : () => Navigator.of(context).pop(widget.urls.where(_picked.contains).toList());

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
          onPressed: onSubmit,
          child: Text(_picked.length > 1 ? 'Restore ${_picked.length} pages' : 'Restore'),
        ),
      ],
    );
  }
}

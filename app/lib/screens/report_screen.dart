import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../state/providers.dart';
import '../help/help.dart';
import '../help/help_panel.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_verdicts.dart';
import '../theme/fuzzmark_widgets.dart';
import 'findings_panel.dart';
import 'diff_viewer.dart';
import 'page_strip.dart';
import 'paths.dart';
import 'variant_grid.dart';

/// A capture as approval sees it: its name in one variant. Its viewports
/// share the selection, since approval takes names, not viewports.
typedef EntryKey = ({String variant, String name});

EntryKey entryKey(ReportEntry e) => (variant: e.variant ?? controlVariant, name: e.name);

const _verdictOrder = {
  'layout-break': 0,
  'content-change': 1,
  'size-shift': 2,
  'no-baseline': 3,
  'error': 4,
  'pass': 5,
};

class ReportScreen extends ConsumerStatefulWidget {
  const ReportScreen({
    super.key,
    required this.project,
    required this.runResult,
    required this.onClose,
    this.testPath,
  });

  final FuzzmarkProject project;
  final RunResult runResult;
  final VoidCallback onClose;

  /// Project-relative path of the test this report belongs to, when known.
  final String? testPath;

  @override
  ConsumerState<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends ConsumerState<ReportScreen> {
  bool _loading = true;
  bool _approving = false;
  String? _error;
  RunReport? _report;
  final Set<EntryKey> _selected = <EntryKey>{};
  final Set<String> _verdictFilter = <String>{};

  /// Grid rows picked: what is below narrows to them, and so does approval.
  final Set<String> _selectedVariants = <String>{};

  bool _inRows(String? variant) =>
      _selectedVariants.isEmpty ||
      _selectedVariants.contains(variant ?? controlVariant);

  /// The captures Approve acts on: those selected in the picked rows.
  List<EntryKey> get _toApprove =>
      _selected.where((k) => _inRows(k.variant)).toList(growable: false);
  late final FuzzmarkApi _api;
  String? _lastPushed;

  @override
  void initState() {
    super.initState();
    _api = ref.read(apiProvider);
    _renderReport();
  }

  @override
  void dispose() {
    _pushReviewState(open: false);
    super.dispose();
  }

  /// Share what this screen shows with the engine, so Claude can read it with
  /// `get_review_state`. Best effort: a failed push never disturbs review.
  void _pushReviewState({bool open = true}) {
    final selected = _toApprove.map((k) => k.name).toSet().toList()..sort();
    final filter = _verdictFilter.toList()..sort();
    final variants = _selectedVariants.toList()..sort();
    final signature =
        '$open|${selected.join(',')}|${filter.join(',')}|${variants.join(',')}';
    if (signature == _lastPushed) return;
    _lastPushed = signature;
    _api
        .pushReviewState(
          projectPath: widget.project.path,
          open: open,
          testPath: widget.testPath,
          testName: widget.runResult.testName,
          selected: selected,
          verdictFilter: filter,
          selectedVariants: variants,
        )
        .catchError((Object _) {});
  }

  void _changeReview(VoidCallback change) {
    setState(change);
    _pushReviewState();
  }

  Future<void> _renderReport() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final report = await _api.reportTest(
        projectPath: widget.project.path,
        result: widget.runResult.raw,
      );
      if (!mounted) return;
      setState(() {
        _report = report;
        _selected.clear();
        final ids = report.variants.map((r) => r.id).toSet();
        _selectedVariants.retainWhere(ids.contains);
        _selected.addAll(report.entries
            .where((e) => e.verdict != 'pass')
            .map(entryKey));
      });
      _pushReviewState();
    } on EngineApiException catch (e) {
      _setError(e.message);
    } catch (e) {
      _setError(e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _approveSelected() async {
    final report = _report;
    final picked = _toApprove;
    if (report == null || picked.isEmpty) return;
    setState(() => _approving = true);
    try {
      var written = 0;
      var skipped = 0;
      String? folderSet;
      if (report.variants.isEmpty) {
        final res = await _api.approveBaselines(
          projectPath: widget.project.path,
          result: widget.runResult.raw,
          captureNames: picked.map((k) => k.name).toSet().toList(),
        );
        written = res.written.length;
        skipped = res.skipped.length;
        folderSet = res.baselinesDirSet;
      } else {
        final byVariant = <String, Set<String>>{};
        for (final k in picked) {
          (byVariant[k.variant] ??= <String>{}).add(k.name);
        }
        for (final e in byVariant.entries) {
          final res = await _api.approveBaselines(
            projectPath: widget.project.path,
            result: widget.runResult.raw,
            captureNames: e.value.toList(),
            variants: [e.key],
          );
          written += res.written.length;
          folderSet ??= res.baselinesDirSet;
          skipped += res.skipped.where((s) => s.reason != 'not-selected').length;
        }
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Approved $written ${written == 1 ? 'capture' : 'captures'}'
            '${skipped > 0 ? " · $skipped skipped" : ""}'
            '${folderSet != null ? " · saved in $folderSet/ beside the project" : ""}',
          ),
        ),
      );
      await _renderReport();
    } on EngineApiException catch (e) {
      _setError(e.message);
    } catch (e) {
      _setError(e.toString());
    } finally {
      if (mounted) setState(() => _approving = false);
    }
  }

  void _setError(String m) {
    if (!mounted) return;
    setState(() => _error = m);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final busy = _loading || _approving;
    return Scaffold(
      backgroundColor: c.surface0,
      appBar: AppBar(
        backgroundColor: c.surface2,
        foregroundColor: c.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: Border(bottom: BorderSide(color: c.border, width: 0.5)),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: busy ? null : widget.onClose,
        ),
        title: Text('Report: ${widget.runResult.testName}',
            style: FuzzText.title.copyWith(color: c.textPrimary)),
        actions: [
          if (busy)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: c.accentFill),
              ),
            ),
          const HelpButton(HelpTopic.report),
          const SizedBox(width: 8),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_error != null) ...[
                  _errorBanner(context, _error!),
                  const SizedBox(height: FuzzSpace.sm),
                ],
                if (_loading)
                  LinearProgressIndicator(
                    minHeight: 4,
                    backgroundColor: c.surface1,
                    valueColor: AlwaysStoppedAnimation(c.accentFill),
                  ),
                Expanded(child: _body(context)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final c = context.fuzz;
    final report = _report;
    if (report == null) {
      if (_loading) {
        return const FuzzStateCard(
          kind: FuzzStateKind.loading,
          title: 'Rendering report…',
          message: 'Reading captures and computing diffs.',
        );
      }
      return const FuzzStateCard(
        kind: FuzzStateKind.error,
        title: 'Report not available',
        message: 'The engine did not return a report for this run.',
      );
    }
    final allSorted = [...report.entries]
      ..sort((a, b) => _sortKey(a).compareTo(_sortKey(b)));
    final entries = allSorted
        .where((e) => _verdictFilter.isEmpty || _verdictFilter.contains(e.verdict))
        .where((e) => _inRows(e.variant))
        .toList();
    final outcomes = report.outcomes.where((o) => _inRows(o.variant)).toList();
    final spamChecks = report.spamChecks.where((s) => _inRows(s.variant)).toList();
    final skippedRuns = report.skippedRuns.where((s) => _inRows(s.variant)).toList();
    final blocked = report.blockedRequests.where((r) => _inRows(r.variant)).toList();
    final sandbox = report.sandboxRequests.where((r) => _inRows(r.variant)).toList();
    final security = report.securityFindings.where((f) => _inRows(f.variant)).toList();
    final dialogs = report.dialogs.where((d) => _inRows(d.variant)).toList();
    final approveCount = _toApprove.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _summary(context, report),
        const SizedBox(height: FuzzSpace.sm),
        Row(
          children: [
            Flexible(
              child: Text(
                report.baselinesDir == null
                    ? 'No baselines yet: approving saves them in baselines/ beside the project.'
                    : 'Baselines are the approved captures each run is compared with.',
                style: FuzzText.caption.copyWith(color: c.textMuted),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (report.baselinesDir case final dir?) ...[
              const SizedBox(width: 4),
              RevealPath(key: const Key('reveal-baselines'), path: dir, label: 'Baselines folder'),
            ],
            const Spacer(),
            const SizedBox(width: 12),
            FilledButton.icon(
              onPressed: _approving || approveCount == 0
                  ? null
                  : _approveSelected,
              icon: const Icon(Icons.check),
              label: Text('Approve $approveCount'),
            ),
          ],
        ),
        const SizedBox(height: FuzzSpace.md),
        Expanded(
          child: ListView(
                  children: [
                    if (security.isNotEmpty || dialogs.isNotEmpty)
                      SecurityFindingsPanel(findings: security, dialogs: dialogs),
                    if (report.strips.isNotEmpty && _inRows(null))
                      PageStripsPanel(strips: report.strips),
                    if (report.variants.isNotEmpty)
                      VariantGrid(
                        rows: gridRowsFromReport(report),
                        counts: report.variantCounts,
                        selected: _selectedVariants,
                        onToggle: (id) => _changeReview(() {
                          if (!_selectedVariants.add(id)) _selectedVariants.remove(id);
                        }),
                        onClearSelection: () => _changeReview(_selectedVariants.clear),
                      ),
                    if (outcomes.isNotEmpty || report.assertions.isNotEmpty)
                      FindingsPanel(
                        outcomes: outcomes,
                        assertions: _inRows(null) ? report.assertions : const [],
                        novalidate: report.novalidate,
                        choices: {for (final r in report.variants) r.id: r.interact},
                      ),
                    if (spamChecks.isNotEmpty || skippedRuns.isNotEmpty)
                      SpamChecksPanel(
                        checks: spamChecks,
                        skipped: skippedRuns,
                      ),
                    if (blocked.isNotEmpty)
                      BlockedRequestsPanel(requests: blocked),
                    if (sandbox.isNotEmpty)
                      SandboxRequestsPanel(requests: sandbox),
                    if (entries.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(FuzzSpace.md),
                        child: Center(
                          child: Text(
                            report.entries.isEmpty
                                ? 'No captures in this run.'
                                : 'No entries match the active filter.',
                            style: FuzzText.body.copyWith(color: c.textMuted),
                          ),
                        ),
                      ),
                    for (final e in entries)
                      _EntryCard(
                        entry: e,
                        variantLabel: report.variants.isEmpty
                            ? null
                            : (e.variant ?? 'control'),
                        selected: _selected.contains(entryKey(e)),
                        approveEnabled: !_approving,
                        onSelected: (v) {
                          _changeReview(() {
                            if (v) {
                              _selected.add(entryKey(e));
                            } else {
                              _selected.remove(entryKey(e));
                            }
                          });
                        },
                      ),
                    if (report.hasErrors) ...[
                      const SizedBox(height: 8),
                      _ErrorsPanel(report: report, inRows: _inRows),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  int _sortKey(ReportEntry e) =>
      (_verdictOrder[e.verdict] ?? 99) * 1000 + e.stepIndex;

  Widget _summary(BuildContext context, RunReport report) {
    final c = context.fuzz;
    final counts = report.verdictCounts;
    final keys = counts.keys.toList()
      ..sort((a, b) =>
          (_verdictOrder[a] ?? 99).compareTo(_verdictOrder[b] ?? 99));
    final findings = report.findings.length;
    final failedChecks = report.failedAssertions.length;
    final env = report.environment;
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (env != null)
          Text('${env.environment} · ${env.host}',
              style: FuzzText.mono.copyWith(color: c.textSecondary)),
        if (report.securityFindings.isNotEmpty)
          outcomeBadge(context, 'script-executed',
              text: securityCountLabel(report.securityFindings.length)),
        if (findings > 0)
          outcomeBadge(context, 'error',
              text: findings == 1 ? '1 finding' : '$findings findings'),
        if (failedChecks > 0)
          outcomeBadge(context, 'assertion-failed',
              text: failedChecks == 1
                  ? '1 check failed'
                  : '$failedChecks checks failed'),
        if (report.blockedRequests.isNotEmpty)
          outcomeBadge(context, 'blocked',
              text: blockedLabel(report.blockedRequests.length)),
        if (report.sandboxRequests.isNotEmpty)
          outcomeBadge(context, 'sandbox',
              text: sandboxLabel(report.sandboxRequests.length)),
        if (report.spamChecks.isNotEmpty)
          outcomeBadge(context, 'spam',
              text: spamLabel(report.spamChecks.length)),
        for (final k in keys)
          _verdictToggleChip(
            context,
            k,
            counts[k]!,
            selected: _verdictFilter.contains(k),
            anyFilterActive: _verdictFilter.isNotEmpty,
            onToggle: () {
              _changeReview(() {
                if (!_verdictFilter.add(k)) _verdictFilter.remove(k);
              });
            },
          ),
        if (_verdictFilter.isNotEmpty)
          TextButton.icon(
            onPressed: () => _changeReview(_verdictFilter.clear),
            icon: const Icon(Icons.filter_alt_off, size: 14),
            label: Text(
              'Clear filter',
              style: FuzzText.label.copyWith(color: c.textSecondary),
            ),
          ),
      ],
    );
  }
}

Widget _errorBanner(BuildContext context, String message) =>
    FuzzErrorBanner(message: message);

Widget _verdictChip(BuildContext context, String verdict, int count) =>
    VerdictBadge.visual(context, verdict, text: '$verdict $count');

Widget _verdictToggleChip(
  BuildContext context,
  String verdict,
  int count, {
  required bool selected,
  required bool anyFilterActive,
  required VoidCallback onToggle,
}) {
  final c = context.fuzz;
  final p = context.verdicts.visual(verdict);
  final dimmed = anyFilterActive && !selected;
  final fg = dimmed ? c.textMuted : p.fg;
  return Material(
    color: Colors.transparent,
    borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
    child: InkWell(
      onTap: onToggle,
      borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(
          color: dimmed ? c.surface1 : p.bg,
          borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
          border: selected
              ? Border.all(color: p.fg, width: 1.2)
              : Border.all(color: Colors.transparent, width: 1.2),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(p.icon, size: 12, color: fg),
            const SizedBox(width: 4),
            Text(
              '$verdict $count',
              style: FuzzText.caption.copyWith(color: fg, fontWeight: FontWeight.w500),
            ),
          ],
        ),
      ),
    ),
  );
}

class _EntryCard extends StatelessWidget {
  const _EntryCard({
    required this.entry,
    required this.selected,
    required this.approveEnabled,
    required this.onSelected,
    this.variantLabel,
  });

  final ReportEntry entry;

  /// `control` or the variant's id, in a test with variants.
  final String? variantLabel;
  final bool selected;
  final bool approveEnabled;
  final ValueChanged<bool> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final score = entry.score;
    final threshold = entry.threshold;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _verdictChip(context, entry.verdict, 1),
              const SizedBox(width: 12),
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: entry.name),
                    if (variantLabel != null)
                      TextSpan(
                        text: '  $variantLabel',
                        style: FuzzText.mono.copyWith(color: c.textSecondary, fontSize: 12),
                      ),
                  ]),
                  style: FuzzText.heading.copyWith(color: c.textPrimary),
                ),
              ),
              Text(
                'step ${entry.stepIndex}'
                '${entry.viewport != null ? " · ${entry.viewport}" : ""}'
                '${score != null ? " · ssim ${score.toStringAsFixed(4)}" : ""}'
                '${threshold != null ? " / ${threshold.toStringAsFixed(4)}" : ""}',
                style: FuzzText.caption.copyWith(color: c.textMuted),
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: () => _openViewer(context, DiffViewerMode.sideBySide),
                icon: const Icon(Icons.open_in_full, size: 14),
                label: const Text('Open viewer'),
              ),
              const SizedBox(width: 4),
              FilterChip(
                selected: selected,
                label: const Text('Approve'),
                onSelected: approveEnabled ? onSelected : null,
              ),
            ],
          ),
          const SizedBox(height: 8),
          _diffRow(context),
        ],
      ),
    );
  }

  void _openViewer(BuildContext context, DiffViewerMode mode) {
    showDiffViewer(
      context,
      title: variantLabel == null ? entry.name : '${entry.name} · $variantLabel',
      baselinePath: entry.baselinePath,
      capturePath: entry.capturePath,
      diffPath: entry.diffPath,
      initialMode: mode,
    );
  }

  Widget _diffRow(BuildContext context) {
    if (entry.baselinePath == null) {
      final c = context.fuzz;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            key: const Key('first-run-note'),
            children: [
              Icon(Icons.info_outline, size: 14, color: c.textSecondary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'No baseline yet. Approving this capture makes it the baseline '
                  'later runs are compared with.',
                  style: FuzzText.caption.copyWith(color: c.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _imagePanel(context,
              label: 'Capture',
              path: entry.capturePath,
              onTap: () => _openViewer(context, DiffViewerMode.sideBySide)),
        ],
      );
    }
    final panels = <Widget>[
      _imagePanel(context,
          label: 'Baseline',
          path: entry.baselinePath,
          onTap: () => _openViewer(context, DiffViewerMode.sideBySide)),
      _imagePanel(context,
          label: 'Capture',
          path: entry.capturePath,
          onTap: () => _openViewer(context,
              entry.baselinePath != null
                  ? DiffViewerMode.slider
                  : DiffViewerMode.sideBySide)),
    ];
    if (entry.diffPath != null) {
      panels.add(_imagePanel(context,
          label: 'Diff',
          path: entry.diffPath,
          onTap: () => _openViewer(context, DiffViewerMode.diffOnly)));
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < panels.length; i++) ...[
          Expanded(child: panels[i]),
          if (i < panels.length - 1) const SizedBox(width: 8),
        ],
      ],
    );
  }

  Widget _imagePanel(BuildContext context,
      {required String label,
      required String? path,
      required VoidCallback onTap}) {
    final c = context.fuzz;
    Widget body;
    if (path == null) {
      body = Container(
        height: 120,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: c.surface1,
          borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
        ),
        child: Text(
          'no baseline',
          style: FuzzText.caption.copyWith(color: c.textMuted),
        ),
      );
    } else if (!File(path).existsSync()) {
      body = Container(
        height: 120,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: c.surface1,
          borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
        ),
        child: Text(
          'file missing',
          style: FuzzText.caption.copyWith(color: c.dangerText),
        ),
      );
    } else {
      body = ClipRRect(
        borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
        child: Image.file(File(path), fit: BoxFit.fitWidth),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: FuzzText.label.copyWith(color: c.textMuted)),
        const SizedBox(height: 4),
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: body,
          ),
        ),
      ],
    );
  }
}

class _ErrorsPanel extends StatelessWidget {
  const _ErrorsPanel({required this.report, required this.inRows});

  final RunReport report;

  /// Whether an item of this variant belongs to the picked grid rows. Page
  /// errors name no variant, so they always show.
  final bool Function(String? variant) inRows;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final console = report.consoleErrors.where((m) => inRows(m.variant)).toList();
    final failed = report.failedRequests.where((r) => inRows(r.variant)).toList();
    return Container(
      padding: const EdgeInsets.all(FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Collected errors',
              style: FuzzText.heading.copyWith(color: c.textPrimary)),
          const SizedBox(height: FuzzSpace.sm),
          if (console.isNotEmpty) ...[
            Text('Console',
                style: FuzzText.label.copyWith(color: c.textMuted)),
            for (final m in console)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text('[${m.level}] ${m.variant != null ? '${m.variant}: ' : ''}${m.text}',
                    style: FuzzText.mono.copyWith(color: c.textPrimary)),
              ),
            const SizedBox(height: 8),
          ],
          if (report.pageErrors.isNotEmpty) ...[
            Text('Page errors',
                style: FuzzText.label.copyWith(color: c.textMuted)),
            for (final e in report.pageErrors)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(e,
                    style: FuzzText.mono.copyWith(color: c.textPrimary)),
              ),
            const SizedBox(height: 8),
          ],
          if (failed.isNotEmpty) ...[
            Text('Failed requests',
                style: FuzzText.label.copyWith(color: c.textMuted)),
            for (final r in failed)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  '${r.variant != null ? '${r.variant}: ' : ''}${r.method} ${r.url}'
                  '${r.status != null ? " → ${r.status}" : ""}'
                  '${r.failure != null ? " (${r.failure})" : ""}',
                  style: FuzzText.mono.copyWith(color: c.textPrimary),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

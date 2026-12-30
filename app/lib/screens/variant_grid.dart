import 'package:flutter/material.dart';

import '../api/client.dart';
import '../state/run_controller.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_verdicts.dart';
import 'findings_panel.dart';
import 'file_picture.dart';
import 'page_strip.dart';
import 'results_data.dart';

/// One row of the variant grid, from a live run or from a report.
class GridRowView {
  const GridRowView({
    required this.id,
    required this.control,
    required this.status,
    this.field,
    this.value,
    this.expected,
    this.verdict,
    this.outcome,
    this.rule,
    this.visual,
    this.perViewport = const [],
    this.errors = 0,
    this.statusStep,
    this.statusReason,
    this.wait,
    this.security,
    this.change,
    this.stopScreenshot,
  });

  /// The page a stopped row stopped on.
  final String? stopScreenshot;

  /// What the row's interact override did to a checkbox or radio, or
  /// `(empty option)`; shown in place of the value.
  final String? change;

  /// The worst security finding's kind, or `clean` for a payload row that
  /// ran without one; null otherwise.
  final String? security;

  final String id;
  final bool control;
  final String? field;
  final String? value;
  final String? expected;

  /// The outcome verdict (`pass`, a finding, `undetermined`); null when
  /// nothing was judged.
  final String? verdict;
  final String? outcome;
  final String? rule;

  /// The worst capture verdict; null without captures or before them.
  final String? visual;

  /// One label per viewport, only where the viewports differ.
  final List<String> perViewport;
  final int errors;

  /// `waiting`, `running`, `ran`, `stopped`, or `skipped`.
  final String status;
  final int? statusStep;
  final String? statusReason;

  /// A spam-protection wait under way on this row.
  final RunSpamCheck? wait;
}

const _outcomeOrder = {
  'error': 0,
  'accepted-invalid': 1,
  'rejected-valid': 2,
  'undetermined': 3,
  'pass': 4,
};

/// Rows as the report's grid gives them, the control first.
List<GridRowView> gridRowsFromReport(RunReport report) => [
      for (final r in report.variants)
        GridRowView(
          id: r.id,
          control: r.control,
          field: r.field,
          value: r.value,
          change: r.change,
          expected: r.expected,
          verdict: r.worst.verdict,
          outcome: r.worst.outcome,
          rule: r.worst.rule,
          visual: r.worst.visual,
          perViewport: _perViewport(r.viewports),
          errors: r.errorCount,
          status: r.status,
          statusStep: r.statusStep,
          statusReason: r.statusReason,
          security: r.security,
          stopScreenshot: r.stopScreenshot,
        ),
    ];

List<String> _perViewport(List<VariantCell> cells) {
  String label(VariantCell c) => c.skipped != null
      ? 'skipped'
      : [c.verdict ?? 'not judged', if (c.visual != null) c.visual!].join(', ');
  if (cells.length < 2 || cells.map(label).toSet().length < 2) return const [];
  return [for (final c in cells) '${c.viewport}: ${label(c)}'];
}

/// Rows for a run under way or finished, in run order. Field and value come
/// from the run result's rows once it is in; until then the id names them.
List<GridRowView> gridRowsFromRun(RunState state) {
  final runs = {for (final v in state.result?.variants ?? const <RunVariant>[]) v.id: v};
  final outcomes = state.result?.outcomes ?? state.outcomes;
  final spam = state.result?.spamChecks ?? state.spamChecks;
  final security = state.result?.securityFindings ?? state.securityFindings;
  return [
    for (final id in state.variantIds)
      _liveRow(id, runs[id], state.variantProgress[id], outcomes, spam,
          state.variantErrors[id] ?? 0, security),
  ];
}

/// A live row's security verdict: its worst finding's kind; `clean` once
/// its run is in, ran, and filled a security payload; else null.
String? _liveSecurity(String id, RunVariant? run, List<RunSecurityFinding> findings) {
  final kinds = findings
      .where((f) => (f.variant ?? controlVariant) == id)
      .map((f) => f.kind)
      .toList()
    ..sort((a, b) => _rank(a).compareTo(_rank(b)));
  if (kinds.isNotEmpty) return kinds.first;
  if (run != null && run.status == 'ran' && run.security.isNotEmpty) return 'clean';
  return null;
}

int _rank(String kind) {
  final i = securityKinds.indexOf(kind);
  return i < 0 ? 99 : i;
}

GridRowView _liveRow(
  String id,
  RunVariant? run,
  VariantProgress? progress,
  List<RunOutcome> outcomes,
  List<RunSpamCheck> spam,
  int liveErrors,
  List<RunSecurityFinding> security,
) {
  final control = id == controlVariant;
  bool mine(String? variant) => (variant ?? controlVariant) == id;
  final judged = outcomes.where((o) => mine(o.variant)).toList()
    ..sort((a, b) =>
        (_outcomeOrder[a.verdict] ?? 99).compareTo(_outcomeOrder[b.verdict] ?? 99));
  final worst = judged.firstOrNull;
  final overrides = [
    for (final e in (run?.fill ?? const {}).entries)
      (selector: e.key, value: e.value.value, expect: e.value.expect, choice: null),
    for (final e in (run?.interact ?? const <String, ChoiceOverride>{}).entries)
      (selector: e.key, value: e.value.value, expect: e.value.expect, choice: e.value),
  ];
  final lead = overrides.where((o) => o.expect != null).firstOrNull ?? overrides.firstOrNull;
  final waits = spam.where((s) => mine(s.variant)).toList();
  final wait = waits.lastOrNull;
  return GridRowView(
    id: id,
    control: control,
    field: lead?.selector,
    value: lead?.value,
    change: lead?.choice?.change,
    expected: control ? (worst != null ? 'accepted' : null) : lead?.expect,
    verdict: worst?.verdict,
    outcome: worst?.outcome,
    rule: worst?.rule,
    errors: run?.errorCount ?? liveErrors,
    status: run?.status ?? progress?.status ?? 'waiting',
    statusStep: run?.stepIndex ?? progress?.stepIndex,
    statusReason: run?.reason ?? progress?.reason,
    wait: wait != null && wait.isRetrying ? wait : null,
    security: _liveSecurity(id, run, security),
    stopScreenshot: run?.screenshot,
  );
}

String _preview(String value) =>
    value.length > 80 ? '${value.substring(0, 79)}… (${value.length} chars)' : value;

/// The grid of a test with variants: one row per variant, the control first.
/// With [selected] and [onToggle], each row has a checkbox; [onCompare]
/// opens the captures of a row that has any to review.
class VariantGrid extends StatelessWidget {
  const VariantGrid({
    super.key,
    required this.rows,
    this.total,
    this.selected,
    this.onToggle,
    this.onClearSelection,
    this.onCompare,
    this.captures = const {},
    this.onOpenCapture,
    this.live = false,
  });

  /// The capture that stands for each row, by the row's id. A row that
  /// stopped shows the page it stopped on instead.
  final Map<String, ResultCapture> captures;

  /// Opens a row's capture in the viewer.
  final ValueChanged<ResultCapture>? onOpenCapture;

  /// The rows to show.
  final List<GridRowView> rows;

  /// How many rows there are when a filter leaves some out.
  final int? total;
  final Set<String>? selected;
  final ValueChanged<String>? onToggle;
  final VoidCallback? onClearSelection;
  final ValueChanged<String>? onCompare;

  /// Below this the grid scrolls sideways.
  static const _minWidth = 824.0;

  static const _pictureColumn = _GridPicture.width + 12;

  /// A run still going: rows not yet started read "waiting".
  final bool live;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final picked = selected;
    final all = total ?? rows.length;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Variants', style: FuzzText.heading.copyWith(color: c.textPrimary)),
              Text(
                live && rows.length == all
                    ? '${rows.where((r) => r.status != 'waiting' && r.status != 'running').length} of ${rows.length} done'
                    : rows.length < all
                        ? '${rows.length} of $all rows'
                        : '$all rows',
                style: FuzzText.caption.copyWith(color: c.textMuted),
              ),
              if (picked != null && picked.isNotEmpty) ...[
                Text('Showing only ${picked.length} below; Review and Approve take only '
                    '${picked.length == 1 ? 'that one' : 'those'}',
                    style: FuzzText.caption.copyWith(color: c.textSecondary)),
                TextButton(onPressed: onClearSelection, child: const Text('Show all')),
              ],
            ],
          ),
          const SizedBox(height: FuzzSpace.sm),
          LayoutBuilder(builder: (context, box) {
            final table = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(context, picked != null),
                for (final r in rows) _row(context, r),
              ],
            );
            return box.maxWidth >= _minWidth
                ? table
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(width: _minWidth, child: table),
                  );
          }),
        ],
      ),
    );
  }

  Widget _header(BuildContext context, bool selectable) {
    final c = context.fuzz;
    final style = FuzzText.label.copyWith(color: c.textMuted);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          if (selectable) SizedBox(width: 40, child: Text('Only', style: style)),
          SizedBox(width: _pictureColumn, child: Text('Capture', style: style)),
          SizedBox(width: 180, child: Text('Variant', style: style)),
          Expanded(flex: 3, child: Text('Field and value', style: style)),
          SizedBox(width: 90, child: Text('Expected', style: style)),
          Expanded(flex: 3, child: Text('Outcome', style: style)),
          SizedBox(width: 120, child: Text('Visual', style: style)),
          SizedBox(width: 50, child: Text('Errors', style: style)),
          Expanded(flex: 2, child: Text('Run', style: style)),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, GridRowView r) {
    final c = context.fuzz;
    final picked = selected;
    final running = r.status == 'running';
    final caption = FuzzText.caption.copyWith(color: c.textPrimary);
    return Container(
      key: ValueKey('grid-${r.id}'),
      decoration: BoxDecoration(
        color: running ? c.surface1 : null,
        border: Border(top: BorderSide(color: c.border, width: 0.5)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (picked != null)
            SizedBox(
              width: 40,
              child: Align(
                alignment: Alignment.topLeft,
                child: IconButton(
                  key: ValueKey('only-${r.id}'),
                  tooltip: picked.contains(r.id)
                      ? 'Stop showing only this row'
                      : 'Show only this row below',
                  isSelected: picked.contains(r.id),
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.visibility_outlined, size: 16, color: c.textMuted),
                  selectedIcon: Icon(Icons.visibility, size: 16, color: c.accentText),
                  onPressed: onToggle == null ? null : () => onToggle!(r.id),
                ),
              ),
            ),
          SizedBox(
            width: _pictureColumn,
            child: Align(alignment: Alignment.topLeft, child: _picture(context, r)),
          ),
          SizedBox(
            width: 180,
            child: Text(r.control ? 'control' : r.id,
                style: FuzzText.mono.copyWith(
                    color: c.textPrimary,
                    fontSize: 12,
                    fontWeight: running ? FontWeight.w600 : null)),
          ),
          Expanded(
            flex: 3,
            child: r.control
                ? Text('known-good values', style: FuzzText.caption.copyWith(color: c.textMuted))
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (r.field != null)
                        Text(r.field!,
                            style: FuzzText.mono.copyWith(color: c.textSecondary, fontSize: 11)),
                      if (r.change != null)
                        Text(r.change!, key: ValueKey('change-${r.id}'), style: caption)
                      else if (r.value != null)
                        Text(r.value!.isEmpty ? '(empty)' : _preview(r.value!), style: caption),
                    ],
                  ),
          ),
          SizedBox(width: 90, child: Text(r.expected ?? '–', style: caption)),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (r.security != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: KeyedSubtree(
                      key: ValueKey('security-${r.id}'),
                      child: securityBadge(context, r.security!),
                    ),
                  ),
                if (r.verdict != null)
                  verdictBadge(context, r.verdict!)
                else if (r.security == null)
                  Text(r.status == 'ran' ? 'not judged' : '–',
                      style: FuzzText.caption.copyWith(color: c.textMuted)),
                if (r.outcome != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2, right: 8),
                    child: ReasonLine(
                      '${r.outcome}${r.rule != null ? ': ${ruleLabel(r.rule!)}' : ''}',
                      rule: r.rule,
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(
            width: 120,
            child: r.visual == null
                ? Text('–', style: FuzzText.caption.copyWith(color: c.textMuted))
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      VerdictBadge.visual(context, r.visual!),
                      if (onCompare case final compare? when r.visual != 'pass')
                        TextButton(
                          key: ValueKey('compare-${r.id}'),
                          style: TextButton.styleFrom(
                              alignment: Alignment.centerLeft,
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact),
                          onPressed: () => compare(r.id),
                          child: Text(r.visual == 'no-baseline' ? 'View' : 'Compare'),
                        ),
                    ],
                  ),
          ),
          SizedBox(
            width: 50,
            child: Text('${r.errors}',
                style: FuzzText.caption.copyWith(
                    color: r.errors > 0 ? c.dangerText : c.textMuted)),
          ),
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (running) ...[
                      SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 1.5, color: c.accentFill),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Flexible(child: Text(_statusText(r), style: caption)),
                  ],
                ),
                if (r.stopScreenshot case final shot?)
                  TextButton(
                    style: TextButton.styleFrom(
                        padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                    onPressed: () => _openStop(context, r, shot),
                    child: const Text('Page it stopped on'),
                  ),
                if (r.wait != null)
                  Text('waiting ${r.wait!.waitSeconds} s for spam protection',
                      style: FuzzText.caption.copyWith(color: c.textSecondary)),
                for (final label in r.perViewport)
                  Text(label, style: FuzzText.caption.copyWith(color: c.textSecondary)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _openStop(BuildContext context, GridRowView r, String shot) => showStoppedPage(
        context,
        shot,
        title: '${r.control ? 'control' : r.id} stopped at step ${r.statusStep}',
      );

  Widget _picture(BuildContext context, GridRowView r) {
    if (r.stopScreenshot case final shot?) {
      return _GridPicture(
        key: ValueKey('picture-${r.id}'),
        path: shot,
        label: 'Page it stopped on',
        outline: context.verdicts.outcome('stopped').fg,
        onTap: () => _openStop(context, r, shot),
      );
    }
    final capture = captures[r.id];
    if (capture == null) {
      return Text('–', style: FuzzText.caption.copyWith(color: context.fuzz.textMuted));
    }
    final open = onOpenCapture;
    return _GridPicture(
      key: ValueKey('picture-${r.id}'),
      path: capture.path,
      label: capture.name,
      outline: switch (capture.verdict) {
        null || 'pass' => null,
        final verdict => context.verdicts.visual(verdict).fg,
      },
      onTap: open == null ? null : () => open(capture),
    );
  }

  String _statusText(GridRowView r) => switch (r.status) {
        'running' => 'running',
        'ran' => 'ran',
        'stopped' => 'stopped at step ${r.statusStep}'
            '${r.statusReason != null ? ': ${stopReasonLabel(r.statusReason!)}' : ''}',
        'skipped' => 'skipped: ${skipReasonLabel(r.statusReason ?? '')}',
        _ => 'waiting',
      };
}


/// The top of a capture, small, with an [outline] when it isn't a pass. It
/// is decoded at [_sharpness] times the size it shows: small, since a grid
/// can have many, but not so small that the decoder leaves it jagged.
class _GridPicture extends StatelessWidget {
  const _GridPicture({
    super.key,
    required this.path,
    required this.label,
    required this.outline,
    required this.onTap,
  });

  static const width = 56.0;
  static const _height = 36.0;
  static const _sharpness = 3;

  final String path;
  final String label;
  final Color? outline;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    const radius = BorderRadius.all(FuzzSpace.badgeRadius);
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        child: Stack(children: [
          Container(
            width: width,
            height: _height,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(color: c.surface1, borderRadius: radius),
            foregroundDecoration: BoxDecoration(
              borderRadius: radius,
              border: Border.all(color: outline ?? c.border, width: outline == null ? 0.5 : 2),
            ),
            child: Image(
              image: ResizeImage(
                TimedFileImage.now(path),
                width: (width * _sharpness * MediaQuery.devicePixelRatioOf(context)).round(),
                policy: ResizeImagePolicy.fit,
              ),
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              filterQuality: FilterQuality.medium,
              gaplessPlayback: true,
              excludeFromSemantics: true,
              errorBuilder: (_, _, _) =>
                  Icon(Icons.image_not_supported_outlined, size: 16, color: c.textMuted),
            ),
          ),
          Positioned.fill(
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(borderRadius: radius, onTap: onTap),
            ),
          ),
        ]),
      ),
    );
  }
}

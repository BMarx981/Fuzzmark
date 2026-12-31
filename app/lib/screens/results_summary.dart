import 'dart:async';

import 'package:flutter/material.dart';

import '../state/run_controller.dart';
import '../theme/fuzzmark_tokens.dart';
import 'results_data.dart';

/// How long something took, as a clock shows it: `0:42`, `1:02:15`.
String clockLabel(Duration time) {
  String two(int n) => '$n'.padLeft(2, '0');
  final seconds = two(time.inSeconds % 60);
  return time.inHours > 0
      ? '${time.inHours}:${two(time.inMinutes % 60)}:$seconds'
      : '${time.inMinutes}:$seconds';
}

/// The time since [since], counting on.
class _Elapsed extends StatefulWidget {
  const _Elapsed({super.key, required this.since, required this.style});

  final DateTime since;
  final TextStyle style;

  @override
  State<_Elapsed> createState() => _ElapsedState();
}

class _ElapsedState extends State<_Elapsed> {
  late final Timer _tick =
      Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));

  @override
  void initState() {
    super.initState();
    _tick;
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gone = DateTime.now().difference(widget.since);
    return Text(clockLabel(gone.isNegative ? Duration.zero : gone), style: widget.style);
  }
}

/// The line at the top of the results: how far the run is, then what needs
/// attention, or that everything passed.
class ResultsSummary extends StatelessWidget {
  const ResultsSummary({
    super.key,
    required this.data,
    required this.run,
    required this.finished,
    required this.comparing,
  });

  final ResultsData data;
  final RunState run;

  /// Whether what is shown is a run that finished, not one under way or one
  /// that was cancelled or failed.
  final bool finished;
  final bool comparing;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final attention = data.attention;
    final notes = data.notes;
    final bug = attention.any((a) => a.bug);
    final (String lead, Color dot) = _lead(c, attention, notes, bug);
    final total = run.totalSteps;
    final small = FuzzText.caption.copyWith(color: c.textMuted);
    return Container(
      key: const Key('results-summary'),
      padding: const EdgeInsets.symmetric(horizontal: FuzzSpace.lg, vertical: FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            liveRegion: true,
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                ),
                Text(lead, style: FuzzText.heading.copyWith(color: c.textPrimary)),
                for (final (i, a) in attention.indexed) ...[
                  if (i > 0) Text('·', style: FuzzText.heading.copyWith(color: c.borderStrong)),
                  Text(a.text,
                      style: FuzzText.heading
                          .copyWith(color: a.bug ? c.dangerText : c.warningText)),
                ],
              ],
            ),
          ),
          if (run.isBusy) ...[
            const SizedBox(height: FuzzSpace.sm),
            LinearProgressIndicator(
              value: total > 0 ? run.stepsDone / total : null,
              minHeight: 4,
              backgroundColor: c.surface1,
              valueColor: AlwaysStoppedAnimation(c.accentFill),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Text(
                    run.cancelling
                        ? 'It stops once the step it is on is done.'
                        : total > 0
                            ? 'Step ${run.stepsDone}/$total'
                                '${run.hasVariants ? ' · variants ${run.variantsDone}/${run.variantIds.length}' : ''}'
                            : '',
                    style: small,
                  ),
                ),
                if (run.startedAt case final since?)
                  _Elapsed(
                    key: const Key('elapsed'),
                    since: since,
                    style: small.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
              ],
            ),
          ],
          if (run.attached || notes.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              [if (run.attached) 'Claude started this run', ...notes].join(' · '),
              key: const Key('results-notes'),
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
          ],
        ],
      ),
    );
  }

  (String, Color) _lead(
      FuzzColors c, List<Attention> attention, List<String> notes, bool bug) {
    final found = attention.isEmpty ? '' : ':';
    if (run.cancelling) return ('Cancelling${found.isEmpty ? '…' : found}', c.textMuted);
    if (run.isBusy) return ('Running$found', c.accentFill);
    if (!finished) {
      final how = run.phase == RunPhase.cancelled ? 'Run cancelled' : 'The run failed';
      return ('$how$found', attention.isEmpty ? c.textMuted : c.dangerFill);
    }
    if (comparing && !data.compared) {
      return ('Comparing with the baselines$found${found.isEmpty ? '…' : ''}', c.accentFill);
    }
    if (attention.isNotEmpty) {
      return ('Needs attention:', bug ? c.dangerFill : c.warningText);
    }
    if (!data.compared) return ('Not compared with the baselines', c.textMuted);
    if (data.isEmpty) return ('The run took no captures and checked nothing', c.textMuted);
    return (notes.isEmpty ? 'Everything passed' : 'Nothing needs attention', c.successText);
  }
}

/// The chips that narrow the results, each with how much it finds.
class ResultFilterChips extends StatelessWidget {
  const ResultFilterChips({
    super.key,
    required this.filters,
    required this.selected,
    required this.onSelect,
  });

  final Map<ResultFilter, int> filters;
  final ResultFilter selected;
  final ValueChanged<ResultFilter> onSelect;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final MapEntry(key: f, value: n) in filters.entries)
            ChoiceChip(
              key: Key('filter-${f.name}'),
              showCheckmark: false,
              selected: f == selected,
              label: Text('${f.label} $n'),
              labelStyle: FuzzText.label.copyWith(
                color: f == selected
                    ? c.accentText
                    : f.isBug
                        ? c.dangerText
                        : f == ResultFilter.changed
                            ? c.warningText
                            : c.textSecondary,
              ),
              onSelected: (_) => onSelect(f == selected ? ResultFilter.all : f),
            ),
        ],
      ),
    );
  }
}

/// The errors the page logged during the run; nothing without any.
class LoggedErrorsPanel extends StatelessWidget {
  const LoggedErrorsPanel({super.key, required this.data, required this.has});

  final ResultsData data;

  /// Whether an item of this variant is shown. Page errors name no variant,
  /// so they always are.
  final bool Function(String? variant) has;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    String from(String? variant) => variant == null ? '' : '$variant: ';
    final groups = {
      'Console': [
        for (final m in data.consoleErrors)
          if (has(m.variant)) '[${m.level}] ${from(m.variant)}${m.text}',
      ],
      'Page errors': data.pageErrors,
      'Failed requests': [
        for (final r in data.failedRequests)
          if (has(r.variant))
            '${from(r.variant)}${r.method} ${r.url}'
                '${r.status != null ? ' → ${r.status}' : ''}'
                '${r.failure != null ? ' (${r.failure})' : ''}',
      ],
    }..removeWhere((_, lines) => lines.isEmpty);
    if (groups.isEmpty) return const SizedBox.shrink();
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
          Text('Errors the page logged', style: FuzzText.heading.copyWith(color: c.textPrimary)),
          for (final MapEntry(key: title, value: lines) in groups.entries) ...[
            const SizedBox(height: FuzzSpace.sm),
            Text(title, style: FuzzText.label.copyWith(color: c.textMuted)),
            for (final line in lines)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(line, style: FuzzText.mono.copyWith(color: c.textPrimary)),
              ),
          ],
        ],
      ),
    );
  }
}

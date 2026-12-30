import 'dart:math' as math;

import '../api/client.dart';
import '../state/run_controller.dart';
import 'findings_panel.dart';
import 'variant_grid.dart';

/// A capture as approval sees it: its name in one variant. Its viewports
/// are approved together, since approval takes names, not viewports.
typedef CaptureKey = ({String variant, String name});

/// A capture of a run, with how it compares once the report says.
class ResultCapture {
  const ResultCapture({
    required this.name,
    required this.stepIndex,
    required this.path,
    this.viewport,
    this.variant,
    this.verdict,
    this.baselinePath,
    this.diffPath,
    this.score,
    this.threshold,
  });

  ResultCapture.fromRun(RunCapture c)
      : this(
          name: c.name,
          stepIndex: c.stepIndex,
          path: c.screenshotPath,
          viewport: c.viewport,
          variant: c.variant,
        );

  ResultCapture.fromReport(ReportEntry e)
      : this(
          name: e.name,
          stepIndex: e.stepIndex,
          path: e.capturePath,
          viewport: e.viewport,
          variant: e.variant,
          verdict: e.verdict,
          baselinePath: e.baselinePath,
          diffPath: e.diffPath,
          score: e.score,
          threshold: e.threshold,
        );

  final String name;
  final int stepIndex;
  final String path;
  final String? viewport;
  final String? variant;

  /// The visual verdict; null until the capture has been compared.
  final String? verdict;
  final String? baselinePath;
  final String? diffPath;
  final double? score;
  final double? threshold;

  CaptureKey get key => (variant: variant ?? controlVariant, name: name);

  /// Whether it waits for the user: compared, and anything but a pass.
  bool get toReview => verdict != null && verdict != 'pass';
}

const _verdictOrder = {
  'layout-break': 0,
  'content-change': 1,
  'size-shift': 2,
  'no-baseline': 3,
  'error': 4,
  'pass': 5,
};

/// What a filter chip narrows the results to, in the order the chips show.
enum ResultFilter {
  all('All'),
  security('Security'),
  acceptedInvalid('Accepted invalid input'),
  rejectedValid('Rejected valid input'),
  error('Error'),
  stopped('Stopped'),
  undetermined('Undetermined'),
  asExpected('As expected'),
  clean('Nothing found'),
  skipped('Skipped'),
  notJudged('Not judged'),
  changed('Visual change'),
  noBaseline('No baseline'),
  notCompared('Couldn\'t be compared'),
  pass('Pass');

  const ResultFilter(this.label);

  final String label;

  /// Whether it goes by how captures compare, not by what the site did.
  bool get isVisual => index >= changed.index;

  /// Whether what it finds is a bug.
  bool get isBug => index >= security.index && index <= error.index;

  static ResultFilter ofCapture(String verdict) => switch (verdict) {
        'pass' => pass,
        'no-baseline' => noBaseline,
        'error' => notCompared,
        _ => changed,
      };

  /// The one filter besides the visual ones a grid row is under, by the
  /// same order the engine counts rows in; null for a row still to finish.
  static ResultFilter? ofRow(GridRowView r) {
    if (securityKinds.contains(r.security)) return security;
    return switch (r.verdict) {
      'accepted-invalid' => acceptedInvalid,
      'rejected-valid' => rejectedValid,
      'error' => error,
      'undetermined' => undetermined,
      'pass' => asExpected,
      _ when r.security != null => clean,
      _ => switch (r.status) {
          'stopped' => stopped,
          'skipped' => skipped,
          'ran' => notJudged,
          _ => null,
        },
    };
  }
}

/// One thing the top line says needs attention.
typedef Attention = ({String text, bool bug});

/// Everything the results screen shows of a run: live from its events, then
/// from its result, then compared with the baselines from its report.
class ResultsData {
  ResultsData._({
    required this.compared,
    required this.captures,
    required this.rows,
    required this.strips,
    required this.outcomes,
    required this.assertions,
    required this.novalidate,
    required this.choices,
    required this.security,
    required this.dialogs,
    required this.stops,
    required this.spamChecks,
    required this.skippedRuns,
    required this.blocked,
    required this.sandbox,
    required this.consoleErrors,
    required this.pageErrors,
    required this.failedRequests,
  });

  /// A run under way, or one that ended without a report.
  factory ResultsData.fromRun(RunState s) {
    final r = s.result;
    return ResultsData._(
      compared: false,
      captures: [for (final c in r?.captures ?? s.captures) ResultCapture.fromRun(c)],
      rows: gridRowsFromRun(s),
      strips: r == null ? const [] : PageStrip.fromRun(r.captures, r.stops),
      outcomes: r?.outcomes ?? s.outcomes,
      assertions: r?.assertions ?? s.assertions,
      novalidate: r?.novalidate ?? false,
      choices: {for (final v in r?.variants ?? const <RunVariant>[]) v.id: v.interact},
      security: r?.securityFindings ?? s.securityFindings,
      dialogs: r?.dialogs ?? s.dialogs,
      stops: r?.stops ?? const [],
      spamChecks: r?.spamChecks ?? s.spamChecks,
      skippedRuns: r?.skippedRuns ?? const [],
      blocked: r?.blockedRequests ?? s.blockedRequests,
      sandbox: r?.sandboxRequests ?? s.sandboxRequests,
      consoleErrors: r?.consoleErrors ?? s.consoleErrors,
      pageErrors: r?.pageErrors ?? s.pageErrors,
      failedRequests: r?.failedRequests ?? s.failedRequests,
    );
  }

  /// A finished run before its report is in.
  factory ResultsData.fromResult(RunResult r) => ResultsData.fromRun(RunState(
        phase: RunPhase.finished,
        result: r,
        variantIds: [for (final v in r.variants) v.id],
      ));

  factory ResultsData.fromReport(RunReport r) {
    int rank(ResultCapture c) => (_verdictOrder[c.verdict] ?? 99) * 1000 + c.stepIndex;
    return ResultsData._(
      compared: true,
      captures: [for (final e in r.entries) ResultCapture.fromReport(e)]
        ..sort((a, b) => rank(a).compareTo(rank(b))),
      rows: gridRowsFromReport(r),
      strips: r.strips,
      outcomes: r.outcomes,
      assertions: r.assertions,
      novalidate: r.novalidate,
      choices: {for (final v in r.variants) v.id: v.interact},
      security: r.securityFindings,
      dialogs: r.dialogs,
      stops: r.stops,
      spamChecks: r.spamChecks,
      skippedRuns: r.skippedRuns,
      blocked: r.blockedRequests,
      sandbox: r.sandboxRequests,
      consoleErrors: r.consoleErrors,
      pageErrors: r.pageErrors,
      failedRequests: r.failedRequests,
    );
  }

  /// Whether the captures have been compared with their baselines.
  final bool compared;
  final List<ResultCapture> captures;

  /// The variant grid; empty for a test without variants.
  final List<GridRowView> rows;
  final List<PageStrip> strips;
  final List<RunOutcome> outcomes;
  final List<RunAssertion> assertions;
  final bool novalidate;

  /// Each variant's interact overrides, by its id.
  final Map<String, Map<String, ChoiceOverride>> choices;
  final List<RunSecurityFinding> security;
  final List<RunDialog> dialogs;
  final List<RunStop> stops;
  final List<RunSpamCheck> spamChecks;
  final List<RunSkippedRun> skippedRuns;
  final List<RunBlockedRequest> blocked;
  final List<RunSandboxRequest> sandbox;
  final List<RunConsoleMessage> consoleErrors;
  final List<String> pageErrors;
  final List<RunFailedRequest> failedRequests;

  bool get hasVariants => rows.isNotEmpty;

  /// The capture that stands for each grid row: the first after the row's
  /// submit, or its last when none follows one. Of its viewports, the one
  /// that compares worst.
  late final Map<String, ResultCapture> rowCaptures = () {
    final submits = <String, int>{};
    var anySubmit = -1;
    for (final o in outcomes) {
      final at = o.submitIndex;
      if (at == null) continue;
      final id = o.variant ?? controlVariant;
      if (at > (submits[id] ?? -1)) submits[id] = at;
      if (at > anySubmit) anySubmit = at;
    }
    final byRow = <String, List<ResultCapture>>{};
    for (final c in captures) {
      (byRow[c.key.variant] ??= []).add(c);
    }
    return {
      for (final MapEntry(key: id, value: mine) in byRow.entries) id: _standsFor(mine, submits[id] ?? anySubmit),
    };
  }();

  static ResultCapture _standsFor(List<ResultCapture> mine, int submit) {
    final after = [for (final c in mine) if (submit >= 0 && c.stepIndex > submit) c.stepIndex];
    final step = after.isNotEmpty
        ? after.reduce(math.min)
        : mine.map((c) => c.stepIndex).reduce(math.max);
    return mine
        .where((c) => c.stepIndex == step)
        .reduce((a, b) => _rank(b) < _rank(a) ? b : a);
  }

  static int _rank(ResultCapture c) => _verdictOrder[c.verdict] ?? 99;

  int get errorCount => consoleErrors.length + pageErrors.length + failedRequests.length;

  /// Whether the run judged or pictured anything at all.
  bool get isEmpty =>
      captures.isEmpty &&
      outcomes.isEmpty &&
      assertions.isEmpty &&
      !rows.any((r) => r.security != null);

  /// `15 variants · 16 captures · 2 viewports`; the control isn't a variant.
  String get size {
    final variants = rows.where((r) => !r.control).length;
    final viewports = captures.map((c) => c.viewport).nonNulls.toSet().length;
    return [
      if (hasVariants) _some(variants, 'variant'),
      _some(captures.length, 'capture'),
      if (viewports > 1) '$viewports viewports',
    ].join(' · ');
  }

  /// What the user should look at, the worst first.
  List<Attention> get attention {
    int outcome(String verdict) => outcomes.where((o) => o.verdict == verdict).length;
    int visual(ResultFilter f) => captures
        .where((c) => c.verdict != null && ResultFilter.ofCapture(c.verdict!) == f)
        .length;
    final accepted = outcome('accepted-invalid');
    final rejected = outcome('rejected-valid');
    final errors = outcome('error');
    final checks = assertions.where((a) => !a.passed).length;
    final changed = visual(ResultFilter.changed);
    final fresh = visual(ResultFilter.noBaseline);
    final failed = visual(ResultFilter.notCompared);
    return [
      if (security.isNotEmpty)
        (text: securityCountLabel(securityCards(security).length), bug: true),
      if (accepted > 0) (text: '${_some(accepted, 'invalid value')} accepted', bug: true),
      if (rejected > 0) (text: '${_some(rejected, 'valid value')} rejected', bug: true),
      if (errors > 0) (text: '${_some(errors, 'error')} after a submit', bug: true),
      if (checks > 0) (text: _some(checks, 'failed check'), bug: true),
      if (stops.isNotEmpty) (text: '${stops.length} stopped early', bug: true),
      if (changed > 0) (text: '${_some(changed, 'visual change')} to review', bug: false),
      if (fresh > 0) (text: '${_some(fresh, 'capture')} with no baseline', bug: false),
      if (failed > 0) (text: '${_some(failed, 'capture')} couldn\'t be compared', bug: false),
    ];
  }

  /// What is worth knowing but needs nothing done.
  List<String> get notes {
    final undetermined = outcomes.where((o) => o.verdict == 'undetermined').length;
    return [
      if (undetermined > 0) '$undetermined undetermined',
      if (skippedRuns.isNotEmpty) '${skippedRuns.length} not run',
      if (blocked.isNotEmpty) blockedLabel(blocked.length),
      if (sandbox.isNotEmpty) sandboxLabel(sandbox.length),
      if (spamChecks.isNotEmpty) spamLabel(spamChecks.length),
      if (errorCount > 0) '${_some(errorCount, 'error')} logged',
    ];
  }

  /// Whether the captures or the row of [variant] are under [filter].
  bool _rowUnder(GridRowView r, ResultFilter filter) => filter.isVisual
      ? captures.any((c) => c.key.variant == r.id && _captureUnder(c, filter))
      : ResultFilter.ofRow(r) == filter;

  static bool _captureUnder(ResultCapture c, ResultFilter filter) =>
      c.verdict != null && ResultFilter.ofCapture(c.verdict!) == filter;

  /// The filters that find anything, with how many rows (captures, in a
  /// test without variants) each does. A row can be under one filter for
  /// what the site did and others for how its captures compare.
  Map<ResultFilter, int> get filters {
    int count(ResultFilter f) => switch (f) {
          ResultFilter.all => hasVariants ? rows.length : captures.length,
          ResultFilter.pass when hasVariants => 0,
          _ => hasVariants
              ? rows.where((r) => _rowUnder(r, f)).length
              : captures.where((c) => _captureUnder(c, f)).length,
        };
    return {
      for (final f in ResultFilter.values)
        if (count(f) case final n when n > 0) f: n,
    };
  }

  /// What is left with [filter] on and only the rows in [picked], when any.
  ShownResults shown(ResultFilter filter, Set<String> picked) {
    final ids = {
      for (final r in rows)
        if (filter == ResultFilter.all || _rowUnder(r, filter)) r.id,
    };
    bool inPicked(String? variant) =>
        !hasVariants || picked.isEmpty || picked.contains(variant ?? controlVariant);
    bool has(String? variant) =>
        !hasVariants || (ids.contains(variant ?? controlVariant) && inPicked(variant));
    final byCapture = filter.isVisual || (!hasVariants && filter != ResultFilter.all);
    return ShownResults(
      rows: [for (final r in rows) if (ids.contains(r.id)) r],
      captures: [
        for (final c in captures)
          if (has(c.variant) && (!byCapture || _captureUnder(c, filter))) c,
      ],
      has: has,
      inPicked: inPicked,
    );
  }

  /// [filter] in the words the engine keeps for Claude: the visual verdicts
  /// it takes in, or its own name.
  List<String> filterNames(ResultFilter filter) => switch (filter) {
        ResultFilter.all => const [],
        final f when f.isVisual => ({
            for (final c in captures)
              if (_captureUnder(c, f)) c.verdict!,
          }.toList()
            ..sort()),
        ResultFilter.acceptedInvalid => const ['accepted-invalid'],
        ResultFilter.rejectedValid => const ['rejected-valid'],
        ResultFilter.asExpected => const ['pass'],
        ResultFilter.notJudged => const ['not-judged'],
        final f => [f.name],
      };
}

/// The part of the results the filter and the ticked rows leave.
class ShownResults {
  const ShownResults({
    required this.rows,
    required this.captures,
    required this.has,
    required this.inPicked,
  });

  /// The grid's rows under the filter, ticked or not.
  final List<GridRowView> rows;
  final List<ResultCapture> captures;

  /// Whether an item of this variant is shown.
  final bool Function(String? variant) has;

  /// Whether it is in a ticked row, whatever the filter.
  final bool Function(String? variant) inPicked;

  List<ResultCapture> get toReview => [for (final c in captures) if (c.toReview) c];
}

String _some(int n, String one) => n == 1 ? '1 $one' : '$n ${one}s';

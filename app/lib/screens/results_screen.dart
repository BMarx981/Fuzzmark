import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/errors.dart';
import '../state/providers.dart';
import '../state/run_controller.dart';
import '../state/watch_run.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';
import 'capture_card.dart';
import 'diff_viewer.dart';
import 'findings_panel.dart';
import 'page_strip.dart';
import 'paths.dart';
import 'project_frame.dart';
import 'project_sidebar.dart';
import 'results_data.dart';
import 'results_summary.dart';
import 'screen_keys.dart';
import 'variant_grid.dart';

/// What the results screen does as it opens.
enum ResultsStart {
  /// Waits for the user to start a run, over the latest results when there
  /// are some.
  ready,

  /// Shows the latest run.
  latest,

  /// Starts a run, as "Run now" does after a save.
  run,
}

/// A test's results: live while a run goes, then compared with the
/// baselines, where captures are reviewed and approved.
class ResultsScreen extends ConsumerStatefulWidget {
  const ResultsScreen({
    super.key,
    required this.project,
    required this.testPath,
    this.start = ResultsStart.ready,
    this.attachJobId,
    this.onEdit,
  });

  final FuzzmarkProject project;

  /// Project-relative.
  final String testPath;
  final ResultsStart start;

  /// A run job already going (one Claude started) to follow instead.
  final String? attachJobId;

  /// Opens the test in its builder, and answers whether to run it on coming
  /// back.
  final Future<bool> Function()? onEdit;

  @override
  ConsumerState<ResultsScreen> createState() => _ResultsScreenState();
}

class _ResultsScreenState extends ConsumerState<ResultsScreen>
    with ScreenKeys<ResultsScreen> {
  late final FuzzmarkApi _api = ref.read(apiProvider);
  /// The finished run shown, and its report once it is in.
  RunResult? _result;
  RunReport? _report;
  ResultsData? _data;

  bool _loading = false;
  bool _comparing = false;
  bool _approving = false;
  String? _error;

  /// Whether the user came to run the test again, so that is what the screen
  /// offers first.
  bool _toRun = false;

  /// Set when Run was pressed while the results shown were still being read:
  /// a run writes over their pictures, so it waits for them.
  bool _runNext = false;

  /// Set when a run finished while another screen covered this one.
  bool _compareOnReturn = false;

  /// What was approved last, all at once or in one visit to the viewer, so
  /// it can be taken back.
  List<ApprovalItem> _lastApproved = const [];

  final _selected = <CaptureKey>{};
  final _pickedRows = <String>{};
  var _filter = ResultFilter.all;

  bool _reviewShared = false;
  String? _lastShared;

  RunJobKey get _key => (
        projectPath: widget.project.path,
        testRelativePath: widget.testPath,
      );

  RunController get _runs => ref.read(runControllerProvider(_key).notifier);

  @override
  void initState() {
    super.initState();
    final jobId = widget.attachJobId;
    _toRun = jobId == null && widget.start == ResultsStart.ready && _hasRun;
    final latest = jobId == null && widget.start == ResultsStart.latest || _toRun;
    if (latest) _loading = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (jobId != null) {
        _runs.attach(jobId);
        final state = ref.read(runControllerProvider(_key));
        if (state.phase == RunPhase.finished) _finished(state.result);
      } else if (widget.start == ResultsStart.run) {
        _run();
      } else if (latest) {
        _openLatest();
      }
    });
  }

  /// Whether the engine has said that this test has run.
  bool get _hasRun =>
      (ref.read(nextUpProvider(widget.project.path)).valueOrNull?.tests ?? const [])
          .any((t) => t.path == widget.testPath && t.ranAt != null);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if ((ModalRoute.isCurrentOf(context) ?? true) && _compareOnReturn) {
      _compareOnReturn = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _compare();
      });
    }
  }

  @override
  void dispose() {
    _shareReview(open: false);
    super.dispose();
  }

  Future<void> _run() async {
    if (_loading || _comparing) {
      setState(() => _runNext = true);
      return;
    }
    await _runs.start(headed: ref.read(watchRunProvider));
  }

  /// Starts the run asked for while the results were being read.
  void _runIfNext() {
    if (!mounted || !_runNext || _loading || _comparing) return;
    _runNext = false;
    _run();
  }

  Future<void> _edit() async {
    if (await widget.onEdit!() && mounted) await _run();
  }

  Future<void> _cancel() => _runs.cancel();

  @override
  ScreenKey get onRun {
    final busy = ref.read(runControllerProvider(_key)).isBusy;
    return (
      press: busy || _approving || _runNext ? null : _run,
      whyOff: busy
          ? 'This run is still going.'
          : _approving
              ? 'Approving captures. This takes a moment.'
              : null,
    );
  }

  @override
  ScreenKey? get onCancel {
    final run = ref.read(runControllerProvider(_key));
    return run.isBusy ? (press: run.cancelling ? null : _cancel, whyOff: null) : null;
  }

  Future<void> _openLatest() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _api.lastRun(projectPath: widget.project.path, test: widget.testPath);
      if (!mounted || ref.read(runControllerProvider(_key)).isBusy) return;
      _show(result);
      await _compare();
    } catch (e) {
      _fail(e);
    } finally {
      if (mounted) setState(() => _loading = false);
      _runIfNext();
    }
  }

  void _show(RunResult result) => setState(() {
        _result = result;
        _report = null;
        _data = ResultsData.fromResult(result);
      });

  void _onRunState(RunState? before, RunState now) {
    if (now.isBusy && !(before?.isBusy ?? false)) {
      _shareReview(open: false);
      setState(() {
        _result = null;
        _report = null;
        _data = null;
        _error = null;
        _toRun = false;
        _runNext = false;
        _compareOnReturn = false;
        _lastApproved = const [];
        _selected.clear();
        _pickedRows.clear();
        _filter = ResultFilter.all;
      });
    }
    if (!now.isTerminal || (before?.isTerminal ?? false)) return;
    if (now.phase == RunPhase.finished) {
      _finished(now.result);
    } else {
      ref.invalidate(nextUpProvider(widget.project.path));
    }
  }

  /// Takes in a finished run and compares it, once this screen is on view:
  /// two screens of one test never write its report at the same time.
  void _finished(RunResult? result) {
    if (result == null || identical(result, _result)) return;
    _show(result);
    if (ModalRoute.isCurrentOf(context) ?? true) {
      _compare();
    } else {
      _compareOnReturn = true;
    }
  }

  /// Compares the run shown with its baselines, and reads what is next again.
  Future<void> _compare() async {
    final result = _result;
    if (result == null) return;
    setState(() {
      _comparing = true;
      _error = null;
    });
    try {
      final report = await _api.reportTest(
        projectPath: widget.project.path,
        result: result.raw,
      );
      if (!mounted || !identical(result, _result)) return;
      final data = ResultsData.fromReport(report);
      setState(() {
        _report = report;
        _data = data;
        _selected
          ..clear()
          ..addAll([for (final c in data.captures) if (c.toReview) c.key]);
        _pickedRows.retainAll([for (final r in data.rows) r.id]);
        if (!data.filters.containsKey(_filter)) _filter = ResultFilter.all;
      });
      _shareReview();
    } catch (e) {
      if (identical(result, _result)) _fail(e);
    } finally {
      if (mounted) {
        setState(() => _comparing = false);
        ref.invalidate(nextUpProvider(widget.project.path));
      }
      _runIfNext();
    }
  }

  void _fail(Object e) {
    if (mounted) setState(() => _error = rawError(e));
  }

  ShownResults? get _shown => _data?.shown(_filter, _pickedRows);

  /// The captures Approve acts on: those selected, of the ones shown.
  Set<CaptureKey> get _toApprove => {
        for (final c in _shown?.captures ?? const <ResultCapture>[])
          if (_selected.contains(c.key)) c.key,
      };

  /// Shares what this screen shows with the engine, so Claude can read it
  /// with `get_review_state`. Best effort: a failed push never disturbs the
  /// review.
  void _shareReview({bool open = true}) {
    final data = _data;
    if (open ? data == null || !data.compared : !_reviewShared) return;
    _reviewShared = open;
    final selected = {for (final k in _toApprove) k.name}.toList()..sort();
    final filter = data?.filterNames(_filter) ?? const <String>[];
    final variants = _pickedRows.toList()..sort();
    final signature = '$open|${selected.join(',')}|${filter.join(',')}|${variants.join(',')}';
    if (signature == _lastShared) return;
    _lastShared = signature;
    _api
        .pushReviewState(
          projectPath: widget.project.path,
          open: open,
          testPath: widget.testPath,
          testName: _result?.testName ?? testNameOf(widget.testPath),
          selected: selected,
          verdictFilter: filter,
          selectedVariants: variants,
        )
        .catchError((Object _) {});
  }

  void _change(VoidCallback change) {
    setState(change);
    _shareReview();
  }

  /// Makes [keys] of the run shown the baselines. [written] fills as it
  /// goes, so what was approved before a failure can still be taken back.
  Future<({List<ApprovalItem> written, List<String> skipped, String? folderSet})> _approve(
      Iterable<CaptureKey> keys, List<ApprovalItem> written) async {
    final byVariant = <String, Set<String>>{};
    for (final k in keys) {
      (byVariant[k.variant] ??= <String>{}).add(k.name);
    }
    final skipped = <String>[];
    String? folderSet;
    for (final e in byVariant.entries) {
      final res = await _api.approveBaselines(
        projectPath: widget.project.path,
        result: _result!.raw,
        captureNames: e.value.toList(),
        variants: _data!.hasVariants ? [e.key] : null,
      );
      written.addAll(res.written);
      folderSet ??= res.baselinesDirSet;
      skipped.addAll([
        for (final s in res.skipped)
          if (s.reason != 'not-selected') s.reason,
      ]);
    }
    return (written: written, skipped: skipped, folderSet: folderSet);
  }

  void _sayApproved(int written, int skipped, String? folderSet) =>
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Approved $written ${written == 1 ? 'capture' : 'captures'}'
            '${skipped > 0 ? " · $skipped skipped" : ""}'
            '${folderSet != null ? " · saved in $folderSet/ beside the project" : ""}',
          ),
        ),
      );

  Future<void> _approveSelected() async {
    final picked = _toApprove;
    if (picked.isEmpty) return;
    setState(() => _approving = true);
    final written = <ApprovalItem>[];
    try {
      final res = await _approve(picked, written);
      if (!mounted) return;
      _lastApproved = written;
      _sayApproved(written.length, res.skipped.length, res.folderSet);
      await _compare();
    } catch (e) {
      if (mounted && written.isNotEmpty) {
        _lastApproved = written;
        await _compare();
      }
      _fail(e);
    } finally {
      if (mounted) setState(() => _approving = false);
    }
  }

  @override
  VoidCallback? get onUndo =>
      _lastApproved.isEmpty || _approving || _comparing ? null : _undoApproval;

  @override
  VoidCallback? get onRedo => null;

  /// Puts back the baselines [approvals] replaced; answers why some were
  /// not, or null.
  Future<String?> _takeBack(List<ApprovalItem> approvals) async {
    final undone = await _api.undoApprovals(
      projectPath: widget.project.path,
      testName: _result?.testName ?? testNameOf(widget.testPath),
      approvals: approvals,
    );
    final left = approvals.where((a) => !undone.contains(a.targetPath)).length;
    if (left == 0) return null;
    return '${left == 1 ? '1 baseline has' : '$left baselines have'} changed since the approval, '
        'so ${left == 1 ? 'it was' : 'they were'} left as ${left == 1 ? 'it is' : 'they are'}.';
  }

  /// Takes back the last approval, however many captures it had.
  Future<void> _undoApproval() async {
    final approvals = _lastApproved;
    setState(() => _approving = true);
    String? left;
    try {
      left = await _takeBack(approvals);
      if (!mounted) return;
      _lastApproved = const [];
      ScaffoldMessenger.of(context).clearSnackBars();
      await _compare();
      if (left != null) _fail(EngineApiException(409, left));
    } catch (e) {
      _fail(e);
    } finally {
      if (mounted) setState(() => _approving = false);
    }
  }

  /// Opens the viewer on [at]. A capture to review opens among all those
  /// shown, to step through and approve; one that passed opens alone.
  Future<void> _view(ResultCapture at, [DiffViewerMode mode = DiffViewerMode.sideBySide]) async {
    final review = _shown?.toReview ?? const <ResultCapture>[];
    final index = review.indexOf(at);
    if (index < 0) {
      return showCaptureViewer(context, captures: [at], initialMode: mode);
    }
    final written = <CaptureKey, List<ApprovalItem>>{};
    var changed = false;
    String? folderSet;
    Future<void>? last;
    Future<String?> approveOne(CaptureKey key) async {
      if (ref.read(runControllerProvider(_key)).isBusy) {
        return 'A new run of this test is going, so this capture is out of date.';
      }
      setState(() => _approving = true);
      try {
        final res = await _approve([key], []);
        if (res.written.isNotEmpty) {
          written[key] = res.written;
          changed = true;
        }
        folderSet ??= res.folderSet;
        return res.written.isNotEmpty
            ? null
            : 'Not approved: ${res.skipped.firstOrNull ?? 'nothing to save'}';
      } catch (e) {
        return plainError(e);
      } finally {
        if (mounted) setState(() => _approving = false);
      }
    }

    Future<String?> undoOne(CaptureKey key) async {
      setState(() => _approving = true);
      try {
        final left = await _takeBack(written[key]!);
        if (left == null) written.remove(key);
        return left;
      } catch (e) {
        return plainError(e);
      } finally {
        if (mounted) setState(() => _approving = false);
      }
    }

    await showCaptureViewer(
      context,
      captures: review,
      index: index,
      initialMode: mode,
      onApprove: (key) {
        final approval = approveOne(key);
        last = approval;
        return approval;
      },
      onUndo: (key) {
        final undo = undoOne(key);
        last = undo;
        return undo;
      },
    );
    await last;
    if (!mounted || !changed) return;
    final items = [for (final w in written.values) ...w];
    _lastApproved = items;
    if (items.isNotEmpty) _sayApproved(items.length, 0, folderSet);
    await _compare();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    ref.listen(runControllerProvider(_key), _onRunState);
    final state = ref.watch(runControllerProvider(_key));
    final data = _data ?? (state.phase == RunPhase.idle ? null : ResultsData.fromRun(state));
    final showing = state.isBusy && !state.cancelling || state.phase == RunPhase.error && _data == null
        ? state.errorMessage
        : null;
    return LeaveGuard(
      reason: state.isBusy
          ? state.cancelling
              ? 'This run is stopping. This takes a moment.'
              : 'This run is still going. Wait for it to finish, or cancel it (⌘.).'
          : _approving
              ? 'Approving captures. This takes a moment.'
              : null,
      child: Scaffold(
        backgroundColor: c.surface0,
        body: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ScreenHeader(
                title: testNameOf(widget.testPath),
                busy: state.isBusy || _loading || _comparing || _approving,
                actions: _actions(state),
                narrow: 900,
              ),
              const SizedBox(height: 2),
              _facts(state, data),
              if (_error ?? showing case final message?) ...[
                const SizedBox(height: FuzzSpace.sm),
                FuzzErrorBanner(message: message),
              ],
              const SizedBox(height: FuzzSpace.md),
              Expanded(child: _body(state, data)),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _actions(RunState state) {
    final c = context.fuzz;
    if (state.isBusy) {
      return [
        Tooltip(
          message: state.cancelling ? '' : 'Stops the run (⌘.)',
          child: OutlinedButton.icon(
            key: const Key('cancel-run'),
            onPressed: state.cancelling ? null : _cancel,
            icon: const Icon(Icons.stop_circle_outlined, size: 18),
            label: Text(state.cancelling ? 'Cancelling…' : 'Cancel'),
          ),
        ),
      ];
    }
    final data = _data;
    final idle = !_loading && !_comparing && !_approving;
    final review = _shown?.toReview ?? const <ResultCapture>[];
    final toApprove = _toApprove;
    final reviewing = data != null && data.captures.any((c) => c.toReview);
    final ran = data != null || state.isTerminal || _toRun;
    final run = _approving || _runNext ? null : _run;
    const icon = Icon(Icons.play_arrow, size: 18);
    const gap = SizedBox(width: 8);
    final unfinished =
        data == null && (state.phase == RunPhase.cancelled || state.phase == RunPhase.error);
    final latest = (!ran || unfinished) &&
        idle &&
        (ref.watch(nextUpProvider(widget.project.path)).valueOrNull?.tests ?? const [])
            .any((t) => t.path == widget.testPath && t.ranAt != null);
    final headed = ref.watch(watchRunProvider);
    final runFirst = _toRun || !reviewing;
    final runLabel = Text(ran ? 'Run again' : 'Run test');
    final view = idle && review.isNotEmpty ? () => _view(review.first) : null;
    const compare = Icon(Icons.compare_outlined, size: 18);
    return [
      Tooltip(
        message: headed
            ? 'A visible Chromium window opens so you can watch the run. '
                'Clicks are slowed slightly so they are easy to follow.'
            : 'The run is headless: faster, but you cannot see what is happening.',
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Watch run', style: FuzzText.label.copyWith(color: c.textSecondary)),
            Switch(
              key: const Key('watch-run'),
              value: headed,
              onChanged: (v) => ref.read(watchRunProvider.notifier).set(v),
            ),
          ],
        ),
      ),
      gap,
      if (_lastApproved.isNotEmpty) ...[
        Tooltip(
          message: 'Puts back the baselines the last approval replaced (⌘Z)',
          child: TextButton.icon(
            key: const Key('undo-approval'),
            onPressed: idle ? _undoApproval : null,
            icon: const Icon(Icons.undo, size: 16),
            label: const Text('Undo approval'),
          ),
        ),
        gap,
      ],
      if (widget.onEdit != null) ...[
        TextButton.icon(
          key: const Key('edit-test'),
          onPressed: idle ? _edit : null,
          icon: const Icon(Icons.edit_outlined, size: 16),
          label: const Text('Edit'),
        ),
        gap,
      ],
      if (latest) ...[
        OutlinedButton(onPressed: _openLatest, child: const Text('Latest results')),
        gap,
      ],
      Tooltip(
        message: _runNext ? 'It starts once the last results are in.' : '⌘R',
        child: runFirst
            ? FilledButton.icon(onPressed: run, icon: icon, label: runLabel)
            : OutlinedButton.icon(onPressed: run, icon: icon, label: runLabel),
      ),
      if (reviewing) ...[
        gap,
        OutlinedButton.icon(
          key: const Key('approve-selected'),
          onPressed: idle && toApprove.isNotEmpty ? _approveSelected : null,
          icon: const Icon(Icons.check, size: 18),
          label: Text(_approveLabel(toApprove, review)),
        ),
        gap,
        if (runFirst)
          OutlinedButton.icon(
            key: const Key('review-changes'),
            onPressed: view,
            icon: compare,
            label: Text(_reviewLabel(review)),
          )
        else
          FilledButton.icon(
            key: const Key('review-changes'),
            onPressed: view,
            icon: compare,
            label: Text(_reviewLabel(review)),
          ),
      ],
    ];
  }

  /// `Review 15 changes`, or captures where some have no baseline to have
  /// changed from.
  static String _reviewLabel(List<ResultCapture> review) {
    final changed =
        review.every((c) => ResultFilter.ofCapture(c.verdict!) == ResultFilter.changed);
    final what = changed ? 'change' : 'capture';
    return 'Review ${review.length} $what${review.length == 1 ? '' : 's'}';
  }

  /// `Approve all 15`, or `Approve 3` when some captures shown are left out.
  static String _approveLabel(Set<CaptureKey> picked, List<ResultCapture> review) {
    final all = {for (final c in review) c.key};
    final everything = picked.length > 1 && picked.length == all.length && picked.containsAll(all);
    return everything ? 'Approve all ${picked.length}' : 'Approve ${picked.length}';
  }

  /// What was run, against which site, when, and its files in Finder.
  Widget _facts(RunState run, ResultsData? data) {
    final c = context.fuzz;
    final result = _result;
    final style = FuzzText.caption.copyWith(color: c.textSecondary);
    final latest = result == null || _comparing
        ? null
        : ref
            .watch(nextUpProvider(widget.project.path))
            .valueOrNull
            ?.tests
            .where((t) => t.path == widget.testPath)
            .firstOrNull;
    final ranAt = latest?.ranAt;
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (data != null) Text(data.size, style: style),
        if (ranAt != null) Text('ran ${agoLabel(ranAt, DateTime.now())}', style: style),
        if (run.phase == RunPhase.finished)
          if (run.took case final took?) Text('took ${clockLabel(took)}', style: style),
        if (latest?.edited ?? false)
          Text('the test has changed since: run it again to see how it does now',
              key: const Key('edited-since'), style: style.copyWith(color: c.textPrimary)),
        if (_report?.environment case final env?)
          Text('${env.environment} · ${env.host}', style: style),
        RevealPath(
          key: const Key('reveal-test'),
          path: resolveInProject(widget.project.path, widget.testPath),
          label: 'Test file',
        ),
        if (result != null)
          RevealPath(key: const Key('reveal-run'), path: result.runDir, label: 'Run folder'),
        if (_report?.baselinesDir case final dir?)
          RevealPath(key: const Key('reveal-baselines'), path: dir, label: 'Baselines folder'),
      ],
    );
  }

  Widget _body(RunState state, ResultsData? data) {
    if (_loading && data == null) {
      return const FuzzStateCard(
        kind: FuzzStateKind.loading,
        title: 'Opening the latest results…',
        message: 'Reading the run and comparing it with the baselines.',
      );
    }
    if (data == null) {
      return const FuzzStateCard(
        kind: FuzzStateKind.empty,
        title: 'Ready to run',
        message: '"Run test" goes through the test in a browser. '
            'What it finds shows here as it goes.',
      );
    }
    final nothingYet = state.isBusy && data.isEmpty && !data.hasVariants;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ResultsSummary(
          data: data,
          run: state,
          finished: _data != null,
          comparing: _comparing,
        ),
        const SizedBox(height: FuzzSpace.md),
        Expanded(
          child: nothingYet
              ? FuzzStateCard(
                  kind: FuzzStateKind.loading,
                  title: state.phase == RunPhase.starting
                      ? 'Starting the browser…'
                      : 'Driving the browser…',
                  message: 'Running the test against the page.',
                )
              : _details(state, data),
        ),
      ],
    );
  }

  Widget _details(RunState state, ResultsData data) {
    final c = context.fuzz;
    final filters = data.filters;
    final filter = filters.containsKey(_filter) ? _filter : ResultFilter.all;
    final shown = data.shown(filter, _pickedRows);
    final security = data.security.where((f) => shown.inPicked(f.variant)).toList();
    final dialogs = data.dialogs.where((d) => shown.inPicked(d.variant)).toList();
    final outcomes = data.outcomes.where((o) => shown.has(o.variant)).toList();
    final assertions = shown.has(null) ? data.assertions : const <RunAssertion>[];
    final spam = data.spamChecks.where((s) => shown.has(s.variant)).toList();
    final skipped = data.skippedRuns.where((s) => shown.has(s.variant)).toList();
    final blocked = data.blocked.where((r) => shown.has(r.variant)).toList();
    final sandbox = data.sandbox.where((r) => shown.has(r.variant)).toList();
    final chips = (filters[ResultFilter.all] ?? 0) > 1
        ? ResultFilterChips(
            filters: filters,
            selected: filter,
            onSelect: (f) => _change(() {
              _filter = f;
              _pickedRows.clear();
            }),
          )
        : null;
    return ListView(
      children: [
        if (security.isNotEmpty || dialogs.isNotEmpty)
          SecurityFindingsPanel(findings: security, dialogs: dialogs),
        if (data.strips.isNotEmpty && shown.inPicked(null)) PageStripsPanel(strips: data.strips),
        if (data.hasVariants) ...[
          ?chips,
          VariantGrid(
            rows: shown.rows,
            total: data.rows.length,
            live: state.isBusy,
            selected: data.compared ? _pickedRows : null,
            onToggle: (id) => _change(() {
              if (!_pickedRows.add(id)) _pickedRows.remove(id);
            }),
            onClearSelection: () => _change(_pickedRows.clear),
            captures: data.rowCaptures,
            onOpenCapture: _approving ? null : _view,
            onCompare: data.compared && !_approving
                ? (id) {
                    final first = data.captures
                        .where((c) => c.key.variant == id && c.toReview)
                        .firstOrNull;
                    if (first != null) _view(first);
                  }
                : null,
          ),
        ],
        if (outcomes.isNotEmpty || assertions.isNotEmpty)
          FindingsPanel(
            outcomes: outcomes,
            assertions: assertions,
            novalidate: data.novalidate,
            choices: data.choices,
            fold: data.hasVariants,
          ),
        if (spam.isNotEmpty || skipped.isNotEmpty)
          SpamChecksPanel(checks: spam, skipped: skipped),
        if (blocked.isNotEmpty) BlockedRequestsPanel(requests: blocked),
        if (sandbox.isNotEmpty) SandboxRequestsPanel(requests: sandbox),
        if (!data.hasVariants) ?chips,
        if (data.compared && _report?.baselinesDir == null && data.captures.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              'No baselines yet: approving saves them in baselines/ beside the project.',
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
          ),
        for (final capture in shown.captures)
          if (capture.verdict != 'pass')
            CaptureCard(
            capture: capture,
            onOpen: (mode) => _view(capture, mode),
            selected: _selected.contains(capture.key),
            onSelected: _approving
                ? null
                : (v) => _change(() =>
                    v ? _selected.add(capture.key) : _selected.remove(capture.key)),
          ),
        if (shown.captures.where((c) => c.verdict == 'pass').toList() case final passed
            when passed.isNotEmpty)
          PassedCaptures(captures: passed, onOpen: _view),
        LoggedErrorsPanel(data: data, has: shown.has),
      ],
    );
  }
}

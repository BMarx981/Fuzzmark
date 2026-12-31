import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import 'providers.dart';

/// Identifies a single run job — the (project, test) pair the RunScreen
/// is looking at. Records give us structural equality for free so
/// `.family` deduplicates identical keys.
typedef RunJobKey = ({String projectPath, String testRelativePath});

enum RunPhase { idle, starting, running, finished, cancelled, error }

/// Where one variant's run is: `running`, then `ran`, `stopped` at
/// [stepIndex], or `skipped` for [reason]. A variant not yet started has none.
class VariantProgress {
  const VariantProgress(this.status, {this.stepIndex, this.reason});

  final String status;
  final int? stepIndex;
  final String? reason;

  bool get isRunning => status == 'running';
}

class RunState {
  const RunState({
    this.phase = RunPhase.idle,
    this.handle,
    this.testName,
    this.totalSteps = 0,
    this.viewports = const [],
    this.stepsDone = 0,
    this.captures = const [],
    this.consoleErrors = const [],
    this.pageErrors = const [],
    this.failedRequests = const [],
    this.blockedRequests = const [],
    this.sandboxRequests = const [],
    this.spamChecks = const [],
    this.outcomes = const [],
    this.assertions = const [],
    this.securityFindings = const [],
    this.dialogs = const [],
    this.result,
    this.errorMessage,
    this.attached = false,
    this.variantIds = const [],
    this.variantProgress = const {},
    this.variantErrors = const {},
    this.startedAt,
    this.endedAt,
    this.cancelling = false,
  });

  final RunPhase phase;
  final JobHandle? handle;
  final String? testName;
  final int totalSteps;
  final List<String> viewports;
  final int stepsDone;
  final List<RunCapture> captures;
  final List<RunConsoleMessage> consoleErrors;
  final List<String> pageErrors;
  final List<RunFailedRequest> failedRequests;
  final List<RunBlockedRequest> blockedRequests;
  final List<RunSandboxRequest> sandboxRequests;

  /// Spam checks so far; one still `retrying` is the wait under way.
  final List<RunSpamCheck> spamChecks;
  final List<RunOutcome> outcomes;
  final List<RunAssertion> assertions;

  /// Security findings so far, live from `security_finding` events.
  final List<RunSecurityFinding> securityFindings;

  /// Dialogs the page opened by itself so far.
  final List<RunDialog> dialogs;
  final RunResult? result;
  final String? errorMessage;

  /// True when this state follows a job another client started (Claude),
  /// rather than one this controller started.
  final bool attached;

  /// The control (`default`) and each variant, in run order; empty for a
  /// test without variants.
  final List<String> variantIds;
  final Map<String, VariantProgress> variantProgress;

  /// Console errors, page errors, and failed requests so far, by variant.
  final Map<String, int> variantErrors;

  /// When the run started and ended, for how long it takes. The start of a
  /// run another client started is null until the engine has said.
  final DateTime? startedAt;
  final DateTime? endedAt;

  /// True from Cancel until the run has stopped, which waits for the step
  /// it is on.
  final bool cancelling;

  /// How long the run took; null while it goes.
  Duration? get took => switch ((startedAt, endedAt)) {
        (final from?, final to?) => to.difference(from),
        _ => null,
      };

  bool get hasVariants => variantIds.isNotEmpty;

  /// Variants that finished, ran or not, out of [variantIds].
  int get variantsDone =>
      variantProgress.values.where((p) => !p.isRunning).length;

  bool get isBusy => phase == RunPhase.starting || phase == RunPhase.running;
  bool get isTerminal =>
      phase == RunPhase.finished ||
      phase == RunPhase.cancelled ||
      phase == RunPhase.error;

  RunState copyWith({
    RunPhase? phase,
    JobHandle? handle,
    String? testName,
    int? totalSteps,
    List<String>? viewports,
    int? stepsDone,
    List<RunCapture>? captures,
    List<RunConsoleMessage>? consoleErrors,
    List<String>? pageErrors,
    List<RunFailedRequest>? failedRequests,
    List<RunBlockedRequest>? blockedRequests,
    List<RunSandboxRequest>? sandboxRequests,
    List<RunSpamCheck>? spamChecks,
    List<RunOutcome>? outcomes,
    List<RunAssertion>? assertions,
    List<RunSecurityFinding>? securityFindings,
    List<RunDialog>? dialogs,
    RunResult? result,
    String? errorMessage,
    bool? attached,
    List<String>? variantIds,
    Map<String, VariantProgress>? variantProgress,
    Map<String, int>? variantErrors,
    DateTime? startedAt,
    DateTime? endedAt,
    bool? cancelling,
  }) {
    return RunState(
      phase: phase ?? this.phase,
      handle: handle ?? this.handle,
      testName: testName ?? this.testName,
      totalSteps: totalSteps ?? this.totalSteps,
      viewports: viewports ?? this.viewports,
      stepsDone: stepsDone ?? this.stepsDone,
      captures: captures ?? this.captures,
      consoleErrors: consoleErrors ?? this.consoleErrors,
      pageErrors: pageErrors ?? this.pageErrors,
      failedRequests: failedRequests ?? this.failedRequests,
      blockedRequests: blockedRequests ?? this.blockedRequests,
      sandboxRequests: sandboxRequests ?? this.sandboxRequests,
      spamChecks: spamChecks ?? this.spamChecks,
      outcomes: outcomes ?? this.outcomes,
      assertions: assertions ?? this.assertions,
      securityFindings: securityFindings ?? this.securityFindings,
      dialogs: dialogs ?? this.dialogs,
      result: result ?? this.result,
      errorMessage: errorMessage ?? this.errorMessage,
      attached: attached ?? this.attached,
      variantIds: variantIds ?? this.variantIds,
      variantProgress: variantProgress ?? this.variantProgress,
      variantErrors: variantErrors ?? this.variantErrors,
      startedAt: startedAt ?? this.startedAt,
      endedAt: endedAt ?? this.endedAt,
      cancelling: cancelling ?? this.cancelling,
    );
  }

  /// The run ended in [phase].
  RunState ended(RunPhase phase, {String? errorMessage}) => copyWith(
        phase: phase,
        errorMessage: errorMessage,
        endedAt: DateTime.now(),
        cancelling: false,
      );
}

/// Appends [incoming] spam checks to [existing]. A final check replaces the
/// `retrying` entry for the same step and viewport, so each wait shows once.
List<RunSpamCheck> mergeSpamChecks(
    List<RunSpamCheck> existing, List<RunSpamCheck> incoming) {
  final out = [...existing];
  for (final check in incoming) {
    final i = check.isRetrying
        ? -1
        : out.lastIndexWhere((c) =>
            c.isRetrying &&
            c.stepIndex == check.stepIndex &&
            c.viewport == check.viewport);
    if (i >= 0) {
      out[i] = check;
    } else {
      out.add(check);
    }
  }
  return out;
}

class RunController extends StateNotifier<RunState> {
  RunController(this._api, this._key) : super(const RunState());

  final FuzzmarkApi _api;
  final RunJobKey _key;
  StreamSubscription<RunEvent>? _sub;

  static const _flushWindow = Duration(milliseconds: 50);
  Timer? _flushTimer;
  final List<RunCapture> _bufCaptures = [];
  final List<RunConsoleMessage> _bufConsole = [];
  final List<String> _bufPage = [];
  final List<RunFailedRequest> _bufFailed = [];
  final List<RunBlockedRequest> _bufBlocked = [];
  final List<RunSandboxRequest> _bufSandbox = [];
  final List<RunSpamCheck> _bufSpam = [];
  final List<RunOutcome> _bufOutcomes = [];
  final List<RunAssertion> _bufAssertions = [];
  final List<RunSecurityFinding> _bufSecurity = [];
  final List<RunDialog> _bufDialogs = [];
  int _bufStepsDone = 0;
  String? _bufTestName;
  int? _bufTotalSteps;
  List<String>? _bufViewports;
  RunPhase? _bufTerminalPhase;
  RunResult? _bufResult;
  String? _bufErrorMessage;
  List<String>? _bufVariantIds;
  final Map<String, VariantProgress> _bufProgress = {};
  final Map<String, int> _bufVariantErrors = {};

  void _countError(String? variant) {
    final id = variant ?? controlVariant;
    _bufVariantErrors[id] = (_bufVariantErrors[id] ?? 0) + 1;
  }

  Future<void> start({bool headed = false, int? slowMoMs}) async {
    if (state.isBusy) return;
    await _sub?.cancel();
    _sub = null;
    state = RunState(phase: RunPhase.starting, startedAt: DateTime.now());
    try {
      final handle = await _api.startRun(
        projectPath: _key.projectPath,
        testRelativePath: _key.testRelativePath,
        headed: headed,
        slowMoMs: slowMoMs,
      );
      _follow(handle);
      if (state.cancelling) await _stop(handle);
    } catch (exc) {
      state = state.ended(RunPhase.error, errorMessage: exc.toString());
    }
  }

  /// Follow a run job that is already going, such as one Claude started.
  /// The engine replays the job's events from the start, so progress and
  /// captures so far appear at once. Attaching to the job already followed
  /// is a no-op; a run this controller started keeps going if busy.
  Future<void> attach(String jobId) async {
    if (state.handle?.jobId == jobId) return;
    if (state.isBusy) return;
    await _sub?.cancel();
    _sub = null;
    _flushTimer?.cancel();
    _flushTimer = null;
    _clearBuffers();
    state = const RunState(phase: RunPhase.running, attached: true);
    _follow(JobHandle(jobId: jobId, kind: 'run'));
    try {
      final job = await _api.fetchJob(jobId);
      if (!mounted || state.handle?.jobId != jobId || job.startedAt <= 0) return;
      state = state.copyWith(
        startedAt: DateTime.fromMillisecondsSinceEpoch((job.startedAt * 1000).round()),
      );
    } catch (_) {
      return;
    }
  }

  void _follow(JobHandle handle) {
    state = state.copyWith(phase: RunPhase.running, handle: handle);
    _sub = _api.streamRunEvents(handle).listen(
      _onEvent,
      onError: _onStreamError,
      onDone: _onStreamDone,
    );
  }

  /// Asks the run to stop. One that is still starting stops as soon as the
  /// engine has it.
  Future<void> cancel() async {
    if (!state.isBusy || state.cancelling) return;
    state = state.copyWith(cancelling: true);
    if (state.handle case final handle?) await _stop(handle);
  }

  /// A run that couldn't be asked to stop goes on, and can be asked again.
  Future<void> _stop(JobHandle handle) async {
    try {
      await _api.cancelJob(handle.jobId);
    } catch (exc) {
      if (!mounted || !state.isBusy) return;
      state = state.copyWith(cancelling: false, errorMessage: exc.toString());
    }
  }

  /// Reset back to idle, dropping any in-flight subscription. Screens call
  /// this when they want a fresh state before starting again.
  void reset() {
    _sub?.cancel();
    _sub = null;
    _flushTimer?.cancel();
    _flushTimer = null;
    _clearBuffers();
    state = const RunState();
  }

  void _onEvent(RunEvent event) {
    final terminal = _bufferEvent(event);
    if (terminal) {
      _flushTimer?.cancel();
      _flushTimer = null;
      _flush();
    } else {
      _flushTimer ??= Timer(_flushWindow, _flush);
    }
  }

  bool _bufferEvent(RunEvent event) {
    switch (event) {
      case RunJobStarted():
        return false;
      case RunStarted(
          :final testName,
          :final totalSteps,
          :final viewports,
          :final variants,
        ):
        _bufTestName = testName;
        _bufTotalSteps = totalSteps;
        _bufViewports = viewports;
        _bufVariantIds = variants;
        return false;
      case RunVariantStarted(:final variant):
        _bufProgress[variant] = const VariantProgress('running');
        return false;
      case RunVariantFinished(:final variant, :final status, :final stepIndex, :final reason):
        _bufProgress[variant] =
            VariantProgress(status, stepIndex: stepIndex, reason: reason);
        return false;
      case RunStepStarted():
        return false;
      case RunStepFinished():
        _bufStepsDone += 1;
        return false;
      case RunCaptureEvent(:final capture):
        _bufCaptures.add(capture);
        return false;
      case RunConsoleErrorEvent(:final message, :final variant):
        _bufConsole.add(message);
        _countError(variant);
        return false;
      case RunPageErrorEvent(:final message, :final variant):
        _bufPage.add(message);
        _countError(variant);
        return false;
      case RunFailedRequestEvent(:final request, :final variant):
        _bufFailed.add(request);
        _countError(variant);
        return false;
      case RunBlockedRequestEvent(:final request):
        _bufBlocked.add(request);
        return false;
      case RunSandboxRequestEvent(:final request):
        _bufSandbox.add(request);
        return false;
      case RunSpamCheckEvent(:final check):
        _bufSpam.add(check);
        return false;
      case RunOutcomeEvent(:final outcome):
        _bufOutcomes.add(outcome);
        return false;
      case RunAssertionEvent(:final assertion):
        _bufAssertions.add(assertion);
        return false;
      case RunSecurityFindingEvent(:final finding):
        _bufSecurity.add(finding);
        return false;
      case RunDialogEvent(:final dialog):
        _bufDialogs.add(dialog);
        return false;
      case RunFinished(:final result):
        _bufTerminalPhase = RunPhase.finished;
        _bufResult = result;
        return true;
      case RunCancelled():
        _bufTerminalPhase = RunPhase.cancelled;
        return true;
      case RunErrored(:final message):
        _bufTerminalPhase = RunPhase.error;
        _bufErrorMessage = message;
        return true;
      case RunUnknownEvent():
        return false;
    }
  }

  void _flush() {
    _flushTimer = null;
    if (_bufCaptures.isEmpty &&
        _bufConsole.isEmpty &&
        _bufPage.isEmpty &&
        _bufFailed.isEmpty &&
        _bufBlocked.isEmpty &&
        _bufSandbox.isEmpty &&
        _bufSpam.isEmpty &&
        _bufOutcomes.isEmpty &&
        _bufAssertions.isEmpty &&
        _bufSecurity.isEmpty &&
        _bufDialogs.isEmpty &&
        _bufStepsDone == 0 &&
        _bufProgress.isEmpty &&
        _bufTestName == null &&
        _bufTerminalPhase == null) {
      return;
    }
    final ends = _bufTerminalPhase != null;
    state = state.copyWith(
      phase: _bufTerminalPhase,
      endedAt: ends ? DateTime.now() : null,
      cancelling: ends ? false : null,
      testName: _bufTestName,
      totalSteps: _bufTotalSteps,
      viewports: _bufViewports,
      stepsDone:
          _bufStepsDone == 0 ? null : state.stepsDone + _bufStepsDone,
      captures: _bufCaptures.isEmpty
          ? null
          : [...state.captures, ..._bufCaptures],
      consoleErrors: _bufConsole.isEmpty
          ? null
          : [...state.consoleErrors, ..._bufConsole],
      pageErrors:
          _bufPage.isEmpty ? null : [...state.pageErrors, ..._bufPage],
      failedRequests: _bufFailed.isEmpty
          ? null
          : [...state.failedRequests, ..._bufFailed],
      blockedRequests: _bufBlocked.isEmpty
          ? null
          : [...state.blockedRequests, ..._bufBlocked],
      sandboxRequests: _bufSandbox.isEmpty
          ? null
          : [...state.sandboxRequests, ..._bufSandbox],
      spamChecks:
          _bufSpam.isEmpty ? null : mergeSpamChecks(state.spamChecks, _bufSpam),
      outcomes: _bufOutcomes.isEmpty
          ? null
          : [...state.outcomes, ..._bufOutcomes],
      assertions: _bufAssertions.isEmpty
          ? null
          : [...state.assertions, ..._bufAssertions],
      securityFindings: _bufSecurity.isEmpty
          ? null
          : [...state.securityFindings, ..._bufSecurity],
      dialogs: _bufDialogs.isEmpty ? null : [...state.dialogs, ..._bufDialogs],
      result: _bufResult,
      errorMessage: _bufErrorMessage,
      variantIds: _bufVariantIds,
      variantProgress: _bufProgress.isEmpty
          ? null
          : {...state.variantProgress, ..._bufProgress},
      variantErrors: _bufVariantErrors.isEmpty
          ? null
          : {
              ...state.variantErrors,
              for (final e in _bufVariantErrors.entries)
                e.key: (state.variantErrors[e.key] ?? 0) + e.value,
            },
    );
    _clearBuffers();
  }

  void _clearBuffers() {
    _bufCaptures.clear();
    _bufConsole.clear();
    _bufPage.clear();
    _bufFailed.clear();
    _bufBlocked.clear();
    _bufSandbox.clear();
    _bufSpam.clear();
    _bufOutcomes.clear();
    _bufAssertions.clear();
    _bufSecurity.clear();
    _bufDialogs.clear();
    _bufStepsDone = 0;
    _bufTestName = null;
    _bufTotalSteps = null;
    _bufViewports = null;
    _bufTerminalPhase = null;
    _bufResult = null;
    _bufErrorMessage = null;
    _bufVariantIds = null;
    _bufProgress.clear();
    _bufVariantErrors.clear();
  }

  void _onStreamError(Object exc, StackTrace _) {
    if (state.isTerminal) return;
    _flushTimer?.cancel();
    _flushTimer = null;
    _clearBuffers();
    state = state.ended(RunPhase.error, errorMessage: exc.toString());
  }

  void _onStreamDone() {
    _sub = null;
    if (state.isTerminal) return;
    _flushTimer?.cancel();
    _flushTimer = null;
    _clearBuffers();
    state = state.ended(
      RunPhase.error,
      errorMessage: 'run job stream closed before a terminal event',
    );
  }

  @override
  void dispose() {
    _flushTimer?.cancel();
    _sub?.cancel();
    super.dispose();
  }
}

final runControllerProvider = StateNotifierProvider.autoDispose
    .family<RunController, RunState, RunJobKey>(
  (ref, key) => RunController(ref.read(apiProvider), key),
);

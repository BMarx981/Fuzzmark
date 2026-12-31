import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/errors.dart';
import '../state/drafts.dart';
import '../state/journey.dart';
import '../state/providers.dart';
import '../state/test_names.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';
import 'add_page_dialog.dart';
import 'enter_submits.dart';
import 'form_choice_dialog.dart';
import 'journey_filmstrip.dart';
import 'page_picture.dart';
import 'page_thumb.dart';
import 'project_frame.dart';
import 'saved_test_edit.dart';
import 'test_builder_screen.dart' show SavedTestDialog;
import 'screen_keys.dart';

/// Builds a journey by walking the site: the pages it goes through in a
/// filmstrip across the top, and below it the page selected there, with its
/// links, buttons, and fields outlined on the picture and listed beside it.
/// Clicking one on the last page runs it in the walk and adds the step; each
/// new page gets a capture. A step added to an earlier page goes before the
/// one that leaves it, and the journey replays. Record in a browser opens a
/// window on the journey so far, and what the user does there joins the steps
/// as they go. The journey saves as a test.
class JourneyBuilderScreen extends ConsumerStatefulWidget {
  const JourneyBuilderScreen({
    super.key,
    required this.project,
    required this.startUrl,
    required this.onClose,
    required this.onProjectUpdated,
    this.onRunTest,
    this.returnLabel = 'Back to project',
    this.idea,
    this.draft,
    this.edit,
    this.onEdited,
    this.pages = const {},
  });

  /// The saved journey to change: the builder opens with its steps, or with
  /// the changes to them left unsaved, replays them, and saves over it.
  final SavedTestFile? edit;

  /// Called as an edit closes the builder: whether it saved a change, and
  /// whether to run the journey now.
  final void Function({required bool saved, required bool run})? onEdited;

  /// The scan's pages by URL, for the pictures of pages the links lead to.
  final PagesByUrl pages;
  final FuzzmarkProject project;
  final String startUrl;

  /// A journey the scan suggested: the builder opens with its steps and
  /// replays them, so every page shows before anything is saved.
  final JourneyIdea? idea;

  /// A journey left before it was saved: the builder opens with its steps
  /// and replays them.
  final Draft? draft;
  final VoidCallback onClose;
  final ValueChanged<FuzzmarkProject> onProjectUpdated;
  final ValueChanged<String>? onRunTest;
  final String returnLabel;

  @override
  ConsumerState<JourneyBuilderScreen> createState() => _JourneyBuilderScreenState();
}

class _JourneyBuilderScreenState extends ConsumerState<JourneyBuilderScreen>
    with ScreenKeys<JourneyBuilderScreen> {
  /// How far down each page picture its content goes, by screenshot path.
  final _contentFractions = <String, double?>{};

  /// The height of [page] worth showing, in page pixels. Reads the
  /// screenshot the first time; until then the whole page shows.
  double _shownHeight(WalkPage page) {
    if (!_contentFractions.containsKey(page.screenshot)) {
      _contentFractions[page.screenshot] = null;
      contentFraction(page.screenshot).then((f) {
        if (mounted && f != null) setState(() => _contentFractions[page.screenshot] = f);
      });
    }
    return shownPageHeight(
      pageHeight: page.height,
      fraction: _contentFractions[page.screenshot],
      elementBottoms: [
        for (final cta in page.ctas)
          if (cta.box case final b?) b.y + b.height,
        for (final f in page.fields)
          if (f.box case final b?) b.y + b.height,
      ],
    );
  }

  late final FuzzmarkApi _api = ref.read(apiProvider);
  late final Drafts _drafts = ref.read(draftsProvider);
  late final Journey _journey = switch ((_left, widget.edit, widget.idea)) {
    (final draft?, _, _) => Journey.fromDraft(draft.data),
    (_, final edit?, _) => Journey.fromTest(edit.test),
    (_, _, final idea?) => Journey.fromIdea(idea)..name = _free(idea.name),
    _ => Journey(name: _free(defaultJourneyName(widget.startUrl))),
  };

  String _free(String name) => freeTestName(name, widget.project.tests);

  /// Files the engine said are there already, which the project doesn't list.
  final _found = <String>{};

  /// Whether the project has another test with this journey's name.
  bool get _nameTaken =>
      !_editing && testNameTaken(_journey.name, [...widget.project.tests, ..._found]);

  /// What was left unsaved: a new journey, or changes to the saved one.
  late final Draft? _left = switch (widget.edit) {
    final edit? => _drafts.editOf(widget.project.path, edit.path),
    null => widget.draft,
  };
  late final String _draftId = switch (widget.edit) {
    final edit? => Drafts.editId(widget.project.path, edit.path),
    null => _left?.id ?? 'journey-${DateTime.now().microsecondsSinceEpoch}',
  };

  bool get _editing => widget.edit != null;

  /// What the saved journey's file held when these changes to it began.
  late String? _version = _left?.data['version'] as String? ?? widget.edit?.version;

  /// Whether to say the changes left unsaved were brought back.
  late bool _resumed = _editing && _left != null;

  /// The journey as the builder opened it, before the user changed anything,
  /// and as last looked at: only a changed journey is kept as a draft.
  late String? _untouched = switch (widget.edit) {
    final edit? => jsonEncode(Journey.fromTest(edit.test).toTest()),
    null => _left == null ? null : '',
  };
  String? _seen;
  late final TextEditingController _name = TextEditingController(text: _journey.name);
  final TextEditingController _filter = TextEditingController();

  String? _walkId;
  WalkPage? _page;

  /// The step that opened the page selected in the filmstrip; null follows
  /// the journey's last page.
  JourneyStep? _selected;

  /// Whether the list of steps is open.
  bool _stepsOpen = false;

  /// The page selected in the filmstrip: its place among the journey's
  /// pages, and whether it is the last, where the walk stands.
  ({JourneyPage page, int index, bool last})? get _viewed {
    final pages = _journey.pages;
    if (pages.isEmpty) return null;
    var i = pages.indexWhere((p) => identical(p.arrival, _selected));
    if (i < 0) i = pages.length - 1;
    return (page: pages[i], index: i, last: i == pages.length - 1);
  }

  /// Whether a step that goes on to another page can be added: only where
  /// the journey ends.
  bool get _canGoOn => _whyNoGoOn == null;

  /// What the walk is doing, while it does it.
  String? _busy;
  String? _error;

  /// Whether [_error] is about a change that Undo takes back.
  bool _undoFixes = false;

  /// Runs out once the user stops moving steps or pressing Undo: the journey
  /// replays then, once for all of it. Null when no replay is due.
  Timer? _due;

  /// The journey, and the steps the browser runs, as they were before the
  /// changes the due replay is for.
  JourneyMark? _dueMark;
  List<(JourneyStep, String)> _dueWalked = const [];

  /// How long after a change a replay waits for another.
  static const _pause = Duration(milliseconds: 600);
  bool _saving = false;
  bool _saved = false;

  /// A recording, from Record in a browser until its steps have replayed.
  _Recording? _recording;

  bool get _isRecording => _recording != null;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _keepDraft();
  }

  /// Keeps the journey as a draft whenever it has changed, so leaving the
  /// builder, or quitting, loses nothing and asks nothing. A journey put back
  /// as it was opened needs none.
  void _keepDraft() {
    if (_busy != null || _saving || _saved || _journey.steps.isEmpty) return;
    // A saved test may type a password, which is never written to disk here.
    if (_journey.steps.any((s) => s.error?.contains('is a password field') ?? false)) return;
    final now = jsonEncode(_journey.toTest());
    if (now == _seen) return;
    _seen = now;
    _untouched ??= now;
    if (now == _untouched) {
      _drafts.drop(_draftId);
      return;
    }
    final start = _journey.steps.first.step['url'] as String;
    _drafts.keep(Draft(
      id: _draftId,
      kind: DraftKind.journey,
      projectPath: widget.project.path,
      title: _journey.name.isEmpty ? defaultJourneyName(start) : _journey.name,
      page: start,
      test: widget.edit?.path,
      data: {..._journey.toDraft(), 'version': ?_version},
      at: DateTime.now(),
    ));
  }

  @override
  void dispose() {
    final recording = _recording;
    if (recording != null) {
      recording.sub?.cancel();
      final job = recording.job;
      if (job != null) unawaited(_api.cancelJob(job.jobId).catchError((_) {}));
    }
    final id = _walkId;
    if (id != null) _api.closeWalk(id).then((_) {}, onError: (_) {});
    _due?.cancel();
    _name.dispose();
    _filter.dispose();
    super.dispose();
  }

  /// Why nothing can be done with the walk now; null when something can.
  String? get _whyBusy => switch (_busy) {
        final busy? => '$busy. This takes a moment.',
        _ when _saving => 'Saving the journey.',
        _ when _recording?.phase == _RecordPhase.opening => 'The recording window is opening.',
        _ when _isRecording => 'Stop the recording first.',
        _ when _page == null => 'The page hasn\'t opened.',
        _ when _due != null => 'The journey is about to replay.',
        _ => null,
      };

  /// Why Save is off; null while it can be pressed.
  String? get _whyNoSave =>
      _whyBusy ?? (_editing && !_changed ? 'Nothing has changed since the journey was saved.' : null);

  @override
  ScreenKey get onSave {
    final why = _whyNoSave;
    return (press: why != null ? null : _editing ? _saveEdit : _save, whyOff: why);
  }

  /// Runs a saved journey, saving its changes first. A new one is run from
  /// the dialog that follows its first save.
  @override
  ScreenKey get onRun {
    final why = _editing ? _whyBusy : 'Save the journey first (⌘S), then run it.';
    return (press: why != null ? null : () => _saveEdit(run: true), whyOff: why);
  }

  /// Why a step can't be added now; null when it can.
  String? get _whyNoAdd =>
      _whyBusy ??
      (_journey.failedAt == null
          ? null
          : 'A step no longer works. Edit or remove it, or undo, first.');

  /// Why a step that goes on to another page can't be added; null when it
  /// can.
  String? get _whyNoGoOn =>
      _whyNoAdd ??
      (_viewed!.last
          ? null
          : 'The journey already goes on from this page. This works on its last page.');

  bool get _canAdd => _whyNoAdd == null;

  /// Whether pages and steps can be moved: not while the walk is busy, a
  /// recording is open, or the journey saves.
  bool get _canMove => _busy == null && !_saving && !_isRecording && _page != null;

  /// Whether a capture, check, or wait can be added: in the walk, or at the
  /// moment the user has reached in a recording's window.
  bool get _canAddHere => _canAdd || _recording?.phase == _RecordPhase.recording;

  Future<void> _run(String what, Future<void> Function() work) async {
    _due?.cancel();
    setState(() {
      _due = null;
      _dueMark = null;
      _busy = what;
      _error = null;
      _undoFixes = false;
    });
    try {
      await work();
    } catch (e) {
      _error = walkStepError(rawError(e));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _start() {
    if (widget.idea != null || _left != null || _editing) {
      return _run('Walking the journey', () async {
        await _rebuild();
      });
    }
    return _run('Opening ${widget.startUrl}', () async {
        final state = await _api.openWalk(projectPath: widget.project.path, url: widget.startUrl);
        _walkId = state.walkId;
        final action = _journey.newAction();
        _journey.add({'kind': 'visit', 'url': widget.startUrl}, action)
          ..opened = state.page.url
          ..page = state.page;
        _journey.addCapture(pageSlug(state.page.url), action);
        _page = state.page;
      });
  }

  /// A walk is gone when it idled out or another walk took its place (404),
  /// or lost its page (409); a fresh one replays the journey.
  static bool _walkGone(EngineApiException e) => e.statusCode == 404 || e.statusCode == 409;

  Future<String> _freshWalk() async {
    final opened = await _api.openWalk(projectPath: widget.project.path, url: widget.startUrl);
    _journey.forgetPages();
    return _walkId = opened.walkId!;
  }

  /// Replays the whole journey and marks a step that no longer works.
  Future<WalkState> _rebuild() async {
    Future<WalkState> replay(String id) => _api.rebuildWalk(id, _journey.flow());
    WalkState state;
    final id = _walkId;
    try {
      state = await replay(id ?? await _freshWalk());
    } on EngineApiException catch (e) {
      if (id == null || !_walkGone(e)) rethrow;
      state = await replay(await _freshWalk());
    }
    _journey
      ..applyReplay(state.replayed)
      ..show(state.page)
      ..nameSteps();
    _page = state.page;
    if (_journey.failedAt case final failed?) {
      final step = _journey.steps[failed];
      final at = _journey.pages.where((p) => p.steps.contains(step) || identical(p.arrival, step));
      _selected = at.first.arrival;
      _stepsOpen = true;
    }
    return state;
  }

  /// Runs [step] in the walk, replaying the journey first in a fresh walk when
  /// the old one is gone. Null when the replay stopped at a step.
  Future<WalkState?> _walkStep(Map<String, dynamic> step) async {
    final id = _walkId;
    if (id != null) {
      try {
        return await _api.walkStep(id, step);
      } on EngineApiException catch (e) {
        if (!_walkGone(e)) rethrow;
      }
    }
    _walkId = null;
    final replay = await _rebuild();
    if (replay.failedAt != null) return null;
    return _api.walkStep(_walkId!, step);
  }

  Future<void> _addWalkStep(
    Map<String, dynamic> step, {
    String? target,
    ListPosition? list,
    String? itemSelector,
  }) async {
    if (!_canAdd) return;
    final viewed = _viewed!;
    if (!viewed.last) {
      await _insertWalkStep(viewed.page, step, target: target);
      return;
    }
    await _run('Running the step', () async {
      final before = _page?.url;
      final state = await _walkStep(step);
      if (state == null) return;
      final action = _journey.newAction();
      final added = _journey.add(state.step ?? step, action,
          target: target, list: list, itemSelector: itemSelector)
        ..page = state.page;
      _page = state.page;
      if (isNewPage(before, state.page.url)) {
        added.opened = state.page.url;
        _journey.addCapture(pageSlug(state.page.url), action);
      }
      _selected = null;
    });
  }

  /// Adds [step] to [page], an earlier page of the journey, and replays the
  /// journey with it. A step that doesn't run there is taken out again.
  Future<void> _insertWalkStep(JourneyPage page, Map<String, dynamic> step, {String? target}) async {
    await _run('Adding the step and replaying the journey', () async {
      final action = _journey.newAction();
      final added = _journey.add(step, action, target: target, at: _journey.endOf(page));
      final stepsOpen = _stepsOpen;
      try {
        await _rebuild();
      } on EngineApiException {
        _journey.revert();
        await _rebuild();
        rethrow;
      }
      if (added.status != JourneyStepStatus.failed) return;
      final why = added.error;
      _journey.revert();
      _stepsOpen = stepsOpen;
      _selected = page.arrival;
      await _rebuild();
      _error = why;
    });
  }

  /// Asks for a page's address and goes there, with a capture of the page it
  /// lands on. The dialog shows why the engine refused an address; when the
  /// journey has to replay first and stops at a step, the step says why.
  Future<void> _goTo() async {
    if (!_canAdd) return;
    await showDialog<bool>(
      context: context,
      builder: (_) => AddPageDialog.goTo(baseUrl: widget.project.baseUrl, add: _visit),
    );
  }

  /// Runs a visit to [url] in the walk, and answers why it could not.
  Future<String?> _visit(String url) async {
    await _run('Going to ${_pathOf(url)}', () async {
      final step = {'kind': 'visit', 'url': url};
      final state = await _walkStep(step);
      if (state == null) return;
      final action = _journey.newAction();
      _journey.add(state.step ?? step, action)
        ..opened = state.page.url
        ..page = state.page;
      _journey.addCapture(pageSlug(state.page.url), action);
      _page = state.page;
      _selected = null;
    });
    final error = _error;
    if (error != null && mounted) setState(() => _error = null);
    return error;
  }

  void _addLocal(Map<String, dynamic>? step) {
    if (!_canAddHere) return;
    setState(() {
      final action = _journey.newAction();
      final page = _isRecording ? null : _viewed!.page;
      final at = page == null ? null : _journey.endOf(page);
      if (step == null) {
        _journey.addCapture(pageSlug(_recording?.url ?? page!.url), action, at: at);
      } else {
        _journey.add(step, action, at: at);
      }
    });
  }

  /// Opens a browser window on the journey so far and records from there.
  Future<void> _startRecording() async {
    if (!_canGoOn) return;
    final recording = _Recording(
      since: _journey.newAction(),
      url: _page!.url,
      replaying: _journey.steps.where((s) => s.runsInWalk).length,
    );
    setState(() {
      _recording = recording;
      _error = null;
      _selected = null;
      _stepsOpen = true;
    });
    try {
      final job = await _api.startRecording(
        projectPath: widget.project.path,
        steps: _journey.flow(),
      );
      if (!mounted || !identical(_recording, recording)) {
        unawaited(_api.cancelJob(job.jobId).catchError((_) {}));
        return;
      }
      recording.job = job;
      recording.sub = _api.streamRecordEvents(job).listen(
            _onRecord,
            onError: (Object e) => _recordingEnded(
                failure: rawError(e)),
            onDone: () {
              if (_recording?.job != null) {
                _recordingEnded(failure: 'The engine stopped before the recording finished.');
              }
            },
          );
    } on EngineApiException catch (e) {
      if (mounted) {
        setState(() {
          _recording = null;
          _error = e.message;
        });
      }
    }
  }

  void _onRecord(RecordEvent event) {
    final recording = _recording;
    if (!mounted || recording == null) return;
    switch (event) {
      case RecordStarted(:final url, :final failedAt):
        if (failedAt != null) {
          final step = _journey.steps.elementAtOrNull(failedAt);
          final which = step == null
              ? ''
              : ' It stopped at "${describeStep(step, start: failedAt == 0)}".';
          _discard(recording);
          setState(() => _error = 'The journey so far did not replay in the recording window, '
              'so nothing was recorded.$which Try again, or check its steps.');
          return;
        }
        setState(() {
          recording.phase = _RecordPhase.recording;
          recording.url = url;
        });
      case RecordedStep():
        setState(() => _addRecorded(recording, event));
      case RecordPageChanged(:final url):
        setState(() {
          if (recording.captureDue != null && isNewPage(recording.url, url)) {
            _journey.steps
                .lastWhere((s) => s.action == recording.captureDue && s.runsInWalk)
                .opened = url;
            _journey.addCapture(pageSlug(url), recording.captureDue!);
          }
          recording.captureDue = null;
          recording.url = url;
        });
      case RecordNote(:final message):
        setState(() => _journey.steps.last.notes.add(message));
      case RecordFinished(:final stopped):
        _recordingEnded(
          notice: stopped == 'timeout' ? 'The recording stopped after an hour; its steps are kept.' : null,
        );
      case RecordCancelled():
        _discard(recording);
      case RecordFailed(:final message):
        _recordingEnded(failure: message);
      case RecordOpening() || RecordProgress():
        break;
    }
  }

  void _addRecorded(_Recording recording, RecordedStep event) {
    final replaces = event.replaces;
    if (replaces != null && replaces < recording.steps.length) {
      final old = recording.steps[replaces];
      final replacement = JourneyStep(
        step: event.step,
        action: old.action,
        target: event.target,
        list: event.list,
        itemSelector: event.itemSelector,
      )..opened = old.opened;
      _journey.replace(old, replacement);
      recording.steps[replaces] = replacement;
      return;
    }
    final action = _journey.newAction();
    recording.steps.add(_journey.add(event.step, action,
        target: event.target, list: event.list, itemSelector: event.itemSelector));
    final click = event.step['kind'] == 'interact' && event.step['action'] == 'click';
    recording.captureDue = click ? action : null;
  }

  /// Closes the window and keeps what it recorded.
  Future<void> _stopRecording() async {
    final recording = _recording;
    final job = recording?.job;
    if (recording == null || job == null || recording.phase == _RecordPhase.stopping) return;
    setState(() => recording.phase = _RecordPhase.stopping);
    try {
      await _api.finishRecording(job.jobId);
    } on EngineApiException catch (e) {
      _recordingEnded(failure: e.message);
    }
  }

  /// Closes the window and drops every step added since recording began.
  Future<void> _discardRecording() async {
    final job = _recording?.job;
    if (job == null) return;
    setState(() => _recording!
      ..phase = _RecordPhase.stopping
      ..cancelSent = true);
    try {
      await _api.cancelJob(job.jobId);
    } on EngineApiException catch (e) {
      _recordingEnded(failure: e.message);
    }
  }

  void _discard(_Recording recording) {
    recording.sub?.cancel();
    final job = recording.job;
    recording.job = null;
    if (job != null && !recording.cancelSent) {
      unawaited(_api.cancelJob(job.jobId).catchError((_) {}));
    }
    setState(() {
      _journey
        ..record()
        ..removeAfter(recording.since);
      _recording = null;
    });
  }

  /// The window is closed: replay the whole journey in the walk, which
  /// marks a recorded step that doesn't replay.
  void _recordingEnded({String? failure, String? notice}) {
    final recording = _recording;
    if (recording == null) return;
    recording.sub?.cancel();
    recording.job = null;
    _recording = null;
    if (!mounted) return;
    final recorded = _journey.steps.any((s) => s.action > recording.since && s.runsInWalk);
    if (!recorded) {
      setState(() {
        if (failure != null) _error = 'The recording stopped. ${plainError(failure)}';
      });
      if (notice != null) _snack(notice);
      return;
    }
    unawaited(_run(_replaying, () async {
      await _rebuild();
      if (failure != null) {
        _error = 'The recording stopped. ${plainError(failure)} The steps recorded before it are kept.';
      }
    }));
    if (notice != null) _snack(notice);
  }

  String get _replaying {
    final n = _journey.steps.where((s) => s.runsInWalk).length;
    return 'Replaying the journey, $n ${n == 1 ? 'step' : 'steps'}';
  }

  /// Replays the journey after a change, unless the steps the browser runs
  /// are as they were [before] it.
  Future<void> _replayFrom(List<(JourneyStep, String)> before) async {
    if (!listEquals(before, _journey.walked) || _journey.failedAt != null) {
      await _run(_replaying, _rebuild);
    } else {
      setState(() {});
    }
  }

  /// Makes [change], one of those people make several of in a row, and
  /// replays the journey once they pause: each replay runs every step and
  /// submits its forms again. Without a change to what the browser runs,
  /// nothing replays.
  void _changeQuickly(bool Function() change) {
    final mark = _dueMark ?? _journey.mark();
    final walked = _dueMark == null ? _journey.walked : _dueWalked;
    if (!change()) return;
    _due?.cancel();
    setState(() {
      _error = null;
      _undoFixes = false;
      if (listEquals(walked, _journey.walked) && _journey.failedAt == null) {
        _due = null;
        _dueMark = null;
        return;
      }
      _dueMark = mark;
      _dueWalked = walked;
      _due = Timer(_pause, _replayDue);
    });
  }

  /// Replays the journey after quick changes. When the engine can't, the
  /// journey goes back to how it was before them; a step that no longer
  /// works is marked, and Undo takes the last change back.
  Future<void> _replayDue() async {
    final mark = _dueMark;
    _due = null;
    _dueMark = null;
    // While the screen is on its way out nothing would show the replay.
    if (!mounted || mark == null || ModalRoute.of(context)?.isActive == false) return;
    await _run(_replaying, () async {
      final failed = _journey.failedAt;
      try {
        await _rebuild();
      } on EngineApiException {
        _journey.backTo(mark);
        try {
          await _rebuild();
        } on EngineApiException {
          _walkId = null;
        }
        rethrow;
      }
      if (failed == null && _journey.failedAt != null && _journey.undoes != null) {
        _error = 'After the change a step no longer works. Undo puts it back.';
        _undoFixes = true;
      }
    });
  }

  /// Whether the journey can be changed: not while the walk is busy, a
  /// recording is open, or it saves.
  bool get _canChange => _busy == null && !_saving && !_isRecording;

  /// Whether a step can be edited or removed: as [_canChange], and not while
  /// a replay is due. The walk needn't stand anywhere, so a journey whose
  /// start no longer opens can still be put right.
  bool get _canEdit => _canChange && _due == null;

  @override
  VoidCallback? get onUndo =>
      _canChange && _journey.undoes != null ? () => _changeQuickly(_journey.undo) : null;

  @override
  VoidCallback? get onRedo =>
      _canChange && _journey.redoes != null ? () => _changeQuickly(_journey.redo) : null;

  /// Moves the group of pages at [from] so it becomes the group at [to], and
  /// keeps its first page selected.
  void _moveGroup(int from, int to) {
    if (!_canMove) return;
    final first = _journey.groups[from].pages.first.arrival;
    _changeQuickly(() {
      if (!_journey.moveGroup(from, to)) return false;
      _selected = identical(first, _journey.pages.last.arrival) ? null : first;
      return true;
    });
  }

  /// Moves [step] to place [to] among the steps of its page that can move.
  void _moveStep(JourneyStep step, int to) {
    if (_canMove) _changeQuickly(() => _journey.moveStep(step, to));
  }

  /// Moves [step] one place up or down among its page's steps.
  void _nudgeStep(JourneyStep step, int by) {
    final page = _journey.pageOf(step);
    if (page != null) _moveStep(step, page.movable.indexOf(step) + by);
  }

  /// The steps panel's rows: each page's heading, then its steps.
  List<_StepsRow> _stepsRows() => [
        for (final (i, p) in _journey.pages.indexed) ...[
          (page: p, number: i + 1, step: null),
          if (p.arrival.kind == 'visit') (page: null, number: i + 1, step: p.arrival),
          for (final s in p.steps) (page: null, number: i + 1, step: s),
        ],
      ];

  /// A step dragged in the steps panel from row [from] to row [to]:
  /// it moves among its page's other steps, or says why it can't go there.
  void _dropStep(List<_StepsRow> rows, int from, int to) {
    final row = rows[from];
    final step = row.step;
    if (step == null || !_canMove) return;
    final why = _journey.whyStepStays(step);
    if (why != null) {
      _snack(why);
      return;
    }
    final page = _journey.pageOf(step)!;
    final moved = List.of(rows)
      ..removeAt(from)
      ..insert(to, row);
    final heading = moved.indexWhere((r) => identical(r.page?.arrival, page.arrival));
    var end = moved.indexWhere((r) => r.page != null, heading + 1);
    if (end < 0) end = moved.length;
    final movable = page.movable.toSet();
    final at = [
      for (final (i, r) in moved.indexed)
        if (movable.contains(r.step)) i,
    ];
    if (to <= heading || to >= end) {
      if (to != from) _snack('A step moves within its own page. To have it on another page, add it there.');
      return;
    }
    if (at.last - at.first != at.length - 1) {
      final leaving = page.leaving;
      _snack(leaving != null && to > moved.indexWhere((r) => identical(r.step, leaving))
          ? 'The step that goes on to the next page stays last, so put this one before it.'
          : 'A page\'s steps come after the step that opens it.');
      return;
    }
    final order = [for (final r in moved) if (movable.contains(r.step)) r.step!];
    _moveStep(step, order.indexOf(step));
  }

  Future<void> _clickCta(ExtractedCta cta) async {
    if (!_canGoOn || cta.disabled) return;
    final list = cta.list;
    var selector = cta.selector;
    if (list != null) {
      final position = await showDialog<bool>(
        context: context,
        builder: (_) => _ListChoiceDialog(name: _ctaName(cta), list: list),
      );
      if (position == null || !mounted) return;
      if (position) selector = list.selector;
    }
    await _addWalkStep(
      {'kind': 'interact', 'selector': selector, 'action': 'click'},
      target: cta.label,
      list: list,
      itemSelector: list == null ? null : cta.selector,
    );
  }

  Future<void> _useField(ExtractedField field) async {
    if (!_canAdd) return;
    if (field.type == 'password') {
      _snack('Logins come from the project\'s saved login, not from a journey. '
          'Log in on the project screen.');
      return;
    }
    if (field.kind == 'input' && field.type == 'file') {
      _snack('A journey can\'t upload files.');
      return;
    }
    final name = _fieldName(field);
    if (field.kind == 'input' && field.type == 'radio') {
      await _addWalkStep(
        {'kind': 'interact', 'selector': field.selector, 'action': 'check'},
        target: name,
      );
      return;
    }
    final step = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _FieldDialog(field: field, name: name),
    );
    if (step == null || !mounted) return;
    await _addWalkStep(step, target: name);
  }

  /// Asks the engine for a starter test of the form on the walk's page, then
  /// runs its steps in the walk, captures the page the submit leads to, and
  /// keeps its variants with the journey.
  Future<void> _testForm() async {
    if (!_canGoOn) return;
    StarterAnswer? answer;
    Future<StarterAnswer> ask({bool pick = false, String? form}) async {
      Future<StarterAnswer> call() => _api.starterTest(
            projectPath: widget.project.path,
            walkId: _walkId,
            pickForm: pick,
            form: form,
          );
      try {
        return await call();
      } on EngineApiException catch (e) {
        if (!_walkGone(e)) rethrow;
      }
      _walkId = null;
      final replay = await _rebuild();
      if (replay.failedAt != null) throw EngineApiException(409, 'A step no longer works.');
      return call();
    }

    await _run('Reading the form', () async => answer = await ask());
    if (answer == null || !mounted) return;
    var draft = answer!.draft;
    if (draft == null) {
      final pick = await chooseForm(context, answer!.forms);
      if (pick == null || !mounted) return;
      await _run('Reading the form', () async => draft = (await ask(pick: true, form: pick.form)).draft);
      if (draft == null || !mounted) return;
    }
    final starter = draft!;
    final fields = {for (final f in _page?.fields ?? const <ExtractedField>[]) f.selector: f};
    final steps = [
      for (final s in starter.flow)
        if (s['kind'] != 'visit' && s['kind'] != 'capture') s,
    ];
    if (steps.any((s) => fields[s['selector']]?.type == 'password')) {
      _snack('This form has a password field, and a journey never fills one. '
          'Test it from its page instead.');
      return;
    }
    if (starter.submitSelector == null) {
      _snack(starter.note ?? 'No button on the page submits this form.');
      return;
    }
    final go = await showDialog<bool>(
      context: context,
      builder: (_) => _TestFormDialog(starter: starter, journeyVariants: _journey.variantCount),
    );
    if (go != true || !mounted) return;

    await _run('Filling the form', () async {
      final action = _journey.newAction();
      try {
        for (final step in steps) {
          final before = _page?.url;
          final state = await _api.walkStep(_walkId!, step);
          final selector = step['selector'] as String?;
          final target = selector == starter.submitSelector
              ? starter.submitLabel
              : (fields[selector] == null ? null : _fieldName(fields[selector]!));
          final added = _journey.add(state.step ?? step, action, target: target)
            ..page = state.page;
          if (isNewPage(before, state.page.url)) added.opened = state.page.url;
          _page = state.page;
        }
      } on EngineApiException {
        _journey.revert();
        try {
          await _rebuild();
        } on EngineApiException {
          _walkId = null;
        }
        rethrow;
      }
      _journey.addCapture(pageSlug(_page!.url), action);
      _selected = null;
      final left = _journey.addVariants(action, starter.variants);
      if (left > 0) {
        _snack('$left variants were left off: a test holds at most ${Journey.maxVariants}.');
      }
    });
  }

  Future<void> _addCheckText() async {
    final text = await showDialog<String>(
      context: context,
      builder: (_) => const _TextDialog(
        title: 'Check text',
        label: 'Text the page shows',
        help: 'Each run checks this text is visible here.',
      ),
    );
    if (text == null || text.isEmpty || !mounted) return;
    _addLocal({'kind': 'expect', 'check': 'text_visible', 'text': text});
  }

  Future<void> _addWait() async {
    final seconds = await showDialog<String>(
      context: context,
      builder: (_) => const _TextDialog(
        title: 'Wait',
        label: 'Seconds',
        help: 'For time-based spam checks, such as Drupal Honeypot (5 s).',
        number: true,
      ),
    );
    final n = num.tryParse(seconds ?? '');
    if (n == null || n <= 0 || !mounted) return;
    if (_isRecording) {
      _addLocal({'kind': 'wait', 'seconds': n});
      return;
    }
    await _addWalkStep({'kind': 'wait', 'seconds': n});
  }

  Future<void> _editStep(JourneyStep s) async {
    if (!_canEdit) return;
    final edit = await showDialog<_StepEdit>(
      context: context,
      builder: (_) => _StepEditDialog(
        step: s,
        title: describeStep(s, start: identical(s, _journey.steps.first)),
        removes: _journey.addedWith(s),
        variants: _journey.variantsWith(s),
      ),
    );
    if (edit == null || !mounted) return;
    final before = _journey.walked;
    _journey.record();
    if (edit.remove) {
      _journey.removeAction(s.action);
    } else {
      s.step = edit.step!;
    }
    await _replayFrom(before);
  }

  void _removeCapture(JourneyStep capture) {
    if (!_canEdit) return;
    setState(() => _journey
      ..record()
      ..steps.remove(capture));
  }

  bool get _changed => _seen != null && _seen != _untouched;

  /// Puts the saved journey back as it is in its file. Undo brings the
  /// changes back.
  Future<void> _startOver() async {
    final before = _journey.walked;
    _journey.resetTo(Journey.fromTest(widget.edit!.test));
    _version = widget.edit!.version;
    _resumed = false;
    _selected = null;
    await _replayFrom(before);
  }

  /// Saves the changes over the journey they were made to. It keeps its name
  /// and its captures', so its baselines still match.
  Future<void> _saveEdit({bool run = false}) async {
    if (!_changed) {
      widget.onEdited?.call(saved: false, run: run);
      widget.onClose();
      return;
    }
    if (_journey.saveProblem() case final problem?) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await saveOver(
        context,
        _api,
        projectPath: widget.project.path,
        opened: widget.edit!,
        version: _version,
        test: _journey.toTest(),
      );
      if (saved == null) return;
      _saved = true;
      _drafts.drop(_draftId);
      if (!mounted) return;
      widget.onProjectUpdated(saved.project);
      setState(() => _saving = false);
      widget.onEdited?.call(saved: true, run: run);
      widget.onClose();
    } catch (e) {
      if (mounted) setState(() => _error = rawError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _save() async {
    _journey.name = _name.text.trim();
    final problem = _nameTaken
        ? '$nameTaken Give the journey another.'
        : _journey.saveProblem();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await _api.saveTest(projectPath: widget.project.path, test: _journey.toTest());
      _saved = true;
      _drafts.drop(_draftId);
      if (!mounted) return;
      widget.onProjectUpdated(saved.project);
      setState(() => _saving = false);
      final runNow = await showDialog<bool>(
        context: context,
        builder: (_) => SavedTestDialog(
          name: _journey.name,
          testPath: saved.testPath,
          returnLabel: widget.returnLabel,
          canRun: widget.onRunTest != null,
        ),
      );
      if (!mounted) return;
      widget.onClose();
      if (runNow == true) widget.onRunTest?.call(saved.testPath);
    } on EngineApiException catch (e) {
      if (!mounted) return;
      setState(() {
        if (e.message.contains('refusing to overwrite existing file')) {
          _found.add(testFileOf(_journey.name));
        }
        _error = e.message;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _snack(String message) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));

  static String _ctaName(ExtractedCta cta) =>
      cta.label?.isNotEmpty == true ? cta.label! : cta.selector;

  static String _fieldName(ExtractedField f) => f.label?.isNotEmpty == true
      ? f.label!
      : f.name?.isNotEmpty == true
          ? f.name!
          : f.selector;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final whyBusy = _whyBusy;
    return LeaveGuard(
      reason: _saving ? 'Saving the journey. This takes a moment.' : null,
      child: Scaffold(
        backgroundColor: c.surface0,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ScreenHeaderBar(
              header: ScreenHeader(
                title: switch ((widget.edit, widget.idea)) {
                  (final edit?, _) => 'Edit: ${edit.name}',
                  (_, final idea?) => 'Journey idea: ${idea.title}',
                  _ => 'New journey: ${_journey.name}',
                },
                actions: [
                  if (_editing) ...[
                    WhyOff(
                      whyBusy,
                      keys: '⌘R',
                      child: OutlinedButton.icon(
                        key: const Key('save-and-run'),
                        onPressed: onRun.press,
                        icon: const Icon(Icons.play_arrow, size: 18),
                        label: Text(_changed ? 'Save and run' : 'Run'),
                      ),
                    ),
                    const SizedBox(width: FuzzSpace.sm),
                  ],
                  WhyOff(
                    _whyNoSave,
                    keys: '⌘S',
                    child: FilledButton.icon(
                      onPressed: onSave.press,
                      icon: const Icon(Icons.save_outlined, size: 18),
                      label: Text(_editing ? 'Save changes' : 'Save'),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 2,
              child: _busy != null || _saving ? const LinearProgressIndicator(minHeight: 2) : null,
            ),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: FuzzErrorBanner(
                  message: error,
                  action: _undoFixes && onUndo != null
                      ? TextButton(
                          key: const Key('undo-the-change'),
                          onPressed: onUndo,
                          child: const Text('Undo'),
                        )
                      : null,
                  onDismiss: () => setState(() => _error = null),
                ),
              ),
            Expanded(
              child: LayoutBuilder(builder: (context, box) {
                final compact = box.maxHeight < 640;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      height: JourneyFilmstrip.heightOf(compact: compact) + FuzzSpace.md,
                      padding: const EdgeInsets.fromLTRB(16, FuzzSpace.md, 0, 0),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(width: 200, child: _nameColumn(context)),
                          const SizedBox(width: FuzzSpace.lg),
                          Expanded(child: _filmstrip(context, compact)),
                        ],
                      ),
                    ),
                    Divider(height: 1, thickness: 0.5, color: c.border),
                    if (_page != null || _isRecording) _addBar(context),
                    Expanded(child: _panes(context, box.maxWidth)),
                  ],
                );
              }),
            ),
          ],
        ),
      ),
    );
  }

  /// The journey's name, its steps' button, and Undo, beside the filmstrip.
  Widget _nameColumn(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 6),
          TextField(
            controller: _name,
            enabled: !_editing,
            decoration: InputDecoration(
              labelText: 'Journey name',
              helperText: _editing ? 'Kept, as its baselines go by it' : 'Names its captures too',
              errorText: _nameTaken ? 'Another test has this name' : null,
              isDense: true,
            ),
            inputFormatters: [FilteringTextInputFormatter.deny(RegExp(r'[\n\r]'))],
            onChanged: (v) => setState(() => _journey.name = v.trim()),
          ),
          const SizedBox(height: FuzzSpace.sm),
          TextButton.icon(
            key: const Key('steps-toggle'),
            onPressed: () => setState(() => _stepsOpen = !_stepsOpen),
            icon: const Icon(Icons.format_list_numbered, size: 16),
            label: Text(_stepsOpen ? 'Hide steps' : 'Show steps'),
          ),
          UndoButtons(
            onUndo: onUndo,
            onRedo: onRedo,
            undoes: _journey.undoes,
            redoes: _journey.redoes,
          ),
        ],
      );

  Widget _filmstrip(BuildContext context, bool compact) {
    final phase = _recording?.phase;
    return JourneyFilmstrip(
      groups: _journey.groups,
      onMoveGroup: _canMove ? _moveGroup : null,
      onStays: _snack,
      selected: _viewed?.index ?? 0,
      onSelect: (page) => setState(() {
        _selected = identical(page.arrival, _journey.pages.last.arrival) ? null : page.arrival;
      }),
      scanned: widget.pages,
      compact: compact,
      here: phase != null
          ? (phase == _RecordPhase.opening ? 'Opening the window' : 'Recording')
          : _whyNoAdd == null
              ? 'You are here'
              : null,
      trailing: Padding(
        padding: const EdgeInsets.only(right: FuzzSpace.lg),
        child: WhyOff(
          _whyNoAdd,
          child: OutlinedButton.icon(
            key: const Key('add-Go to an address'),
            onPressed: _canAdd ? _goTo : null,
            icon: const Icon(Icons.link, size: 16),
            label: const Text('Go to an address…'),
          ),
        ),
      ),
    );
  }

  /// What can be added to the selected page, and what the journey says of it.
  Widget _addBar(BuildContext context) {
    final c = context.fuzz;
    Widget add(Key key, String label, IconData icon, String? whyOff, VoidCallback onPressed) => WhyOff(
          whyOff,
          child: OutlinedButton.icon(
            key: key,
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            onPressed: whyOff == null ? onPressed : null,
            icon: Icon(icon, size: 16),
            label: Text(label),
          ),
        );
    final whyNoAdd = _whyNoAdd;
    final whyNotHere = _canAddHere ? null : whyNoAdd;
    final whyNoGoOn = _whyNoGoOn;
    final viewed = _viewed;
    final page = _isRecording ? null : viewed?.page;
    return Padding(
      key: const Key('add-bar'),
      padding: const EdgeInsets.fromLTRB(16, FuzzSpace.sm, 16, FuzzSpace.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (page != null)
            Padding(
              padding: const EdgeInsets.only(bottom: FuzzSpace.sm),
              child: Row(
                children: [
                  Text(_pathOf(page.url), style: FuzzText.mono.copyWith(color: c.textPrimary)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      page.shown?.title.isNotEmpty == true ? '"${page.shown!.title}"' : '',
                      overflow: TextOverflow.ellipsis,
                      style: FuzzText.body.copyWith(color: c.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              add(const Key('add-Capture'), 'Capture', Icons.photo_camera_outlined,
                  whyNotHere, () => _addLocal(null)),
              add(const Key('add-Check text'), 'Check text', Icons.text_fields,
                  whyNotHere, _addCheckText),
              add(const Key('add-Scroll'), 'Scroll', Icons.vertical_align_bottom,
                  whyNoAdd, () => _addWalkStep({'kind': 'scroll', 'to': 'bottom'})),
              add(const Key('add-Wait'), 'Wait', Icons.hourglass_empty, whyNotHere, _addWait),
              add(const Key('add-Test this form'), 'Test this form', Icons.edit_note,
                  whyNoGoOn ?? (_page!.fields.isEmpty ? 'This page has no form fields.' : null), _testForm),
              add(const Key('record'), 'Record in a browser', Icons.fiber_manual_record_outlined,
                  whyNoGoOn, _startRecording),
            ],
          ),
          if (!_editing && !_isRecording && !_journey.begun)
            Padding(
              key: const Key('how-to-begin'),
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'Click a link, a button, or a field on the picture below, or in the list beside it. '
                'Each click becomes a step, and each new page gets a capture. Save when the '
                'journey goes where you want.',
                style: FuzzText.body.copyWith(color: c.textSecondary),
              ),
            ),
          if (_resumed && _changed)
            Row(
              key: const Key('resumed-note'),
              children: [
                Expanded(
                  child: Text('Picked up where you left off. These changes aren\'t saved yet.',
                      style: FuzzText.caption.copyWith(color: c.textSecondary)),
                ),
                TextButton(
                  key: const Key('start-over'),
                  onPressed: _canChange ? () => unawaited(_startOver()) : null,
                  child: const Text('Start over'),
                ),
              ],
            ),
          if (_journey.variantCount > 0)
            Padding(
              key: const Key('journey-variants'),
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '${_journey.variantCount} variants try other values in the form, '
                'each in a run of its own: a run submits it ${_journey.variantCount + 1} times.',
                style: FuzzText.caption.copyWith(color: c.textSecondary),
              ),
            )
          else if (widget.idea?.testsForm == true && _page != null && _journey.failedAt == null)
            Padding(
              key: const Key('idea-form-note'),
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'This journey ends at a form: use Test this form to add its '
                'values, its submit, and a variant for each value to try.',
                style: FuzzText.caption.copyWith(color: c.textMuted),
              ),
            ),
        ],
      ),
    );
  }

  /// The steps when they are open, the selected page, and what it holds; a
  /// narrow window has room for the steps or the page's links, not both.
  Widget _panes(BuildContext context, double width) {
    final c = context.fuzz;
    final divider = VerticalDivider(width: 1, thickness: 0.5, color: c.border);
    final page = _page == null ? null : _viewed?.page.shown;
    // Each page starts at the top of its picture and of its links.
    final perPage = ObjectKey(_viewed?.page.arrival);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(height: 1, thickness: 0.5, color: c.border),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_stepsOpen) ...[
                SizedBox(width: 320, child: _stepsPanel(context)),
                divider,
              ],
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    KeyedSubtree(key: perPage, child: _pagePanel(context)),
                    if (_page != null && !_isRecording)
                      if (_busy ?? (_due == null ? null : 'Replaying once you pause') case final busy?)
                        Align(alignment: Alignment.topCenter, child: _busyPill(context, busy)),
                  ],
                ),
              ),
              if (page != null && !_isRecording && (!_stepsOpen || width >= 1080)) ...[
                divider,
                SizedBox(
                  width: 340,
                  child: KeyedSubtree(key: perPage, child: _elementLists(context, page)),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// What the walk is doing, over the page it is doing it on.
  Widget _busyPill(BuildContext context, String busy) {
    final c = context.fuzz;
    return IgnorePointer(
      child: Container(
        key: const Key('busy'),
        margin: const EdgeInsets.all(FuzzSpace.md),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: c.surface2,
          borderRadius: const BorderRadius.all(FuzzSpace.pillRadius),
          border: Border.all(color: c.borderStrong, width: 0.5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sync, size: 16, color: c.accentText),
            const SizedBox(width: FuzzSpace.sm),
            Flexible(
              child: Text(busy,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: FuzzText.body.copyWith(color: c.textPrimary)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stepsPanel(BuildContext context) {
    final c = context.fuzz;
    final failedAt = _journey.failedAt;
    final rows = _stepsRows();
    var number = 0;
    final numbers = {
      for (final r in rows)
        if (r.step case final s? when !s.isCapture) s: ++number,
    };
    final canMove = _canMove;
    return ReorderableListView.builder(
      key: const Key('steps-list'),
      padding: const EdgeInsets.all(16),
      buildDefaultDragHandles: false,
      header: Padding(
        padding: const EdgeInsets.only(bottom: FuzzSpace.sm),
        child: Text('STEPS', style: FuzzText.label.copyWith(color: c.textMuted)),
      ),
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_recording case final recording?)
            Padding(
              key: const Key('recording-here'),
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(
                  '${number + 1}  > ${recording.phase == _RecordPhase.opening ? 'opening the window' : 'recording'}'
                  ' (${_pathOf(recording.url)})',
                  style: FuzzText.body.copyWith(color: c.accentText)),
            )
          else if (_page != null && failedAt == null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text('${number + 1}  > you are here (${_page!.path})',
                  style: FuzzText.body.copyWith(color: c.accentText)),
            ),
          if (failedAt != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'A step no longer works. Edit or remove it, or undo, to go on.',
                style: FuzzText.caption.copyWith(color: c.dangerText),
              ),
            ),
        ],
      ),
      itemCount: rows.length,
      onReorderItem: (from, to) => _dropStep(rows, from, to),
      itemBuilder: (context, i) {
        final r = rows[i];
        if (r.page case final page?) {
          return KeyedSubtree(key: ValueKey(('page', page.arrival)), child: _pageHeading(context, page, r.number));
        }
        final s = r.step!;
        final why = _journey.whyStepStays(s);
        final Widget handle = why != null
            ? Tooltip(
                message: why,
                child: Icon(Icons.lock_outline, size: 14, color: c.textMuted),
              )
            : ReorderableDragStartListener(
                index: i,
                enabled: canMove,
                child: _StepHandle(canMove: canMove, onNudge: (by) => _nudgeStep(s, by)),
              );
        final Widget row = s.isCapture
            ? _captureRow(context, s, handle)
            : _stepRow(context, s, numbers[s]!, editable: numbers[s]! > 1 && !_isRecording, handle: handle);
        return KeyedSubtree(
          key: ObjectKey(s),
          child: why == null
              ? row
              : GestureDetector(
                  supportedDevices: const {
                    PointerDeviceKind.mouse,
                    PointerDeviceKind.touch,
                    PointerDeviceKind.stylus,
                  },
                  onPanStart: (_) => _snack(why),
                  child: row,
                ),
        );
      },
    );
  }

  /// A page's heading among the steps: its number and path.
  Widget _pageHeading(BuildContext context, JourneyPage page, int number) {
    final c = context.fuzz;
    return Padding(
      key: ValueKey('steps-page-$number'),
      padding: EdgeInsets.only(top: number == 1 ? 0 : FuzzSpace.sm, bottom: 2),
      child: Text('PAGE $number  ${_pathOf(page.url)}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: FuzzText.caption.copyWith(color: c.textMuted)),
    );
  }

  Widget _stepRow(BuildContext context, JourneyStep s, int number,
      {required bool editable, required Widget handle}) {
    final c = context.fuzz;
    final color = switch (s.status) {
      JourneyStepStatus.ok => c.textPrimary,
      JourneyStepStatus.failed => c.dangerText,
      JourneyStepStatus.notRun => c.textMuted,
    };
    final login = number == 1 && widget.project.hasLogin ? '  (logged in)' : '';
    return InkWell(
      key: ValueKey('step-$number'),
      onTap: editable ? () => _editStep(s) : null,
      borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                SizedBox(
                  width: 24,
                  child: Text('$number', style: FuzzText.body.copyWith(color: c.textMuted)),
                ),
                Expanded(
                  child: Text('${describeStep(s, start: number == 1)}$login',
                      style: FuzzText.body.copyWith(color: color)),
                ),
                if (s.status == JourneyStepStatus.failed)
                  Icon(Icons.error_outline, size: 16, color: c.dangerText),
                if (s.status == JourneyStepStatus.notRun)
                  Text('not run', style: FuzzText.caption.copyWith(color: c.textMuted)),
                const SizedBox(width: 6),
                if (editable) ...[
                  Tooltip(
                    message: 'Click to change or remove this step',
                    child: Icon(Icons.edit_outlined, size: 14, color: c.textMuted),
                  ),
                  const SizedBox(width: 6),
                ],
                handle,
              ],
            ),
            if (s.error case final error?)
              Padding(
                padding: const EdgeInsets.only(left: 24, top: 2),
                child: Text(plainError(error), style: FuzzText.caption.copyWith(color: c.dangerText)),
              ),
            for (final note in s.notes) _noteRow(context, note),
          ],
        ),
      ),
    );
  }

  /// Something a recording did not record after a step, and why.
  Widget _noteRow(BuildContext context, String note) {
    final c = context.fuzz;
    return Padding(
      key: const Key('record-note'),
      padding: const EdgeInsets.only(left: 24, top: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1, right: 4),
            child: Icon(Icons.info_outline, size: 13, color: c.textMuted),
          ),
          Expanded(child: Text(note, style: FuzzText.caption.copyWith(color: c.textSecondary))),
        ],
      ),
    );
  }

  static String _pathOf(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    final path = uri.path.isEmpty ? '/' : uri.path;
    return uri.hasQuery ? '$path?${uri.query}' : path;
  }

  /// The page pane while a recording's window is open.
  Widget _recordingPanel(BuildContext context, _Recording recording) {
    final c = context.fuzz;
    final opening = recording.phase == _RecordPhase.opening;
    final stopping = recording.phase == _RecordPhase.stopping;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Align(
        alignment: Alignment.topCenter,
        child: Container(
          key: const Key('recording-panel'),
          constraints: const BoxConstraints(maxWidth: 560),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: c.surface2,
            borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
            border: Border.all(color: c.border, width: 0.5),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: c.dangerBg,
                      borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
                    ),
                    child: Icon(Icons.fiber_manual_record, size: 18, color: c.dangerText),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      opening
                          ? 'Opening the browser window…'
                          : stopping
                              ? 'Closing the window…'
                              : 'Recording in the browser window',
                      style: FuzzText.heading.copyWith(color: c.textPrimary),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: FuzzSpace.md),
              Text(
                opening
                    ? recording.replaying > 1
                        ? 'It replays the journey so far (${recording.replaying} steps), '
                            'then records from where it ends.'
                        : 'It opens on ${_pathOf(recording.url)} and records from there.'
                    : 'Browse the site in that window. Each link or button you click, '
                        'field you fill, and choice you make joins the steps, and so '
                        'does a scroll that loads more. Each new page gets a capture.',
                style: FuzzText.body.copyWith(color: c.textPrimary),
              ),
              const SizedBox(height: FuzzSpace.sm),
              Text(
                'Capture, Check text, and Wait add a step at the page the window is on. '
                'When you are done, stop here or close the window: the whole journey '
                'then replays, and a step that doesn\'t is marked. Password and file '
                'fields are never recorded.',
                style: FuzzText.caption.copyWith(color: c.textSecondary),
              ),
              const SizedBox(height: FuzzSpace.lg),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: const Key('stop-recording'),
                    onPressed: opening || stopping || recording.job == null ? null : _stopRecording,
                    icon: const Icon(Icons.stop, size: 18),
                    label: const Text('Stop recording'),
                  ),
                  TextButton(
                    key: const Key('discard-recording'),
                    onPressed: stopping || recording.job == null ? null : _discardRecording,
                    child: const Text('Discard what it recorded'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _captureRow(BuildContext context, JourneyStep s, Widget handle) {
    final c = context.fuzz;
    final name = _journey.captureName(s);
    return Padding(
      padding: const EdgeInsets.only(left: 28, bottom: 2),
      child: Row(
        children: [
          Icon(Icons.photo_camera_outlined, size: 14, color: c.textSecondary),
          const SizedBox(width: 6),
          Expanded(
            child: Text('capture: $name',
                style: FuzzText.mono.copyWith(color: c.textSecondary, fontSize: 12)),
          ),
          IconButton(
            tooltip: 'Remove capture $name',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.close, size: 14, color: c.textMuted),
            onPressed: _canEdit ? () => _removeCapture(s) : null,
          ),
          Padding(padding: const EdgeInsets.only(right: 4), child: handle),
        ],
      ),
    );
  }

  Widget _pagePanel(BuildContext context) {
    final c = context.fuzz;
    if (_recording case final recording?) return _recordingPanel(context, recording);
    final page = _page;
    if (page == null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Align(
          alignment: Alignment.topCenter,
          child: _busy != null
              ? FuzzStateCard(
                  kind: FuzzStateKind.loading,
                  title: _journey.steps.length > 1 ? 'Walking the journey…' : 'Opening the page…',
                  message: _journey.steps.length > 1
                      ? '${_journey.steps.where((s) => s.runsInWalk).length} steps from ${widget.startUrl}'
                      : widget.startUrl,
                )
              : FuzzStateCard(
                  kind: FuzzStateKind.error,
                  title: 'The page did not open',
                  message: 'The error above says why.',
                  actionLabel: 'Try again',
                  actionIcon: Icons.refresh,
                  onAction: _start,
                ),
        ),
      );
    }
    final viewed = _viewed!.page;
    final shown = viewed.shown;
    if (shown == null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Align(
          alignment: Alignment.topCenter,
          child: Text(
            'The journey hasn\'t shown this page yet. It shows once the steps before it work.',
            key: const Key('page-not-shown'),
            style: FuzzText.body.copyWith(color: c.textSecondary),
          ),
        ),
      );
    }
    return _picture(context, shown, _shownHeight(shown));
  }

  /// The page's picture down to [shown] page pixels, with an outline on
  /// every element that can be clicked or filled.
  Widget _picture(BuildContext context, WalkPage page, double shown) {
    final c = context.fuzz;
    final leaving = _leavingSelector;
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth - 32;
      final scale = page.width > 0 ? width / page.width : 1.0;
      Widget outline(String key, ElementBox box, String label, VoidCallback onTap,
              {required bool enabled, bool marked = false}) =>
          Positioned(
            left: box.x * scale,
            top: box.y * scale,
            width: (box.width * scale).clamp(4, double.infinity),
            height: (box.height * scale).clamp(4, double.infinity),
            child: _Outline(key: ValueKey(key), label: label, enabled: enabled, marked: marked, onTap: onTap),
          );
      return SingleChildScrollView(
        key: const Key('page-picture'),
        padding: const EdgeInsets.all(16),
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(color: c.border, width: 0.5),
            borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
          ),
          clipBehavior: Clip.antiAlias,
          width: width,
          height: shown * scale,
          child: OverflowBox(
            alignment: Alignment.topCenter,
            minHeight: page.height * scale,
            maxHeight: page.height * scale,
            child: Stack(
            children: [
              Positioned.fill(
                child: Image.file(
                  File(page.screenshot),
                  fit: BoxFit.fill,
                  errorBuilder: (_, _, _) => ColoredBox(color: c.surface1),
                ),
              ),
              for (final cta in page.ctas)
                if (cta.box case final box? when !cta.disabled)
                  outline('outline-${cta.selector}', box, _ctaName(cta), () => _clickCta(cta),
                      enabled: _canGoOn, marked: _isCta(cta, leaving)),
              for (final field in page.fields)
                if (field.box case final box?)
                  outline('outline-${field.selector}', box, _fieldName(field),
                      () => _useField(field), enabled: _canAdd),
            ],
            ),
          ),
        ),
      );
    });
  }

  /// The selector the journey leaves the selected page by, when it does so
  /// with a click.
  String? get _leavingSelector => _viewed?.page.leaving?.step['selector'] as String?;

  static bool _isCta(ExtractedCta cta, String? selector) =>
      selector != null && (cta.selector == selector || cta.list?.selector == selector);

  /// The page a link leads to, as the scan saw it, or an icon when the scan
  /// has no picture of it or it leads nowhere else.
  Widget _linkPicture(BuildContext context, WalkPage page, ExtractedCta cta) {
    const width = 52.0;
    final href = cta.href;
    final base = Uri.tryParse(page.url);
    if (href != null && href.isNotEmpty && base != null) {
      final to = Uri.tryParse(href);
      final url = to == null ? null : base.resolveUri(to).toString();
      final scanned =
          url == null || !isNewPage(page.url, url) ? null : scannedPageAt(widget.pages, url);
      if (scanned?.picture != null) {
        return PagePeek(url: scanned!.url, page: scanned, width: width);
      }
    }
    return SizedBox(
      width: width,
      child: Icon(cta.kind == 'link' ? Icons.link : Icons.smart_button_outlined,
          size: 16, color: context.fuzz.textMuted),
    );
  }

  Widget _elementLists(BuildContext context, WalkPage page) {
    final c = context.fuzz;
    final filter = _filter.text.trim().toLowerCase();
    bool shown(String text) => filter.isEmpty || text.toLowerCase().contains(filter);
    final ctas = [for (final cta in page.ctas) if (shown(_ctaName(cta))) cta];
    final fields = [for (final f in page.fields) if (shown(_fieldName(f))) f];
    final leaving = _leavingSelector;
    final last = _viewed!.last;
    return ListView(
      key: const Key('page-elements'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      children: [
        if (!last) ...[
          Text(
            'The journey already goes on from this page, so its links and buttons are off. '
            'Fields, captures, checks, scrolls, and waits can still be added here.',
            style: FuzzText.caption.copyWith(color: c.textSecondary),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('show-last-page'),
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: () => setState(() => _selected = null),
              child: const Text('Show the last page'),
            ),
          ),
          const SizedBox(height: FuzzSpace.sm),
        ],
        TextField(
          controller: _filter,
          decoration: const InputDecoration(
            isDense: true,
            hintText: 'Filter',
            prefixIcon: Icon(Icons.filter_list, size: 16),
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: FuzzSpace.md),
        Text('LINKS AND BUTTONS (${page.ctas.length})',
            style: FuzzText.label.copyWith(color: c.textMuted)),
        for (final cta in ctas)
          ListTile(
            dense: true,
            enabled: _canGoOn && !cta.disabled,
            contentPadding: EdgeInsets.zero,
            horizontalTitleGap: 12,
            leading: _linkPicture(context, page, cta),
            trailing: _isCta(cta, leaving)
                ? Tooltip(
                    message: 'The journey goes on here',
                    child: Icon(Icons.arrow_forward,
                        key: const Key('goes-on-here'), size: 16, color: c.accentText),
                  )
                : null,
            title: Text(_ctaName(cta), maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              [
                switch (cta.list) {
                  final list? => 'item ${list.index} of ${list.count} in a list',
                  _ when cta.disabled => '${cta.kind}, disabled',
                  _ => cta.kind,
                },
                ?cta.href,
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => _clickCta(cta),
          ),
        const SizedBox(height: FuzzSpace.md),
        Text('FIELDS (${page.fields.length})', style: FuzzText.label.copyWith(color: c.textMuted)),
        for (final field in fields)
          ListTile(
            dense: true,
            enabled: _canAdd,
            contentPadding: EdgeInsets.zero,
            title: Text(_fieldName(field)),
            subtitle: Text(field.type ?? field.kind),
            onTap: () => _useField(field),
          ),
      ],
    );
  }
}

/// A step's handle: dragged, or with the keyboard on it moved by ⌥↑ and ⌥↓.
class _StepHandle extends StatefulWidget {
  const _StepHandle({required this.canMove, required this.onNudge});

  final bool canMove;

  /// Moves the step one place: -1 up, 1 down.
  final ValueChanged<int> onNudge;

  @override
  State<_StepHandle> createState() => _StepHandleState();
}

class _StepHandleState extends State<_StepHandle> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): () => widget.onNudge(-1),
        const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): () => widget.onNudge(1),
      },
      child: Focus(
        onFocusChange: (on) => setState(() => _focused = on),
        child: Tooltip(
          message: 'Drag to move it among this page\'s steps, or press ⌥↑ or ⌥↓ here',
          child: MouseRegion(
            cursor: widget.canMove ? SystemMouseCursors.grab : SystemMouseCursors.basic,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
                border: Border.all(color: _focused ? c.accentFill : Colors.transparent),
              ),
              child: Icon(Icons.drag_indicator,
                  key: const Key('step-drag'),
                  size: 16,
                  color: widget.canMove ? c.textSecondary : c.textMuted),
            ),
          ),
        ),
      ),
    );
  }
}

enum _RecordPhase { opening, recording, stopping }

/// A row of the steps panel: a page's heading, or one of its steps.
typedef _StepsRow = ({JourneyPage? page, int number, JourneyStep? step});

/// A recording in progress: its job, where the window is, and the steps it
/// has written so far, by the engine's index.
class _Recording {
  _Recording({required this.since, required this.url, required this.replaying});

  /// The last action before recording began; every later one is the
  /// recording's, and discarding it removes them.
  final int since;
  final int replaying;
  String url;
  _RecordPhase phase = _RecordPhase.opening;
  JobHandle? job;
  bool cancelSent = false;
  StreamSubscription<RecordEvent>? sub;
  final List<JourneyStep> steps = [];

  /// The action of a click whose page, when it changes, gets a capture.
  int? captureDue;
}

/// An element's outline on the page's picture; it fills in on hover.
class _Outline extends StatefulWidget {
  const _Outline({
    super.key,
    required this.label,
    required this.enabled,
    required this.onTap,
    this.marked = false,
  });

  final String label;
  final bool enabled;

  /// Drawn heavier: the journey goes on here.
  final bool marked;
  final VoidCallback onTap;

  @override
  State<_Outline> createState() => _OutlineState();
}

class _OutlineState extends State<_Outline> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final lit = widget.marked || _hover && widget.enabled;
    return Tooltip(
      message: widget.label,
      waitDuration: const Duration(milliseconds: 300),
      child: MouseRegion(
        cursor: widget.enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.enabled ? widget.onTap : null,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: lit ? c.accentFill.withValues(alpha: 0.15) : null,
              border: Border.all(
                color: c.accentFill.withValues(alpha: lit ? 1 : 0.5),
                width: lit ? 2 : 1,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Asks once whether a click on a list item follows this item or this
/// position on every run; pops true for the position.
class _ListChoiceDialog extends StatefulWidget {
  const _ListChoiceDialog({required this.name, required this.list});

  final String name;
  final ListPosition list;

  @override
  State<_ListChoiceDialog> createState() => _ListChoiceDialogState();
}

class _ListChoiceDialogState extends State<_ListChoiceDialog> with EnterSubmits<_ListChoiceDialog> {
  bool _position = false;

  @override
  VoidCallback? get onSubmit => () => Navigator.of(context).pop(_position);

  @override
  Widget build(BuildContext context) {
    final list = widget.list;
    return AlertDialog(
      title: Text('"${widget.name}" is item ${list.index} of ${list.count} in a list.'),
      content: SizedBox(
        width: 460,
        child: RadioGroup<bool>(
          groupValue: _position,
          onChanged: (v) => setState(() => _position = v ?? false),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              RadioListTile<bool>(
                value: false,
                title: const Text('This item, every run'),
                subtitle: const Text(
                    'Captures stay comparable; the step fails if the item is removed.'),
              ),
              RadioListTile<bool>(
                value: true,
                title: Text('The ${ordinal(list.index)} item of the list, every run'),
                subtitle: const Text(
                    'Follows whatever is in that place; its captures change when the list does.'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_position),
          child: const Text('Click'),
        ),
      ],
    );
  }
}

/// Asks what to do with a field and pops the step: a value to fill, an
/// option to choose, or whether to check a checkbox.
class _FieldDialog extends StatefulWidget {
  const _FieldDialog({required this.field, required this.name});

  final ExtractedField field;
  final String name;

  @override
  State<_FieldDialog> createState() => _FieldDialogState();
}

class _FieldDialogState extends State<_FieldDialog> with EnterSubmits<_FieldDialog> {
  final TextEditingController _value = TextEditingController();
  late final List<FieldOption> _options =
      widget.field.options.where((o) => o.value.isNotEmpty).toList();
  late String? _option = _options.firstOrNull?.value;
  bool _check = true;

  bool get _isSelect => widget.field.kind == 'select';
  bool get _isCheckbox => widget.field.kind == 'input' && widget.field.type == 'checkbox';

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  Map<String, dynamic>? _step() {
    final selector = widget.field.selector;
    if (_isSelect) {
      return _option == null
          ? null
          : {'kind': 'interact', 'selector': selector, 'action': 'select_option', 'value': _option};
    }
    if (_isCheckbox) {
      return {'kind': 'interact', 'selector': selector, 'action': _check ? 'check' : 'uncheck'};
    }
    return {'kind': 'fill', 'selector': selector, 'value': _value.text};
  }

  @override
  VoidCallback? get onSubmit => () => Navigator.of(context).pop(_step());

  @override
  Widget build(BuildContext context) {
    final Widget body;
    if (_isSelect) {
      body = DropdownButtonFormField<String>(
        initialValue: _option,
        decoration: const InputDecoration(labelText: 'Option'),
        items: [
          for (final o in _options)
            DropdownMenuItem(value: o.value, child: Text(o.label.isEmpty ? o.value : o.label)),
        ],
        onChanged: (v) => setState(() => _option = v),
      );
    } else if (_isCheckbox) {
      body = CheckboxListTile(
        value: _check,
        title: const Text('Checked'),
        onChanged: (v) => setState(() => _check = v ?? true),
      );
    } else {
      body = TextField(
        controller: _value,
        autofocus: true,
        maxLines: widget.field.kind == 'textarea' ? 4 : 1,
        decoration: const InputDecoration(
          labelText: 'Value',
          helperText: 'A journey fills known-good values; variants fuzz a form later.',
        ),
      );
    }
    return AlertDialog(
      title: Text(widget.name),
      content: SizedBox(width: 420, child: body),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_step()),
          child: Text(_isSelect ? 'Choose' : _isCheckbox ? 'Set' : 'Fill'),
        ),
      ],
    );
  }
}

/// Says what testing the form does before it does it: one submit now, in
/// the walk, and how many on every run.
class _TestFormDialog extends StatelessWidget {
  const _TestFormDialog({required this.starter, required this.journeyVariants});

  final StarterTest starter;

  /// Variants the journey already has, from another form.
  final int journeyVariants;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final variants = starter.variants.length;
    final total = journeyVariants + variants;
    final room = Journey.maxVariants - journeyVariants;
    return AlertDialog(
      title: const Text('Test this form'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'This fills the form with values it should accept and submits it '
              'with "${starter.submitLabel}" once now, in the walk.',
              style: FuzzText.body.copyWith(color: c.textPrimary),
            ),
            const SizedBox(height: FuzzSpace.sm),
            Text(
              variants == 0
                  ? 'Each run of the journey submits it once.'
                  : 'It adds $variants variants, each trying one other value. '
                      'Each run of the journey submits the form '
                      '${(total > Journey.maxVariants ? Journey.maxVariants : total) + 1} times.',
              style: FuzzText.body.copyWith(color: c.textSecondary),
            ),
            if (variants > room)
              Padding(
                padding: const EdgeInsets.only(top: FuzzSpace.sm),
                child: Text(
                  'A test holds at most ${Journey.maxVariants} variants, so '
                  '${variants - (room < 0 ? 0 : room)} will be left off.',
                  style: FuzzText.caption.copyWith(color: c.warningText),
                ),
              ),
            if (starter.leftOutNeedsNovalidate > 0)
              Padding(
                padding: const EdgeInsets.only(top: FuzzSpace.sm),
                child: Text(
                  '${starter.leftOutNeedsNovalidate} more would need "Bypass browser '
                  'validation", which a journey does not set, so they are left off.',
                  style: FuzzText.caption.copyWith(color: c.textMuted),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        FilledButton(
          key: const Key('test-form-go'),
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Fill and submit'),
        ),
      ],
    );
  }
}

class _TextDialog extends StatefulWidget {
  const _TextDialog({
    required this.title,
    required this.label,
    required this.help,
    this.number = false,
  });

  final String title;
  final String label;
  final String help;
  final bool number;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> with EnterSubmits<_TextDialog> {
  final TextEditingController _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  VoidCallback? get onSubmit => () => Navigator.of(context).pop(_text.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 400,
        child: TextField(
          controller: _text,
          autofocus: true,
          keyboardType:
              widget.number ? const TextInputType.numberWithOptions(decimal: true) : null,
          decoration: InputDecoration(labelText: widget.label, helperText: widget.help),
          onSubmitted: (v) => Navigator.of(context).pop(v.trim()),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_text.text.trim()),
          child: const Text('Add'),
        ),
      ],
    );
  }
}

/// An earlier step changed or removed in the step editor.
class _StepEdit {
  const _StepEdit.changed(Map<String, dynamic> this.step) : remove = false;
  const _StepEdit.removed()
      : step = null,
        remove = true;

  final Map<String, dynamic>? step;
  final bool remove;
}

/// Edits an earlier step: a fill's value, a choice's option, a wait's
/// seconds, a check's text, or whether a list click follows the item or the
/// position. Any step can be removed, with the capture it added.
class _StepEditDialog extends StatefulWidget {
  const _StepEditDialog({
    required this.step,
    required this.title,
    required this.removes,
    required this.variants,
  });

  final JourneyStep step;
  final String title;

  /// The steps removing this one takes with it, itself included, and how
  /// many variants go with them.
  final List<JourneyStep> removes;
  final int variants;

  /// How many of them the browser runs: more than one for a form's test.
  int get _runs => removes.where((s) => s.runsInWalk).length;

  /// What else goes when the step is removed; null when it goes alone.
  String? get _alsoRemoved {
    final captures = removes.where((s) => s.isCapture).length;
    if (_runs < 2) {
      final also = [
        if (captures > 0) 'the capture of the page it leads to',
        if (variants > 0)
          variants == 1 ? 'the variant that needs it' : 'the $variants variants that need it',
      ];
      return also.isEmpty ? null : 'Removing it also removes ${also.join(' and ')}.';
    }
    final what = [
      'its $_runs steps',
      if (captures > 0) 'its capture',
      if (variants > 0) variants == 1 ? 'its variant' : 'its $variants variants',
    ];
    final last = what.removeLast();
    return 'This step is part of the form\'s test. Removing it removes the whole test: '
        '${what.isEmpty ? last : '${what.join(', ')} and $last'}.';
  }

  @override
  State<_StepEditDialog> createState() => _StepEditDialogState();
}

class _StepEditDialogState extends State<_StepEditDialog> with EnterSubmits<_StepEditDialog> {
  late final Map<String, dynamic> _step = Map.of(widget.step.step);
  late final String? _key = switch (_step['kind']) {
    'fill' => 'value',
    'wait' => 'seconds',
    'expect' when _step['check'] == 'text_visible' => 'text',
    'interact' when _step['action'] == 'select_option' => 'value',
    _ => null,
  };
  late final TextEditingController _text =
      TextEditingController(text: _key == null ? '' : '${_step[_key] ?? ''}');
  late bool _position = widget.step.followsPosition;
  String? _problem;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _apply() {
    final s = widget.step;
    if (_key == 'seconds') {
      final n = num.tryParse(_text.text.trim());
      if (n == null || n <= 0) {
        setState(() => _problem = 'Enter a number above 0');
        return;
      }
      _step['seconds'] = n;
    } else if (_key != null) {
      _step[_key] = _text.text;
    }
    if (s.list != null) {
      _step['selector'] = _position ? s.list!.selector : s.itemSelector;
    }
    Navigator.of(context).pop(_StepEdit.changed(_step));
  }

  @override
  VoidCallback? get onSubmit => _key != null || widget.step.list != null ? _apply : null;

  @override
  Widget build(BuildContext context) {
    final list = widget.step.list;
    final editable = _key != null || list != null;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_key != null)
              TextField(
                controller: _text,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: switch (_key) {
                    'seconds' => 'Seconds',
                    'text' => 'Text the page shows',
                    _ => 'Value',
                  },
                  errorText: _problem,
                ),
              ),
            if (list != null)
              RadioGroup<bool>(
                groupValue: _position,
                onChanged: (v) => setState(() => _position = v ?? false),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const RadioListTile<bool>(value: false, title: Text('This item, every run')),
                    RadioListTile<bool>(
                      value: true,
                      title: Text('The ${ordinal(list.index)} item of the list, every run'),
                    ),
                  ],
                ),
              ),
            if (!editable)
              Text(_step['kind'] == 'visit'
                  ? 'To go to another page, remove this step and go to its address.'
                  : 'This step has nothing to change. Remove it, or keep it.'),
            const SizedBox(height: 8),
            const Text('The steps after it are kept and run again.'),
            if (widget._alsoRemoved case final also?) ...[
              const SizedBox(height: 8),
              Text(also, key: const Key('also-removed')),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(const _StepEdit.removed()),
          child: Text(widget._runs > 1 ? 'Remove the form\'s test' : 'Remove step'),
        ),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        if (editable) FilledButton(onPressed: _apply, child: const Text('Apply')),
      ],
    );
  }
}

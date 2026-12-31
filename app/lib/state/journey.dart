import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;

import '../api/client.dart';

/// How a step fared the last time the walk ran it.
enum JourneyStepStatus { ok, failed, notRun }

/// One step of a journey being built, as a test will save it, with what the
/// builder needs to show it.
class JourneyStep {
  JourneyStep({
    required this.step,
    required this.action,
    this.target,
    this.list,
    this.itemSelector,
    this.pageSlug,
    this.savedName,
  });

  /// The step as saved, except that a capture's name is filled in on save.
  Map<String, dynamic> step;

  /// Steps added by one user action share this number, so undoing or
  /// removing the action takes all of them: a click and the capture of the
  /// page it led to.
  final int action;

  /// What the element is called on the page, such as a link's text.
  String? target;

  /// For a click on a list item: the list, so the step can name this item
  /// ([itemSelector]) or this position ([ListPosition.selector]).
  ListPosition? list;
  String? itemSelector;

  /// For a capture: the name it was saved with, which it keeps, so its
  /// baseline still matches.
  final String? savedName;

  /// For a capture: the page it shows, as it appears in the capture's name.
  final String? pageSlug;

  /// For a capture: its number in its name, kept from the first move on, so
  /// a capture keeps its name, and its baseline, wherever it goes.
  int? number;

  JourneyStepStatus status = JourneyStepStatus.ok;
  String? error;

  /// The address of the page this step opened; null when it stayed on the
  /// page it was on. A step that opens a page starts a card in the filmstrip.
  String? opened;

  /// The page as it was after this step, when the walk has shown it.
  WalkPage? page;

  /// What a recording said after this step: something the user did there
  /// that records nothing, and why. Shown in the builder, never saved.
  final List<String> notes = [];

  String get kind => step['kind'] as String;

  bool get isCapture => kind == 'capture';

  /// Whether the walk's browser runs it; captures and checks change nothing
  /// in the browser, so they live only in the journey until it is saved.
  bool get runsInWalk => kind != 'capture' && kind != 'expect';

  /// A click on a list's nth item rather than on one item.
  bool get followsPosition => list != null && step['selector'] == list!.selector;
}

/// A page of a journey being built: the step that opened it and what the
/// journey does there. The click that goes on to the next page is one of its
/// [steps]; a visit that goes on by an address is not.
class JourneyPage {
  const JourneyPage({required this.arrival, required this.steps, required this.isStart});

  final JourneyStep arrival;
  final List<JourneyStep> steps;
  final bool isStart;

  /// The page as the walk last saw it, or null when it hasn't yet.
  WalkPage? get shown {
    for (final s in steps.reversed) {
      if (s.opened != null || s.page == null) continue;
      if (s.status == JourneyStepStatus.ok || arrival.status != JourneyStepStatus.ok) return s.page;
    }
    return arrival.page;
  }

  String get url => shown?.url ?? arrival.opened ?? arrival.step['url'] as String? ?? '';

  /// The click that goes on to the next page, if one does.
  JourneyStep? get leaving => steps.isNotEmpty && steps.last.opened != null ? steps.last : null;

  /// How the journey stands here: failed when one of its steps, or the visit
  /// that opens it, no longer works, and not run when the journey stops
  /// before it.
  JourneyStepStatus get status {
    if (steps.any((s) => s.status == JourneyStepStatus.failed)) return JourneyStepStatus.failed;
    if (arrival.status == JourneyStepStatus.failed && !isStart && arrival.kind != 'visit') {
      return JourneyStepStatus.notRun;
    }
    return arrival.status;
  }

  /// The steps that can be put in another order: all but the one that goes
  /// on to the next page.
  List<JourneyStep> get movable => [
        for (final s in steps)
          if (!identical(s, leaving)) s,
      ];
}

/// The start, or a page the journey goes to by its address, with the pages
/// clicked from it: they move as one, since each of those was reached from
/// the page before it. The start's group stays first.
class JourneyGroup {
  const JourneyGroup({required this.pages, required this.from, required this.to});

  final List<JourneyPage> pages;

  /// Its steps in the journey: from [from] up to, not including, [to].
  final int from;
  final int to;

  bool get isStart => from == 0;
}

/// Why [page] can't be moved on its own, or null when it starts a group
/// that can. [number] is its place in the journey, from 1.
String? whyPageStays(JourneyPage page, int number) {
  if (page.isStart) return 'The journey starts here, so this page stays first.';
  if (page.arrival.kind == 'visit') return null;
  return 'Reached from page ${number - 1} by ${_doing(page.arrival)}, '
      'so it stays right after that page.';
}

/// [step] as the middle of a sentence: `clicking "Menu"`.
String _doing(JourneyStep step) {
  const verbs = {
    'Click': 'clicking',
    'Submit': 'submitting',
    'Choose': 'choosing',
    'Check': 'checking',
    'Uncheck': 'unchecking',
    'Fill': 'filling',
  };
  final text = describeStep(step);
  final verb = text.split(' ').first;
  return verbs.containsKey(verb) ? '${verbs[verb]}${text.substring(verb.length)}' : text;
}

/// A journey as it stood before a change, so the change can be taken back.
class _Moment {
  _Moment({required this.steps, required this.states, required this.variants});

  final List<JourneyStep> steps;

  /// Each step's own state then: its saved form, its number, and the page it
  /// opened.
  final List<({String step, int? number, String? opened})> states;
  final Map<int, List<Map<String, dynamic>>> variants;

  bool same(_Moment other) =>
      listEquals(steps, other.steps) &&
      listEquals([for (final s in states) (s.step, s.number)],
          [for (final s in other.states) (s.step, s.number)]) &&
      jsonEncode([...variants.values]) == jsonEncode([...other.variants.values]);
}

/// A place in a journey's history to go back to.
class JourneyMark {
  JourneyMark._(this._now, this._past, this._future);

  final _Moment _now;
  final List<_Moment> _past;
  final List<_Moment> _future;
}

/// A journey being built: a test whose flow crosses pages, walked one step at
/// a time. Captures are named `<journey>-<n>-<page>`, so renaming the journey
/// renames them, all but those of a saved journey.
class Journey {
  Journey({required this.name});

  String name;

  /// What else a saved test holds, such as its viewports: the builder doesn't
  /// show it, and saving keeps it.
  Map<String, dynamic> rest = const {};
  final List<JourneyStep> steps = [];
  int _actions = 0;

  /// Variants a form's test added, by the action that added its steps, so
  /// removing those steps removes them too. Those a saved journey came with
  /// are under 0, and go with the steps they change.
  final Map<int, List<Map<String, dynamic>>> variants = {};

  static const maxVariants = 100;

  int get variantCount => variants.values.fold(0, (n, v) => n + v.length);

  /// Adds [added] under [action], renaming an id another variant already
  /// has, up to [maxVariants] in all. Answers how many were left off.
  int addVariants(int action, List<Map<String, dynamic>> added) {
    final taken = {
      'default',
      for (final v in variants.values.expand((v) => v)) (v['id'] as String).toLowerCase(),
    };
    final room = maxVariants - variantCount;
    final kept = <Map<String, dynamic>>[];
    for (final v in added.take(room < 0 ? 0 : room)) {
      final base = v['id'] as String;
      var id = base;
      for (var n = 2; taken.contains(id.toLowerCase()); n++) {
        id = '$base-$n';
      }
      taken.add(id.toLowerCase());
      kept.add({...v, 'id': id});
    }
    if (kept.isNotEmpty) variants.putIfAbsent(action, () => []).addAll(kept);
    return added.length - kept.length;
  }

  /// A number for the next user action's steps. What the action changes can
  /// be taken back with [undo].
  int newAction() {
    record();
    return ++_actions;
  }

  /// The journey before each change, the latest last, and after each one
  /// taken back.
  final List<_Moment> _past = [];
  final List<_Moment> _future = [];
  static const _maxPast = 200;

  _Moment _now() => _Moment(
        steps: List.of(steps),
        states: [
          for (final s in steps) (step: jsonEncode(s.step), number: s.number, opened: s.opened),
        ],
        variants: {for (final e in variants.entries) e.key: List.of(e.value)},
      );

  void _restore(_Moment m) {
    steps
      ..clear()
      ..addAll(m.steps);
    for (final (i, s) in m.steps.indexed) {
      s
        ..step = (jsonDecode(m.states[i].step) as Map).cast<String, dynamic>()
        ..number = m.states[i].number
        ..opened = m.states[i].opened;
    }
    variants
      ..clear()
      ..addAll({for (final e in m.variants.entries) e.key: List.of(e.value)});
  }

  /// Keeps the journey as it is, before a change to it. The start is never
  /// taken back, so nothing is kept before it.
  void record() {
    if (steps.isEmpty) return;
    _past.add(_now());
    if (_past.length > _maxPast) _past.removeAt(0);
    _future.clear();
  }

  /// Puts the journey back as it was at the last [record], as if the change
  /// had not been tried.
  void revert() {
    if (_past.isNotEmpty) _restore(_past.removeLast());
  }

  /// Where the journey stands, with what can be undone and redone from there,
  /// for [backTo].
  JourneyMark mark() => JourneyMark._(_now(), List.of(_past), List.of(_future));

  /// Puts the journey back as it was at [mark], as if nothing had been tried
  /// since.
  void backTo(JourneyMark mark) {
    _restore(mark._now);
    _past
      ..clear()
      ..addAll(mark._past);
    _future
      ..clear()
      ..addAll(mark._future);
  }

  /// Takes back the last change: an added or removed step, an edit, or a
  /// move. False when there is none.
  bool undo() => _step(_past, _future);

  /// Makes the last change taken back again.
  bool redo() => _step(_future, _past);

  bool _step(List<_Moment> from, List<_Moment> to) {
    final now = _now();
    while (from.isNotEmpty) {
      final m = from.removeLast();
      if (m.same(now)) continue;
      to.add(now);
      _restore(m);
      return true;
    }
    return false;
  }

  /// What [undo] would take back, in words, or null when there is nothing.
  String? get undoes => switch (_other(_past)) {
        final m? => _change(m.steps, m, steps, _now()),
        null => null,
      };

  /// What [redo] would make again, or null when there is nothing.
  String? get redoes => switch (_other(_future)) {
        final m? => _change(steps, _now(), m.steps, m),
        null => null,
      };

  _Moment? _other(List<_Moment> moments) {
    if (moments.isEmpty) return null;
    final now = _now();
    return moments.reversed.where((m) => !m.same(now)).firstOrNull;
  }

  String _change(List<JourneyStep> before, _Moment was, List<JourneyStep> after, _Moment now) {
    String name(JourneyStep s) => describeStep(s, captureName: (s) => s.pageSlug ?? 'page');
    String some(List<JourneyStep> steps) => switch (steps.where((s) => s.runsInWalk).length) {
          0 || 1 => name(steps.first),
          final n => '$n steps',
        };
    final had = before.toSet();
    final has = after.toSet();
    final added = [for (final s in after) if (!had.contains(s)) s];
    final removed = [for (final s in before) if (!has.contains(s)) s];
    if (added.isNotEmpty && removed.isEmpty) return 'added: ${some(added)}';
    if (removed.isNotEmpty && added.isEmpty) return 'removed: ${some(removed)}';
    if (added.isEmpty && !listEquals(before, after)) return 'moved';
    return 'edited';
  }

  /// The steps the browser runs, in order and as they are: when two of these
  /// are equal, nothing needs replaying.
  List<(JourneyStep, String)> get walked => [
        for (final s in steps)
          if (s.runsInWalk) (s, jsonEncode(s.step)),
      ];

  /// The journey as the pages it goes through, in order.
  List<JourneyPage> get pages {
    final out = <JourneyPage>[];
    for (final (i, s) in steps.indexed) {
      if (i == 0 || s.opened != null || s.kind == 'visit') {
        if (i > 0 && s.kind != 'visit') out.last.steps.add(s);
        out.add(JourneyPage(arrival: s, steps: [], isStart: i == 0));
      } else {
        out.last.steps.add(s);
      }
    }
    return out;
  }

  /// Where a step added to [page] goes: after its steps, before the one that
  /// goes on to the next page.
  int endOf(JourneyPage page) {
    final all = pages;
    final i = all.indexWhere((p) => identical(p.arrival, page.arrival));
    return i < 0 || i == all.length - 1 ? steps.length : steps.indexOf(all[i + 1].arrival);
  }

  /// The pages in the groups that move as one: the start's first, then one
  /// for each page the journey goes to by its address.
  List<JourneyGroup> get groups {
    final out = <JourneyGroup>[];
    var current = <JourneyPage>[];
    var from = 0;
    for (final p in pages) {
      if (!p.isStart && p.arrival.kind == 'visit') {
        final at = steps.indexOf(p.arrival);
        out.add(JourneyGroup(pages: current, from: from, to: at));
        current = [];
        from = at;
      }
      current.add(p);
    }
    if (current.isNotEmpty) out.add(JourneyGroup(pages: current, from: from, to: steps.length));
    return out;
  }

  /// The page [step] is on: the one it opened when it is a visit, else the
  /// one it runs on.
  JourneyPage? pageOf(JourneyStep step) {
    for (final p in pages) {
      if (p.steps.contains(step) || (identical(p.arrival, step) && step.kind == 'visit')) return p;
    }
    return null;
  }

  /// Why [step] can't be moved within its page, or null when it can.
  String? whyStepStays(JourneyStep step) {
    if (identical(step, steps.firstOrNull)) return 'The journey starts here.';
    if (step.kind == 'visit') {
      return 'Go to opens its page, so it comes first there. To move the page, '
          'use the arrows on its card above.';
    }
    final page = pageOf(step);
    if (page != null && identical(page.leaving, step)) {
      return 'This step goes on to the next page, so it stays last on its page.';
    }
    return null;
  }

  /// Moves the group at [from] so it becomes the group at [to]. The start's
  /// group stays first. Answers whether anything moved.
  bool moveGroup(int from, int to) {
    final all = groups;
    if (from < 1 || from >= all.length || to < 1 || to >= all.length || from == to) return false;
    final slices = [for (final g in all) steps.sublist(g.from, g.to)];
    slices.insert(to, slices.removeAt(from));
    _remember();
    steps
      ..clear()
      ..addAll(slices.expand((s) => s));
    return true;
  }

  /// Moves [step] to place [to] among the steps of its page that can move.
  /// Answers whether it moved.
  bool moveStep(JourneyStep step, int to) {
    if (whyStepStays(step) != null) return false;
    final page = pageOf(step);
    if (page == null) return false;
    final movable = page.movable;
    final from = movable.indexOf(step);
    if (from < 0 || to < 0 || to >= movable.length || to == from) return false;
    final first = steps.indexOf(movable.first);
    _remember();
    movable.insert(to, movable.removeAt(from));
    steps.replaceRange(first, first + movable.length, movable);
    return true;
  }

  /// Keeps the order for undo, and from now on each capture's number.
  void _remember() {
    record();
    final numbers = {for (final s in steps) if (s.isCapture) s: captureNumber(s)};
    numbers.forEach((s, n) => s.number = n);
  }

  /// Forgets the pages the walk has shown: a closed walk's pictures are gone.
  void forgetPages() {
    for (final s in steps) {
      s.page = null;
    }
  }

  /// Puts the walk's [page] on the last step it ran.
  void show(WalkPage page) {
    final failed = failedAt;
    final ran = failed == null ? steps : steps.sublist(0, failed);
    if (ran.isNotEmpty) ran.last.page = page;
  }

  /// Adds a step at the end, or at [at].
  JourneyStep add(
    Map<String, dynamic> step,
    int action, {
    String? target,
    ListPosition? list,
    String? itemSelector,
    int? at,
  }) {
    final added = JourneyStep(
      step: step,
      action: action,
      target: target,
      list: list,
      itemSelector: itemSelector,
    );
    steps.insert(at ?? steps.length, added);
    return added;
  }

  /// Puts [replacement] where [old] is, keeping [old]'s notes.
  void replace(JourneyStep old, JourneyStep replacement) {
    final i = steps.indexOf(old);
    if (i < 0) return;
    replacement.notes.addAll(old.notes);
    steps[i] = replacement;
  }

  /// Removes every step added by an action after [action], and their
  /// variants, and answers whether any were removed.
  bool removeAfter(int action) {
    final before = steps.length;
    steps.removeWhere((s) => s.action > action);
    variants.removeWhere((a, _) => a > action);
    return steps.length != before;
  }

  JourneyStep addCapture(String pageSlug, int action, {int? at}) {
    final added = JourneyStep(step: {'kind': 'capture'}, action: action, pageSlug: pageSlug);
    steps.insert(at ?? steps.length, added);
    return added;
  }

  /// The capture's name: the journey's name, its number, and its page.
  String captureName(JourneyStep capture) =>
      capture.savedName ??
      fileSafeName('$name-${captureNumber(capture)}-${capture.pageSlug ?? 'page'}');

  /// A capture's number: its place among the captures, or the number it
  /// kept when the journey was put in another order. A capture added after
  /// that counts on from the highest kept.
  int captureNumber(JourneyStep capture) {
    if (capture.number case final n?) return n;
    var kept = 0;
    for (final s in steps) {
      if (s.isCapture && s.number != null && s.number! > kept) kept = s.number!;
    }
    var n = 0;
    for (final s in steps) {
      if (s.isCapture && s.number == null) n++;
      if (identical(s, capture)) break;
    }
    return kept + n;
  }

  /// Whether any step was added after the start: until one is, the builder
  /// says how to begin.
  bool get begun => steps.skip(1).any((s) => s.runsInWalk);

  /// The steps as a test saves them.
  List<Map<String, dynamic>> flow() => [
        for (final s in steps)
          if (s.isCapture) {...s.step, 'name': captureName(s)} else Map.of(s.step),
      ];

  /// The index of the first step that no longer works, if any.
  int? get failedAt {
    final i = steps.indexWhere((s) => s.status != JourneyStepStatus.ok);
    return i < 0 ? null : i;
  }

  /// The steps [step] was added with, itself included: they are removed as
  /// one.
  List<JourneyStep> addedWith(JourneyStep step) => [
        for (final s in steps.skip(1))
          if (s.action == step.action) s,
      ];

  /// Removes every step added with [action] and answers them. The start is
  /// never removed. The variants that change one of them, or need one to
  /// submit what they change, go too.
  List<JourneyStep> removeAction(int action) {
    final removed = [
      for (final s in steps.skip(1))
        if (s.action == action) s,
    ];
    if (removed.isEmpty) return removed;
    final going = _variantsWith(removed);
    steps.removeWhere(removed.contains);
    variants
      ..remove(action)
      ..updateAll((_, kept) => [for (final v in kept) if (!going.contains(v)) v])
      ..removeWhere((_, kept) => kept.isEmpty);
    return removed;
  }

  /// How many variants removing [step], with the steps it was added with,
  /// takes along.
  int variantsWith(JourneyStep step) => {
        ...?variants[step.action],
        ..._variantsWith(addedWith(step)),
      }.length;

  /// The variants that hold now and wouldn't without [removed].
  Set<Map<String, dynamic>> _variantsWith(List<JourneyStep> removed) {
    final left = [for (final s in steps) if (!removed.contains(s)) s];
    return Set.identity()
      ..addAll([
        for (final v in variants.values.expand((v) => v))
          if (_holds(v, steps) && !_holds(v, left)) v,
      ]);
  }

  /// Whether [steps] set everything [variant] changes, and submit it where
  /// an outcome is expected.
  static bool _holds(Map<String, dynamic> variant, List<JourneyStep> steps) {
    for (final kind in ['fill', 'interact']) {
      for (final e in (variant[kind] as Map? ?? const {}).entries) {
        final at = steps.indexWhere((s) => s.kind == kind && s.step['selector'] == e.key);
        if (at < 0) return false;
        if ((e.value as Map)['expect'] == null) continue;
        final submitted = steps
            .skip(at + 1)
            .takeWhile((s) => s.kind != 'visit')
            .any((s) => s.kind == 'submit' || s.step['action'] == 'click');
        if (!submitted) return false;
      }
    }
    return true;
  }

  /// Puts the steps and variants of [other] in place of these, which can be
  /// taken back with [undo].
  void resetTo(Journey other) {
    record();
    steps
      ..clear()
      ..addAll(other.steps);
    variants
      ..clear()
      ..addAll(other.variants);
    if (other._actions > _actions) _actions = other._actions;
  }

  /// Gives the steps of a saved journey the names their pages have for what
  /// they click and fill, once the walk has shown the pages.
  void nameSteps() {
    for (final p in pages) {
      final shown = p.shown;
      if (shown == null) continue;
      for (final s in p.steps) {
        final selector = s.step['selector'];
        if (s.target != null || selector == null) continue;
        for (final cta in shown.ctas) {
          if (cta.selector != selector && cta.list?.selector != selector) continue;
          s
            ..target = cta.label
            ..list = cta.list
            ..itemSelector = cta.list == null ? null : cta.selector;
          break;
        }
        for (final f in shown.fields) {
          if (f.selector != selector) continue;
          s.target = f.label?.isNotEmpty == true ? f.label : f.name;
          break;
        }
      }
    }
  }

  /// Takes each step's status, and the pages the journey went through, from
  /// a rebuild of [flow].
  void applyReplay(List<WalkReplayedStep> replayed) {
    String? at;
    for (var i = 0; i < steps.length; i++) {
      final r = i < replayed.length ? replayed[i] : null;
      steps[i]
        ..status = switch (r?.status) {
          'failed' => JourneyStepStatus.failed,
          'not-run' => JourneyStepStatus.notRun,
          _ => JourneyStepStatus.ok,
        }
        ..error = r?.error == null ? null : walkStepError(r!.error!)
        ..page = r?.status == 'not-run' ? steps[i].page : r?.page;
      final url = r?.url;
      if (url != null) {
        steps[i].opened = steps[i].kind == 'visit' || isNewPage(at, url) ? url : null;
        at = url;
      }
    }
  }

  /// Why the journey can't be saved yet, or null when it can.
  String? saveProblem() {
    if (name.trim().isEmpty) return 'Name the journey before saving it.';
    if (failedAt != null) {
      return 'A step no longer works: edit or remove it before saving.';
    }
    if (!steps.any((s) => s.isCapture || s.kind == 'expect')) {
      return 'Add a capture or a check: a journey needs something to compare '
          'or check on each run.';
    }
    return null;
  }

  Map<String, dynamic> toTest() => {
        ...rest,
        'name': name.trim(),
        'flow': flow(),
        if (variantCount > 0) 'variants': [for (final v in variants.values) ...v],
      };

  /// What a draft of the journey keeps: enough to open it again and replay
  /// it.
  Map<String, dynamic> toDraft() => {
        'name': name,
        if (rest.isNotEmpty) 'rest': rest,
        'actions': _actions,
        'steps': [
          for (final s in steps)
            {
              'step': s.step,
              'action': s.action,
              'target': ?s.target,
              if (s.list case final l?)
                'list': {'selector': l.selector, 'index': l.index, 'count': l.count},
              'item_selector': ?s.itemSelector,
              'page_slug': ?s.pageSlug,
              'saved_name': ?s.savedName,
              'number': ?s.number,
              'opened': ?s.opened,
            },
        ],
        'variants': {for (final e in variants.entries) '${e.key}': e.value},
      };

  /// The journey a draft kept. The walk has not run it yet: rebuild it to
  /// see its pages.
  factory Journey.fromDraft(Map<String, dynamic> draft) {
    final journey = Journey(name: draft['name'] as String)
      ..rest = draft['rest'] as Map<String, dynamic>? ?? const {}
      .._actions = draft['actions'] as int;
    for (final raw in (draft['steps'] as List).cast<Map<String, dynamic>>()) {
      final list = raw['list'] as Map<String, dynamic>?;
      journey.steps.add(JourneyStep(
        step: Map.of(raw['step'] as Map<String, dynamic>),
        action: raw['action'] as int,
        target: raw['target'] as String?,
        list: list == null ? null : ListPosition.fromJson(list),
        itemSelector: raw['item_selector'] as String?,
        pageSlug: raw['page_slug'] as String?,
        savedName: raw['saved_name'] as String?,
      )
        ..number = raw['number'] as int?
        ..opened = raw['opened'] as String?);
    }
    (draft['variants'] as Map<String, dynamic>).forEach((action, added) =>
        journey.variants[int.parse(action)] = (added as List).cast<Map<String, dynamic>>().toList());
    return journey;
  }

  /// The journey saved as [test], with everything in it. Its captures keep
  /// their names, and one right after a click or a visit goes with it. The
  /// walk has not run it yet: rebuild it to see its pages.
  factory Journey.fromTest(Map<String, dynamic> test) {
    final journey = Journey(name: test['name'] as String)
      ..rest = {
        for (final e in test.entries)
          if (!const {'name', 'flow', 'variants'}.contains(e.key)) e.key: e.value,
      };
    final numbered = RegExp('^${RegExp.escape(fileSafeName(journey.name))}-(\\d+)-(.+)\$');
    for (final raw in (test['flow'] as List).cast<Map<String, dynamic>>()) {
      final last = journey.steps.lastOrNull;
      final arrives = last != null &&
          (last.kind == 'visit' || last.kind == 'submit' || last.step['action'] == 'click');
      final capture = raw['kind'] == 'capture';
      final name = capture ? raw['name'] as String : null;
      final parts = name == null ? null : numbered.firstMatch(name);
      journey.steps.add(JourneyStep(
        step: Map.of(raw),
        action: capture && arrives ? last.action : ++journey._actions,
        pageSlug: parts?.group(2) ?? name,
        savedName: name,
      )..number = parts == null ? null : int.parse(parts.group(1)!));
    }
    final variants = (test['variants'] as List? ?? const []).cast<Map<String, dynamic>>();
    if (variants.isNotEmpty) journey.variants[0] = List.of(variants);
    return journey;
  }

  /// A journey with [idea]'s steps, each followed by a capture of the page
  /// it leads to. The walk has not run them yet: rebuild it to see them.
  factory Journey.fromIdea(JourneyIdea idea) {
    final journey = Journey(name: idea.name);
    for (final s in idea.steps) {
      final action = journey.newAction();
      journey
          .add(Map.of(s.step), action, target: s.target, list: s.list, itemSelector: s.itemSelector)
          .opened = s.url;
      journey.addCapture(pageSlug(s.url), action);
    }
    return journey;
  }
}

/// The page's part of a capture name: the last part of its path, or `home`.
String pageSlug(String url) {
  final uri = Uri.tryParse(url);
  final segments = uri?.pathSegments.where((s) => s.isNotEmpty).toList() ?? const <String>[];
  if (segments.isEmpty) return 'home';
  final slug = segments.last
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return slug.isEmpty ? 'page' : slug;
}

/// A name for a new journey that starts at [url].
String defaultJourneyName(String url) => '${pageSlug(url)}-journey';

/// Whether [to] is another page than [from], ignoring the part after `#`.
bool isNewPage(String? from, String to) {
  if (from == null) return true;
  String strip(String u) {
    final hash = u.indexOf('#');
    return hash < 0 ? u : u.substring(0, hash);
  }

  return strip(from) != strip(to);
}

/// [raw] made filename-safe, the way the engine names its files.
String fileSafeName(String raw, {String empty = 'journey'}) {
  final cleaned = raw
      .replaceAll(RegExp(r'[^\p{L}\p{N}_.-]', unicode: true), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return cleaned.isEmpty ? empty : cleaned;
}

/// A walk's error about one step, without the engine's step number: the
/// engine counts every step of the flow, captures included, which is not
/// how the builder numbers them, and the error is shown with its step.
String walkStepError(String message) {
  final m = RegExp(r'^step \d+(:)? ').firstMatch(message);
  if (m == null) return message;
  final rest = message.substring(m.end);
  if (m.group(1) == null) return 'This step $rest';
  return rest.isEmpty ? rest : rest[0].toUpperCase() + rest.substring(1);
}

/// "1st", "2nd", "3rd", "4th", "11th", ...
String ordinal(int n) {
  final teen = n % 100 >= 11 && n % 100 <= 13;
  final suffix = teen
      ? 'th'
      : switch (n % 10) {
          1 => 'st',
          2 => 'nd',
          3 => 'rd',
          _ => 'th',
        };
  return '$n$suffix';
}

/// How the builder lists a step. [start] says a visit is the journey's first
/// step rather than one that goes to a page partway through.
String describeStep(
  JourneyStep s, {
  bool start = false,
  String Function(JourneyStep)? captureName,
}) {
  final step = s.step;
  final target = s.target?.isNotEmpty == true ? '"${_short(s.target!)}"' : step['selector'];
  switch (s.kind) {
    case 'visit':
      final uri = Uri.tryParse(step['url'] as String? ?? '');
      final path = uri == null || uri.path.isEmpty ? '/' : uri.path;
      if (start) return 'Start at $path';
      return 'Go to ${uri != null && uri.hasQuery ? '$path?${uri.query}' : path}';
    case 'fill':
      final fresh = step['unique'] == true ? ', new each run' : '';
      return 'Fill $target with "${_short(step['value'] as String? ?? '')}"$fresh';
    case 'interact':
      return switch (step['action']) {
        'click' when s.followsPosition =>
          'Click the ${ordinal(s.list!.index)} item of the list',
        'click' => 'Click $target',
        'select_option' => 'Choose "${_short('${step['value']}')}" in $target',
        'check' => 'Check $target',
        'uncheck' => 'Uncheck $target',
        final other => '$other $target',
      };
    case 'submit':
      return 'Submit with $target';
    case 'scroll':
      return step['to'] == 'bottom' ? 'Scroll to the bottom' : 'Scroll to $target';
    case 'wait':
      return 'Wait ${step['seconds']} s';
    case 'expect':
      return step['check'] == 'text_visible'
          ? 'Check the page shows "${_short('${step['text']}')}"'
          : 'Check ${step['check']}';
    case 'capture':
      return 'Capture: ${captureName?.call(s) ?? step['name'] ?? ''}';
    default:
      return s.kind;
  }
}

/// A step in a few words, for its page's card in the filmstrip.
String shortStep(JourneyStep s) {
  final step = s.step;
  String name() => _short(s.target?.isNotEmpty == true ? s.target! : '${step['selector']}');
  return switch (s.kind) {
    'capture' => 'Capture',
    'expect' => 'Check "${_short('${step['text'] ?? step['check']}')}"',
    'wait' => 'Wait ${step['seconds']} s',
    'scroll' => 'Scroll',
    'interact' when s.followsPosition => '${ordinal(s.list!.index)} item of the list',
    _ => name(),
  };
}

String _short(String text) => text.length <= 40 ? text : '${text.substring(0, 39)}…';

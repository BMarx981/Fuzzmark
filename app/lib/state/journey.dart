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
  });

  /// The step as saved, except that a capture's name is filled in on save.
  Map<String, dynamic> step;

  /// Steps added by one user action share this number, so undoing or
  /// removing the action takes all of them: a click and the capture of the
  /// page it led to.
  final int action;

  /// What the element is called on the page, such as a link's text.
  final String? target;

  /// For a click on a list item: the list, so the step can name this item
  /// ([itemSelector]) or this position ([ListPosition.selector]).
  final ListPosition? list;
  final String? itemSelector;

  /// For a capture: the page it shows, as it appears in the capture's name.
  final String? pageSlug;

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
}

/// A journey being built: a test whose flow crosses pages, walked one step at
/// a time. Captures are named `<journey>-<n>-<page>`, so renaming the journey
/// renames them.
class Journey {
  Journey({required this.name});

  String name;
  final List<JourneyStep> steps = [];
  int _actions = 0;

  /// Variants a form's test added, by the action that added its steps, so
  /// removing those steps removes them too.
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

  /// A number for the next user action's steps.
  int newAction() => ++_actions;

  /// The journey as the pages it goes through, in order.
  List<JourneyPage> get pages {
    final out = <JourneyPage>[];
    for (final (i, s) in steps.indexed) {
      if (i == 0 || s.opened != null) {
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

  /// The capture's name: the journey's name, the capture's place among the
  /// captures, and its page.
  String captureName(JourneyStep capture) {
    var n = 0;
    for (final s in steps) {
      if (s.isCapture) n++;
      if (identical(s, capture)) break;
    }
    return fileSafeName('$name-$n-${capture.pageSlug ?? 'page'}');
  }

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

  /// Removes the steps of the last action and answers them.
  List<JourneyStep> undo() {
    if (steps.length <= 1) return const [];
    var last = 0;
    for (final s in steps.skip(1)) {
      if (s.action > last) last = s.action;
    }
    return removeAction(last);
  }

  /// Removes every step added with [action] and answers them. The start is
  /// never removed.
  List<JourneyStep> removeAction(int action) {
    final removed = [
      for (final s in steps.skip(1))
        if (s.action == action) s,
    ];
    steps.removeWhere(removed.contains);
    if (removed.isNotEmpty) variants.remove(action);
    return removed;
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
        'name': name.trim(),
        'flow': flow(),
        if (variantCount > 0) 'variants': [for (final v in variants.values) ...v],
      };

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
String fileSafeName(String raw) {
  final cleaned = raw
      .replaceAll(RegExp(r'[^\p{L}\p{N}_.-]', unicode: true), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return cleaned.isEmpty ? 'journey' : cleaned;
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

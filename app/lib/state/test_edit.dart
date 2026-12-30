import '../api/client.dart';

/// A saved test's flow as the test builder changes it. The builder shows a
/// step for each field, button, check, and the wait before the clicks;
/// every other step is kept where it is, as it is, so saving never drops
/// what the builder can't show.
class TestEdit {
  TestEdit(this.test, {required List<ExtractedField> fields}) {
    final bySelector = {for (final f in fields) f.selector: f};
    final radios = <String>{};
    var expected = false;
    for (final (i, step) in flow.indexed) {
      if (i == 0) continue;
      final selector = step['selector'] as String?;
      final field = bySelector[selector];
      switch (step['kind']) {
        case 'fill' when field != null && _typed(field) && !fieldAt.containsValue(selector):
          // The builder has room for one expected outcome.
          if (step['expect'] != null && expected) continue;
          expected = expected || step['expect'] != null;
          fieldAt[i] = selector!;
        case 'interact' when step['action'] == 'click':
          if (!clickAt.containsValue(selector)) clickAt[i] = selector!;
        case 'submit':
          if (!clickAt.containsValue(selector)) clickAt[i] = selector!;
        case 'interact' when field != null && !fieldAt.containsValue(selector):
          final radio = field.type == 'radio';
          final shown = step['action'] == 'select_option'
              ? field.kind == 'select' && field.options.isNotEmpty
              : field.kind == 'input' &&
                  (field.type == 'checkbox' ||
                      radio && step['action'] == 'check' && radios.add(_group(field)));
          if (shown) fieldAt[i] = selector!;
        case 'expect':
          checks.add(i);
        case 'wait' when waitAt == null && clickAt.isEmpty:
          waitAt = i;
      }
    }
  }

  /// The test as saved.
  final Map<String, dynamic> test;

  /// The field each step sets, by the step's place in [flow].
  final Map<int, String> fieldAt = {};

  /// What each step clicks or submits with, by its place.
  final Map<int, String> clickAt = {};

  /// The places of the checks, and of the wait before the first click.
  final List<int> checks = [];
  int? waitAt;

  late final List<Map<String, dynamic>> flow =
      (test['flow'] as List).cast<Map<String, dynamic>>();

  List<Map<String, dynamic>> get variants =>
      (test['variants'] as List? ?? const []).cast<Map<String, dynamic>>();

  static bool _typed(ExtractedField f) => switch (f.kind) {
        'select' => f.options.isEmpty,
        'input' => !const {'checkbox', 'radio', 'file'}.contains(f.type),
        _ => true,
      };

  static String _group(ExtractedField f) =>
      f.name?.isNotEmpty == true ? f.name! : f.selector;

  /// The places of the steps the builder has no control for, in order.
  List<int> get kept => [
        for (var i = 1; i < flow.length; i++)
          if (!fieldAt.containsKey(i) &&
              !clickAt.containsKey(i) &&
              !checks.contains(i) &&
              i != waitAt)
            i,
      ];

  /// Whether the test was saved leaving [selector] blank on purpose.
  bool blank(String selector) => fieldAt.entries
      .any((e) => e.value == selector && flow[e.key]['kind'] == 'fill' && flow[e.key]['value'] == '');

  /// Whether a step in [kept] that isn't [removed] clicks or submits.
  bool keepsClick(Set<int> removed) => kept.any((i) =>
      !removed.contains(i) &&
      (flow[i]['kind'] == 'submit' || flow[i]['action'] == 'click'));

  /// The flow with the builder's settings in it.
  ///
  /// [fields] has each field's step, in the page's order, for the fields the
  /// test sets; [clicks] what it clicks; [checks] each check's step, with its
  /// place here when it was saved with one. A step already in the test
  /// changes where it is, keeping what the builder doesn't show of it. A new
  /// one goes where the builder puts it in a new test.
  List<Map<String, dynamic>> merged({
    required Map<String, Map<String, dynamic>> fields,
    required List<String> order,
    required List<String> clicks,
    required List<({int? at, Map<String, dynamic> step})> checks,
    required num? wait,
    required Set<int> removed,
  }) {
    final checkAt = {for (final c in checks) ?c.at: c.step};
    final out = <_Entry>[];
    for (final (i, step) in flow.indexed) {
      if (fieldAt[i] case final selector?) {
        if (fields[selector] case final now?) {
          out.add(_Entry(_over(step, now, const ['expect', 'unique']), field: selector));
        }
      } else if (clickAt[i] case final selector?) {
        if (clicks.contains(selector)) out.add(_Entry(step, click: selector));
      } else if (this.checks.contains(i)) {
        if (checkAt[i] case final now?) {
          final same = now['check'] == step['check'];
          out.add(_Entry(same ? _over(step, now, const []) : now, check: true));
        }
      } else if (i == waitAt) {
        if (wait != null) out.add(_Entry({...step, 'seconds': wait}));
      } else if (!removed.contains(i)) {
        out.add(_Entry(step));
      }
    }

    int afterActions() =>
        out.lastIndexWhere((e) => const {'visit', 'fill', 'interact', 'submit', 'wait'}.contains(e.step['kind'])) + 1;
    int place(String selector) => order.indexOf(selector);

    for (final selector in order) {
      final step = fields[selector];
      if (step == null || out.any((e) => e.field == selector)) continue;
      final before = out.lastIndexWhere((e) => e.field != null && place(e.field!) < place(selector));
      final after = out.indexWhere((e) => e.field != null && place(e.field!) > place(selector));
      out.insert(before >= 0 ? before + 1 : after >= 0 ? after : 1, _Entry(step, field: selector));
    }
    if (wait != null && waitAt == null) {
      final click = out.indexWhere((e) => e.click != null);
      out.insert(click >= 0 ? click : afterActions(), _Entry({'kind': 'wait', 'seconds': wait}));
    }
    for (final selector in clicks) {
      if (out.any((e) => e.click == selector)) continue;
      final last = out.lastIndexWhere((e) => e.click != null);
      out.insert(last >= 0 ? last + 1 : afterActions(),
          _Entry({'kind': 'interact', 'selector': selector, 'action': 'click'}, click: selector));
    }
    for (final c in checks) {
      if (c.at != null) continue;
      final last = out.lastIndexWhere((e) => e.check);
      out.insert(last >= 0 ? last + 1 : afterActions(), _Entry(c.step, check: true));
    }
    return [for (final e in out) e.step];
  }

  /// [saved] with [now] in it, without those of [shown] that [now] leaves
  /// out.
  static Map<String, dynamic> _over(
          Map<String, dynamic> saved, Map<String, dynamic> now, List<String> shown) =>
      {
        for (final e in saved.entries)
          if (now.containsKey(e.key) || !shown.contains(e.key)) e.key: e.value,
        ...now,
      };
}

class _Entry {
  _Entry(this.step, {this.field, this.click, this.check = false});

  final Map<String, dynamic> step;
  final String? field;
  final String? click;
  final bool check;
}

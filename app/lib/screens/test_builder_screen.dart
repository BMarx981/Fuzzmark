import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/errors.dart';
import '../state/drafts.dart';
import '../state/journey.dart' show JourneyStep, describeStep, fileSafeName;
import '../state/providers.dart';
import '../state/test_names.dart';
import '../state/test_edit.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_verdicts.dart';
import '../theme/fuzzmark_widgets.dart';
import 'findings_panel.dart' show checkLabel;
import 'enter_submits.dart';
import 'form_choice_dialog.dart';
import 'page_thumb.dart';
import 'project_frame.dart';
import 'project_sidebar.dart' show pathOf;
import 'saved_test_edit.dart';
import 'screen_keys.dart';

class TestBuilderScreen extends ConsumerStatefulWidget {
  const TestBuilderScreen({
    super.key,
    required this.project,
    required this.onClose,
    required this.onProjectUpdated,
    this.initialPageUrl,
    this.onRunTest,
    this.returnLabel = 'Back to project',
    this.startFromForm = false,
    this.startForm,
    this.draft,
    this.edit,
    this.onEdited,
  });

  final FuzzmarkProject project;

  /// The saved test to change: the builder opens on its page with all it
  /// holds, carrying on from changes left unsaved, and saves over it.
  final SavedTestFile? edit;

  /// Called as an edit closes the builder: whether it saved a change, and
  /// whether to run the test now.
  final void Function({required bool saved, required bool run})? onEdited;

  /// Starts from the engine's starter test for the form on
  /// [initialPageUrl]: a draft of values, the submit, and variants, which
  /// nothing runs or saves until the user says so.
  final bool startFromForm;

  /// With [startFromForm], the selector of the form to start from, so a page
  /// with several forms does not ask. If the page no longer has it, the
  /// builder asks as usual.
  final String? startForm;

  /// A test left before it was saved: the builder opens on its page with
  /// everything it held.
  final Draft? draft;

  /// The page to start on, as if the user had picked it from the list.
  final String? initialPageUrl;
  final VoidCallback onClose;
  final ValueChanged<FuzzmarkProject> onProjectUpdated;

  /// Runs a saved test, by its project path. When set, saving offers
  /// "Run now", which closes the builder and calls this.
  final ValueChanged<String>? onRunTest;

  /// The button that closes the builder after a save, named for where it
  /// returns to.
  final String returnLabel;

  @override
  ConsumerState<TestBuilderScreen> createState() => _TestBuilderScreenState();
}

class _TestBuilderScreenState extends ConsumerState<TestBuilderScreen>
    with ScreenKeys<TestBuilderScreen> {
  final _pagesScroll = ScrollController();
  final _fieldsScroll = ScrollController();

  /// Where in the list each thing a problem can be about is, so Show can go
  /// to it.
  final _places = <String, GlobalKey>{};
  List<ScannedPage>? _pages;
  ScannedPage? _selectedPage;
  bool _loadingPages = false;
  bool _extracting = false;
  bool _saving = false;
  String? _error;

  /// Whether the picked page couldn't be read.
  bool _unread = false;

  List<ExtractedField> _fields = const [];
  Map<String, List<FieldSuggestion>> _suggestions = const {};
  final Map<String, TextEditingController> _values = {};

  /// Checkboxes and radios to set, by selector: `check` or `uncheck`.
  final Map<String, String> _toggles = {};

  /// Selects to set, by selector: the value of the option to choose.
  final Map<String, String> _selects = {};

  /// Text fields whose known-good value gets a mark, new on every run and
  /// masked in captures, so a site that refuses text it has already seen
  /// judges each run on its own value.
  final Set<String> _unique = {};

  /// Turns off the browser's own form checks, so values reach the server.
  bool _novalidate = false;

  List<ExtractedCta> _ctas = const [];
  final Set<String> _selectedCtas = {};

  /// The one field with an expected outcome, and the value it was set for.
  /// Typing a different value clears it; the engine judges one field per
  /// submit, so setting it on another field moves it there.
  String? _expectSelector;
  String? _expectOutcome;
  String? _expectValue;

  /// The field whose expected outcome just went, since its value changed.
  String? _expectCleared;

  final List<_CheckDraft> _checks = [];

  /// Other values for fields the flow fills, each run as its own variant.
  /// Once there is one, the field values are the known-good control and
  /// expectations live on the variants.
  final List<_VariantDraft> _variants = [];
  static const _maxVariants = 100;

  /// The starter test the builder started from, if it did.
  StarterTest? _starter;

  late final Drafts _drafts = ref.read(draftsProvider);

  /// The test as its page opened it, before the user changed anything; null
  /// until the page has been read.
  Map<String, dynamic>? _untouched;

  /// The test as last looked at, as a snapshot and as text.
  Map<String, dynamic>? _seen;
  String _seenText = '';

  /// The test before each change, the latest last, and after each one taken
  /// back.
  final List<Map<String, dynamic>> _past = [];
  final List<Map<String, dynamic>> _future = [];
  static const _maxPast = 200;

  /// The text field being typed in, so a run of typing is one change.
  String? _typing;
  String? _typed;

  /// Whether the page opened with a draft, and what of it the page no longer
  /// has a field for.
  bool _resumed = false;
  int _leftOut = 0;

  bool _saved = false;

  /// The saved test being changed, laid out over its page; null for a new
  /// test and until the page has been read.
  TestEdit? _edit;

  /// The places of its steps the user removed, of those the builder has no
  /// control for.
  final Set<int> _removed = {};

  /// The wait after filling, in seconds, as typed.
  final TextEditingController _wait = TextEditingController();

  bool get _editing => widget.edit != null;

  /// What the test's file held when these changes to it began.
  late String? _version = widget.edit?.version;

  @override
  void initState() {
    super.initState();
    if (_editing) {
      _openSaved();
    } else {
      _loadPages();
    }
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _noteChange();
  }

  /// Everything the user can set, as a draft and Undo keep it.
  Map<String, dynamic> _snapshot() => {
        'values': {for (final e in _values.entries) if (e.value.text.isNotEmpty) e.key: e.value.text},
        'toggles': {for (final f in _fields) f.selector: ?_toggles[f.selector]},
        'selects': {for (final f in _fields) f.selector: ?_selects[f.selector]},
        'unique': _unique.toList()..sort(),
        'novalidate': _novalidate,
        'ctas': [for (final c in _ctas) if (_selectedCtas.contains(c.selector)) c.selector],
        if (_expectSelector != null)
          'expect': {
            'selector': _expectSelector,
            'outcome': _expectOutcome,
            'value': _expectValue,
          },
        'checks': [
          for (final c in _checks) {'check': c.check, 'input': c.input.text, 'at': ?c.at},
        ],
        'variants': [for (final v in _variants) v.toJson()],
        'wait': _wait.text.trim(),
        if (_editing) 'removed': _removed.toList()..sort(),
      };

  /// Sets everything [snapshot] holds. What belongs to a field, button, or
  /// link the page doesn't have is left out and counted.
  void _apply(Map<String, dynamic> snapshot) {
    var left = 0;
    final fields = {for (final f in _fields) f.selector};
    final ctas = {for (final c in _ctas) c.selector};
    Map<String, String> settings(String key) => {
          for (final e in (snapshot[key] as Map).entries)
            if (fields.contains(e.key)) e.key as String: e.value as String else ...() {
              left++;
              return const <String, String>{};
            }(),
        };
    final values = settings('values');
    for (final e in _values.entries) {
      final text = values[e.key] ?? '';
      if (e.value.text != text) e.value.text = text;
    }
    _toggles
      ..clear()
      ..addAll(settings('toggles'));
    _selects
      ..clear()
      ..addAll(settings('selects'));
    _unique
      ..clear()
      ..addAll((snapshot['unique'] as List).cast<String>().where(fields.contains));
    _novalidate = snapshot['novalidate'] as bool;
    final picked = (snapshot['ctas'] as List).cast<String>();
    left += picked.where((c) => !ctas.contains(c)).length;
    _selectedCtas
      ..clear()
      ..addAll(picked.where(ctas.contains));
    final expect = snapshot['expect'] as Map?;
    _expectSelector = fields.contains(expect?['selector']) ? expect!['selector'] as String : null;
    _expectOutcome = expect?['outcome'] as String?;
    _expectValue = expect?['value'] as String?;
    _expectCleared = null;
    for (final check in _checks) {
      check.input.dispose();
    }
    _checks
      ..clear()
      ..addAll([
        for (final raw in (snapshot['checks'] as List).cast<Map>())
          _CheckDraft()
            ..check = raw['check'] as String
            ..at = raw['at'] as int?
            ..input.text = raw['input'] as String,
      ]);
    _removed
      ..clear()
      ..addAll((snapshot['removed'] as List? ?? const []).cast<int>());
    final wait = snapshot['wait'] as String? ?? '';
    if (_wait.text.trim() != wait) _wait.text = wait;
    for (final v in _variants) {
      v.value.dispose();
    }
    _variants.clear();
    for (final raw in (snapshot['variants'] as List).cast<Map>()) {
      if (raw['kind'] == _kept || fields.contains(raw['selector'])) {
        _variants.add(_VariantDraft.fromJson(raw.cast<String, dynamic>()));
      } else {
        left++;
      }
    }
    _leftOut = left;
  }

  /// After any change to the test: keeps the test before it for Undo, and
  /// the test as it is as a draft, so leaving the builder, or quitting,
  /// loses nothing and asks nothing.
  void _noteChange() {
    final typing = _typing;
    _typing = null;
    final seen = _seen;
    if (seen == null || _extracting || _saving || _saved) return;
    final now = _snapshot();
    final text = jsonEncode(now);
    if (text == _seenText) return;
    if (typing == null || typing != _typed) {
      _past.add(seen);
      if (_past.length > _maxPast) _past.removeAt(0);
    }
    _typed = typing;
    _future.clear();
    _look(now, text);
  }

  void _look(Map<String, dynamic> now, String text) {
    _seen = now;
    _seenText = text;
    _keepDraft();
  }

  bool get _changed => _seen != null && _seenText != jsonEncode(_untouched);

  String _draftId(ScannedPage page) => switch (widget.edit) {
        final edit? => Drafts.editId(widget.project.path, edit.path),
        null => _newDraftId(page),
      };

  String _newDraftId(ScannedPage page) =>
      'test-${widget.project.path}-${page.url}-${_starter?.form ?? ''}';

  void _keepDraft() {
    final page = _selectedPage;
    if (page == null) return;
    if (!_changed) {
      _drafts.drop(_draftId(page));
      return;
    }
    _drafts.keep(Draft(
      id: _draftId(page),
      kind: DraftKind.test,
      projectPath: widget.project.path,
      title: widget.edit?.name ?? _starter?.name ?? _defaultName(page),
      page: page.url,
      form: _starter?.form,
      test: widget.edit?.path,
      data: {
        ..._seen!,
        'from': _untouched,
        'starter': ?_starter?.toJson(),
        'version': ?_version,
      },
      at: DateTime.now(),
      secrets: [for (final f in _fields) if (f.type == 'password') f.selector],
    ));
  }

  /// Takes the test as it stands as the one the page opened with, or with
  /// [draft] carries on from what was left.
  void _begin([Draft? draft]) {
    _past.clear();
    _future.clear();
    _typed = null;
    _resumed = draft != null;
    if (draft == null) {
      _untouched = _snapshot();
    } else {
      if (draft.data['starter'] case final Map<String, dynamic> starter) {
        _starter = StarterTest.fromJson(starter);
        _offerSubmit(_starter!);
      }
      _apply(draft.data['from'] as Map<String, dynamic>);
      _untouched = _snapshot();
      _apply(draft.data);
    }
    final now = _snapshot();
    _look(now, jsonEncode(now));
  }

  /// Takes the saved test as it opened, and any changes to it left unsaved.
  void _beginEdit() {
    final edit = widget.edit!;
    _past.clear();
    _future.clear();
    _typed = null;
    _applySaved();
    final untouched = _untouched = _snapshot();
    final draft = _drafts.editOf(widget.project.path, edit.path);
    _resumed = draft != null;
    if (draft != null) {
      _version = draft.data['version'] as String?;
      _apply(_onto(untouched, draft.data, sameFile: _version == edit.version));
    }
    final now = _snapshot();
    _look(now, jsonEncode(now));
  }

  /// The changes [left] unsaved, to go on top of the test as [saved]. A
  /// password is never written to disk, so one missing from both what was
  /// left and what it was left from is as saved. When the file has changed
  /// since, places in its flow no longer say anything.
  Map<String, dynamic> _onto(Map<String, dynamic> saved, Map<String, dynamic> left,
      {required bool sameFile}) {
    final was = (left['from'] as Map)['values'] as Map;
    final values = {...left['values'] as Map};
    for (final f in _fields) {
      final value = (saved['values'] as Map)[f.selector];
      if (f.type == 'password' && value != null && !was.containsKey(f.selector)) {
        values.putIfAbsent(f.selector, () => value);
      }
    }
    return {
      ...left,
      'values': values,
      if (!sameFile) ...{
        'removed': const <int>[],
        'checks': [
          for (final (i, c) in (left['checks'] as List).cast<Map>().indexed)
            {
              'check': c['check'],
              'input': c['input'],
              'at': ?(c['at'] == null ? null : _edit!.checks.elementAtOrNull(i)),
            },
        ],
      },
    };
  }

  /// Sets everything the saved test holds that the builder has a control
  /// for. A button the scan doesn't list is added to those it does, and a
  /// variant that can't be shown is kept as it is.
  void _applySaved() {
    final edit = _edit = TestEdit(widget.edit!.test, fields: _fields);
    final bySelector = {for (final f in _fields) f.selector: f};
    _novalidate = edit.test['novalidate'] == true;
    for (final MapEntry(key: i, value: selector) in edit.fieldAt.entries) {
      final step = edit.flow[i];
      switch (step['action']) {
        case null:
          _values[selector]!.text = '${step['value'] ?? ''}';
          if (step['unique'] == true) _unique.add(selector);
          if (step['expect'] case final String outcome) _setExpect(selector, outcome);
        case 'select_option':
          _selects[selector] = '${step['value']}';
        case final action:
          _toggles[selector] = '$action';
      }
    }
    for (final selector in edit.clickAt.values) {
      _offerClick(selector, null);
      _selectedCtas.add(selector);
    }
    for (final i in edit.checks) {
      final step = edit.flow[i];
      final check = step['check'] as String;
      _checks.add(_CheckDraft()
        ..check = check
        ..at = i
        ..input.text = '${step[_checkInputKey[check]] ?? ''}');
    }
    if (edit.waitAt case final i?) {
      final seconds = edit.flow[i]['seconds'] as num;
      _wait.text = '${seconds == seconds.roundToDouble() ? seconds.round() : seconds}';
    }
    for (final v in edit.variants) {
      _variants.add(_shownVariant(v, bySelector) ?? _VariantDraft.kept(v));
    }
  }

  /// [variant] as the builder shows one: another value for one field here.
  _VariantDraft? _shownVariant(
      Map<String, dynamic> variant, Map<String, ExtractedField> bySelector) {
    final fill = (variant['fill'] as Map? ?? const {}).cast<String, dynamic>();
    final interact = (variant['interact'] as Map? ?? const {}).cast<String, dynamic>();
    if (fill.length + interact.length != 1) return null;
    final MapEntry(key: selector, value: raw) = [...fill.entries, ...interact.entries].single;
    final field = bySelector[selector];
    if (field == null || !_edit!.fieldAt.containsValue(selector)) return null;
    final kind = fill.isNotEmpty ? _fill : _choiceKind(field);
    final value = (raw as Map)[_overrideKey[kind] ?? 'value'];
    if (kind == null || value is! String) return null;
    return _VariantDraft(
      id: variant['id'] as String,
      selector: selector,
      value: value,
      expect: raw['expect'] as String?,
      kind: kind,
      group: kind == _radio ? _groupKey(field) : null,
    );
  }

  /// Takes the saved test's step at [i] out, and the variants that change it.
  void _removeKept(int i) {
    _removed.add(i);
    final selector = _edit!.flow[i]['selector'];
    for (final v in [..._variants]) {
      if (v.changes(selector)) _removeVariant(v);
    }
  }

  bool get _canUndo => _seen != null && !_extracting && !_saving;

  @override
  VoidCallback? get onUndo => _canUndo && _past.isNotEmpty ? () => _swap(_past, _future) : null;

  @override
  VoidCallback? get onRedo => _canUndo && _future.isNotEmpty ? () => _swap(_future, _past) : null;

  void _swap(List<Map<String, dynamic>> from, List<Map<String, dynamic>> to) {
    super.setState(() {
      to.add(_seen!);
      final then = from.removeLast();
      _apply(then);
      _typed = null;
      _look(then, jsonEncode(then));
    });
  }

  /// Puts the test back as the page opens it. Undo brings the work back.
  void _startOver() => setState(() {
        _version = widget.edit?.version;
        _apply(_untouched!);
      });

  @override
  void dispose() {
    _pagesScroll.dispose();
    _fieldsScroll.dispose();
    _wait.dispose();
    for (final c in _values.values) {
      c.dispose();
    }
    for (final check in _checks) {
      check.input.dispose();
    }
    for (final v in _variants) {
      v.value.dispose();
    }
    super.dispose();
  }

  void _setExpect(String selector, String? outcome) {
    _expectCleared = null;
    if (outcome == null) {
      if (_expectSelector == selector) _expectSelector = null;
      return;
    }
    final moved = _expectSelector != null && _expectSelector != selector;
    _expectSelector = selector;
    _expectOutcome = outcome;
    _expectValue = _values[selector]?.text ?? '';
    if (moved) {
      _showSnack('Expected outcome moved to this field: one field at a time');
    }
  }

  /// The variant that tries just what [s] does on [field], if there is one.
  _VariantDraft? _variantOf(ExtractedField field, FieldSuggestion s) {
    final kind = s.interact == null ? _fill : _choiceKind(field);
    final group = kind == _radio ? _groupKey(field) : null;
    return _variants
        .where((v) =>
            v.kind == kind &&
            v.value.text == s.value &&
            (group != null ? v.group == group : v.selector == field.selector))
        .firstOrNull;
  }

  /// Adds [s] as a variant of [field], unless it is one already. When it
  /// can't be one it says why, unless [quiet]. An empty field takes an accepted suggestion as its
  /// control value, so the control starts from a value the form takes; a
  /// select, checkbox, or radio gets a control its chip can override.
  void _addVariant(ExtractedField field, FieldSuggestion s, {bool quiet = false}) {
    final kind = s.interact == null ? _fill : _choiceKind(field);
    if (kind == null) return;
    if (s.needsNovalidate && !_novalidate) {
      if (!quiet) _showSnack(_needsNovalidateNote);
      return;
    }
    if (_variantOf(field, s) != null) return;
    if (_variants.length >= _maxVariants) {
      _showSnack('A test holds at most $_maxVariants variants');
      return;
    }
    if (kind == _fill) {
      final control = _values[field.selector];
      if (control != null && control.text.isEmpty && s.expect == 'accepted') {
        control.text = s.value;
      }
    } else if (!_setChoiceControl(field, kind, s, quiet: quiet)) {
      return;
    }
    _variants.add(_VariantDraft(
      id: _variantId(field, s.label),
      selector: field.selector,
      value: s.value,
      expect: s.expect,
      kind: kind,
      group: kind == _radio ? _groupKey(field) : null,
    ));
  }

  /// `select`, `checkbox`, or `radio` for a control a variant overrides with
  /// an interact override; null for any other field.
  String? _choiceKind(ExtractedField f) => _isSelect(f)
      ? _select
      : _isToggle(f)
          ? (f.type == 'radio' ? _radio : _checkbox)
          : null;

  /// Gives the control a setting [s] can override, unless it has one: a
  /// select its first option, a checkbox the other action, a radio group
  /// this radio. False, with a note unless [quiet], when the control already
  /// does what the chip does.
  bool _setChoiceControl(ExtractedField field, String kind, FieldSuggestion s,
      {required bool quiet}) {
    void note(String message) {
      if (!quiet) _showSnack(message);
    }

    switch (kind) {
      case _select:
        if (_selects[field.selector] != null) return true;
        final pick = s.expect == 'accepted' && s.value.isNotEmpty
            ? s.value
            : field.options.where((o) => o.value.isNotEmpty).firstOrNull?.value;
        if (pick == null) {
          note('This list has no option to choose for the control');
          return false;
        }
        _selects[field.selector] = pick;
        return true;
      case _checkbox:
        final control = _toggles[field.selector];
        if (control == null) {
          _toggles[field.selector] = s.value == 'check' ? 'uncheck' : 'check';
          return true;
        }
        if (control == s.value) {
          note('The control already ${control}s this box, so the variant would change nothing');
          return false;
        }
        return true;
      case _radio:
        var selected = _selectedRadio(_groupKey(field));
        if (selected == null && s.value != field.selector) {
          _pickRadio(field);
          selected = field.selector;
        }
        if (selected == s.value) {
          note('The control already selects this radio');
          return false;
        }
        return true;
    }
    return false;
  }

  /// A radio's group: its `name`, or its selector when it has none.
  static String _groupKey(ExtractedField f) =>
      f.name?.isNotEmpty == true ? f.name! : f.selector;

  List<ExtractedField> _radioGroup(String group) => [
        for (final f in _fields)
          if (_isToggle(f) && f.type == 'radio' && _groupKey(f) == group) f,
      ];

  /// The radio the control selects in [group]; null when it selects none.
  String? _selectedRadio(String group) => _radioGroup(group)
      .where((f) => _toggles[f.selector] == 'check')
      .firstOrNull
      ?.selector;

  /// Selects [radio] and clears the others in its group: a group has one.
  void _pickRadio(ExtractedField radio) {
    for (final f in _radioGroup(_groupKey(radio))) {
      _toggles.remove(f.selector);
    }
    _toggles[radio.selector] = 'check';
  }

  /// Why a choice variant can't be saved as it stands; null when it can.
  String? _choiceProblem(_VariantDraft v) {
    final field = _fields.where((f) => f.selector == v.selector).firstOrNull;
    final what = field == null ? v.selector : _fieldTitle(field);
    switch (v.kind) {
      case _select:
        if (_selects[v.selector] == null) {
          return 'Variant ${v.id} changes $what: choose an option for it above, as the control';
        }
        if (!_novalidate && !_offers(v.selector, v.value.text)) {
          return 'Variant ${v.id} tries a value the list does not offer. $_needsNovalidateNote';
        }
      case _checkbox:
        final control = _toggles[v.selector];
        if (control == null) {
          return 'Variant ${v.id} changes $what: check or uncheck it above, as the control';
        }
        if (control == v.value.text) {
          return 'Variant ${v.id} does what the control does to $what: change one of them';
        }
      case _radio:
        final selected = _selectedRadio(v.group!);
        if (selected == null) {
          return 'Variant ${v.id} chooses a radio: select one in its group above, as the control';
        }
        if (selected == v.value.text) {
          return 'Variant ${v.id} chooses the radio the control selects: choose another';
        }
      case _kept:
        for (final selector in v.selectors) {
          if (!_sets(selector)) {
            return 'Variant ${v.id} changes $selector, which the test no longer sets: '
                'set it again, or remove the variant';
          }
        }
    }
    return null;
  }

  /// Whether the saved test, as it stands, still sets [selector].
  bool _sets(String selector) =>
      _toggles.containsKey(selector) ||
      _selects.containsKey(selector) ||
      _filledFields().containsKey(selector) ||
      _edit!.kept.any((i) => !_removed.contains(i) && _edit!.flow[i]['selector'] == selector);

  bool _offers(String selector, String value) =>
      _fields
          .where((f) => f.selector == selector)
          .firstOrNull
          ?.options
          .any((o) => o.value == value) ??
      false;

  /// The test's `variants`: a fill override, or an interact override under
  /// the flow step's selector, which for a radio is the radio the control
  /// selects.
  Map<String, dynamic> _variantJson(_VariantDraft v) {
    if (v.raw case final raw?) return raw;
    final override = {
      _overrideKey[v.kind] ?? 'value': v.value.text,
      if (v.expect != null) 'expect': v.expect!,
    };
    if (v.kind == _fill) {
      return {'id': v.id, 'fill': {v.selector: override}};
    }
    final selector = v.kind == _radio ? _selectedRadio(v.group!)! : v.selector;
    return {'id': v.id, 'interact': {selector: override}};
  }

  void _removeVariant(_VariantDraft v) {
    _variants.remove(v);
    v.value.dispose();
  }

  /// `<field>-<label>`, lowercased to the id pattern, numbered when taken.
  /// Ids must differ by more than case, and `default` names the control.
  String _variantId(ExtractedField field, String label) {
    final base = _idSlug('${_fieldName(field)}-$label');
    final taken = {for (final v in _variants) v.id.toLowerCase(), 'default'};
    var id = base;
    for (var n = 2; taken.contains(id); n++) {
      id = '$base-$n';
    }
    return id;
  }

  static String _idSlug(String raw) {
    final slug = raw
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return slug.isEmpty ? 'variant' : slug;
  }

  static String _fieldName(ExtractedField f) => f.name?.isNotEmpty == true
      ? f.name!
      : f.label?.isNotEmpty == true
          ? f.label!
          : f.selector;

  /// What a field is called on its page.
  static String _fieldTitle(ExtractedField f) =>
      f.label?.isNotEmpty == true ? f.label! : _fieldName(f);

  void _onValueEdited(String selector) {
    if (_expectSelector == selector &&
        _values[selector]?.text != _expectValue) {
      _expectSelector = null;
      _expectCleared = selector;
    }
  }

  Future<void> _loadPages() async {
    setState(() {
      _loadingPages = true;
      _error = null;
    });
    try {
      final pages = await ref.read(apiProvider).listScannedPages(widget.project.path);
      if (!mounted) return;
      setState(() {
        _pages = pages;
        _loadingPages = false;
      });
      _startOnInitialPage(pages);
    } catch (e) {
      _setError(rawError(e));
    } finally {
      if (mounted) setState(() => _loadingPages = false);
    }
  }

  /// Reads the saved test's page. Without a scan its buttons are read from
  /// the page itself.
  Future<void> _openSaved() async {
    final url = widget.edit!.start;
    setState(() {
      _loadingPages = true;
      _error = null;
    });
    var pages = const <ScannedPage>[];
    try {
      pages = await ref.read(apiProvider).listScannedPages(widget.project.path);
    } on EngineApiException {
      pages = const [];
    } catch (e) {
      _setError(rawError(e));
      if (mounted) setState(() => _loadingPages = false);
      return;
    }
    if (!mounted) return;
    setState(() => _loadingPages = false);
    await _pickPage(pages.where((p) => p.url == url).firstOrNull ??
        ScannedPage(url: url, depth: 0, title: null, error: null, ctas: const []));
  }

  void _startOnInitialPage(List<ScannedPage> pages) {
    final draft = widget.draft;
    final index = pages.indexWhere((p) => p.url == (draft?.page ?? widget.initialPageUrl));
    if (index < 0) {
      if (draft != null) {
        _pickPage(
          ScannedPage(url: draft.page, depth: 0, title: null, error: null, ctas: const []),
          draft: draft,
        );
      }
      return;
    }
    _pickPage(pages[index], draft: draft);
    // Rows are equally tall, so scrolling as far through the list as the page
    // is brings its row into view.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pagesScroll.hasClients || pages.length < 2) return;
      _pagesScroll.jumpTo(_pagesScroll.position.maxScrollExtent *
          index /
          (pages.length - 1));
    });
  }

  /// Reads [page] and opens on what was left there, if anything was. The
  /// page before keeps its own draft.
  Future<void> _pickPage(ScannedPage page, {Draft? draft}) async {
    setState(() {
      _selectedPage = page;
      _extracting = true;
      _seen = null;
      _unread = false;
      _wait.clear();
      _untouched = null;
      _resumed = false;
      _leftOut = 0;
      _past.clear();
      _future.clear();
      _novalidate = false;
      for (final check in _checks) {
        check.input.dispose();
      }
      _checks.clear();
      _starter = null;
      _fields = const [];
      _suggestions = const {};
      _ctas = const [];
      _selectedCtas.clear();
      _toggles.clear();
      _selects.clear();
      _unique.clear();
      _expectSelector = null;
      _error = null;
      for (final c in _values.values) {
        c.dispose();
      }
      _values.clear();
      for (final v in _variants) {
        v.value.dispose();
      }
      _variants.clear();
    });
    try {
      final fields = await ref.read(apiProvider).extractFields(
        projectPath: widget.project.path,
        url: page.url,
      );
      final suggestions = fields.isEmpty
          ? <String, List<FieldSuggestion>>{}
          : await ref.read(apiProvider).suggestFields(
              projectPath: widget.project.path,
              fields: fields,
            );
      final ctas = page.ctas.isNotEmpty
          ? page.ctas
          : await ref.read(apiProvider).extractCtas(
              projectPath: widget.project.path,
              url: page.url,
            );
      if (!mounted) return;
      setState(() {
        _fields = fields;
        _suggestions = suggestions;
        _ctas = ctas;
        for (final f in fields) {
          _values[f.selector] = TextEditingController();
        }
      });
      if (_editing) {
        super.setState(_beginEdit);
        return;
      }
      final fromForm =
          draft == null && widget.startFromForm && page.url == widget.initialPageUrl;
      final left = draft ??
          _drafts.testOn(widget.project.path, page.url,
              form: fromForm ? widget.startForm : null, anyForm: fromForm);
      if (left != null) {
        super.setState(() => _begin(left));
        return;
      }
      if (fromForm && fields.isNotEmpty) await _loadStarter(page);
    } catch (e) {
      _unread = _fields.isEmpty && _ctas.isEmpty;
      _setError(rawError(e));
    } finally {
      if (mounted) {
        super.setState(() {
          if (!_editing && _seen == null && (_fields.isNotEmpty || _ctas.isNotEmpty)) _begin();
          _extracting = false;
        });
      }
    }
  }

  /// Fills the builder from the engine's starter test for the form on
  /// [page], asking which form when the page has several.
  Future<void> _loadStarter(ScannedPage page) async {
    final api = ref.read(apiProvider);
    StarterAnswer? answer;
    final form = widget.startForm;
    if (form != null && page.url == widget.initialPageUrl) {
      try {
        answer = await api.starterTest(
            projectPath: widget.project.path, url: page.url, pickForm: true, form: form);
      } on EngineApiException {
        answer = null;
      }
    }
    answer ??= await api.starterTest(projectPath: widget.project.path, url: page.url);
    if (answer.draft == null) {
      if (!mounted || answer.forms.isEmpty) return;
      final pick = await chooseForm(context, answer.forms);
      if (pick == null || !mounted) return;
      answer = await api.starterTest(
        projectPath: widget.project.path,
        url: page.url,
        pickForm: true,
        form: pick.form,
      );
    }
    final draft = answer.draft;
    if (draft == null || !mounted || _selectedPage != page) return;
    setState(() => _applyStarter(draft));
  }

  /// Lists [draft]'s submit button when the scan's buttons and links don't.
  void _offerSubmit(StarterTest draft) {
    if (draft.submitSelector case final selector?) _offerClick(selector, draft.submitLabel);
  }

  void _offerClick(String selector, String? label) {
    if (_ctas.any((c) => c.selector == selector)) return;
    _ctas = [
      ..._ctas,
      ExtractedCta(
        selector: selector,
        kind: 'button',
        label: label,
        href: null,
        disabled: false,
      ),
    ];
  }

  /// Sets the control values, the submit, and the variants of [draft]. A
  /// step or variant for a field this page's fields don't have is left out.
  void _applyStarter(StarterTest draft) {
    _starter = draft;
    final bySelector = {for (final f in _fields) f.selector: f};
    for (final step in draft.flow) {
      final selector = step['selector'] as String?;
      if (selector == null) continue;
      if (step['kind'] == 'fill' && bySelector.containsKey(selector)) {
        _values[selector]?.text = '${step['value'] ?? ''}';
        if (step['unique'] == true) _unique.add(selector);
      } else if (step['kind'] == 'interact') {
        switch (step['action']) {
          case 'select_option' when bySelector.containsKey(selector):
            _selects[selector] = '${step['value']}';
          case 'check' when bySelector.containsKey(selector):
            _toggles[selector] = 'check';
          case 'click':
            _offerSubmit(draft);
            _selectedCtas.add(selector);
        }
      }
    }
    for (final v in draft.variants) {
      final id = v['id'] as String;
      for (final (key, kind) in [('fill', _fill), ('interact', null)]) {
        final overrides = (v[key] as Map?)?.cast<String, dynamic>() ?? const {};
        for (final MapEntry(key: selector, value: raw) in overrides.entries) {
          final field = bySelector[selector];
          final override = (raw as Map).cast<String, dynamic>();
          final variantKind = kind ?? (field == null ? null : _choiceKind(field));
          if (field == null || variantKind == null) continue;
          _variants.add(_VariantDraft(
            id: id,
            selector: selector,
            value: '${override[_overrideKey[variantKind] ?? 'value'] ?? ''}',
            expect: override['expect'] as String?,
            kind: variantKind,
            group: variantKind == _radio ? _groupKey(field) : null,
          ));
        }
      }
    }
  }

  /// How many submits a run of the test as it stands makes.
  int get _submits => 1 + _variants.length;

  /// Why Save is off; null while it can be pressed. A test with something to
  /// put right can still press it, which goes there.
  String? get _whyNoSave {
    if (_saving) return 'Saving the test.';
    if (_loadingPages || _extracting) return 'Reading the page. This takes a moment.';
    if (_editing) {
      if (_seen == null) return 'The test\'s page hasn\'t been read.';
      return _changed ? null : 'Nothing has changed since the test was saved.';
    }
    if (_selectedPage == null) return 'Pick a page first.';
    return _fieldSteps().isEmpty && _selectedCtas.isEmpty
        ? 'Fill a field, or tick a button or link, first.'
        : null;
  }

  @override
  ScreenKey get onSave {
    final why = _whyNoSave;
    return (press: why != null ? null : _editing ? _saveEdit : _saveTest, whyOff: why);
  }

  /// Runs the test, saving it first when it has to be.
  @override
  ScreenKey? get onRun {
    if (_editing) {
      return _saving || _seen == null
          ? (press: null, whyOff: _whyNoSave)
          : (press: () => _saveEdit(run: true), whyOff: null);
    }
    if (widget.onRunTest == null) return null;
    final why = _whyNoSave;
    return (press: why != null ? null : () => _saveTest(runAfter: true), whyOff: why);
  }

  /// What keeps the test from being saved as it stands, each with where in
  /// the list it is, or null when it is nowhere there.
  List<_Problem> _problems() {
    if (_seen == null) return const [];
    final clicks = _selectedCtas.isNotEmpty || (_edit?.keepsClick(_removed) ?? false);
    final clickPlace = _ctas.isEmpty ? null : 'clicks';
    return [
      if (_variants.isNotEmpty && !clicks)
        (
          text: 'Variants are judged after a submit: '
              'pick the form\'s submit button under Buttons and links',
          at: clickPlace,
        )
      else if (_expectSelector != null && !clicks)
        (
          text: 'An expected outcome is judged after a submit: '
              'pick the form\'s submit button under Buttons and links',
          at: clickPlace,
        ),
      for (final v in _variants)
        if (_choiceProblem(v) case final text?) (text: text, at: 'variant-${v.id}'),
      if (_waitSeconds?.isNaN == true)
        (text: 'Enter a wait above 0, or leave it empty', at: 'wait'),
      for (final (i, check) in _checks.indexed)
        if (check.toStep() == null)
          (text: 'Fill in the empty check, or remove it', at: 'check-$i'),
    ];
  }

  Widget _place(String at, Widget child) =>
      KeyedSubtree(key: _places.putIfAbsent(at, GlobalKey.new), child: child);

  /// Scrolls to what [problem] is about. The list builds only what is near
  /// the window, so this goes through it, down and then from the top, until
  /// the place is there.
  Future<void> _show(_Problem problem) async {
    if (problem.at case final at?) await _scrollTo(at);
  }

  /// Adds a check and brings it into view: below the last one, it would
  /// often be out of sight.
  Future<void> _addCheck() async {
    setState(() => _checks.add(_CheckDraft()));
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) await _scrollTo('check-${_checks.length - 1}', onlyIfBelow: true);
  }

  /// Scrolls to what is at [at], built or not; with [onlyIfBelow], no
  /// further than it takes to show all of it.
  Future<void> _scrollTo(String at, {bool onlyIfBelow = false}) async {
    BuildContext? place() => _places[at]?.currentContext;
    for (final fromTop in [false, true]) {
      if (place() != null || !mounted || !_fieldsScroll.hasClients) break;
      if (fromTop) {
        _fieldsScroll.jumpTo(0);
        await WidgetsBinding.instance.endOfFrame;
      }
      while (mounted && _fieldsScroll.hasClients && place() == null) {
        final p = _fieldsScroll.position;
        if (p.pixels >= p.maxScrollExtent) break;
        p.jumpTo((p.pixels + p.viewportDimension * 0.8).clamp(0, p.maxScrollExtent));
        await WidgetsBinding.instance.endOfFrame;
      }
    }
    final found = place();
    if (found == null || !found.mounted) return;
    await Scrollable.ensureVisible(found,
        alignment: onlyIfBelow ? 1 : 0.3,
        alignmentPolicy: onlyIfBelow
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.explicit,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut);
  }

  /// The step each field the test sets gets, by selector.
  Map<String, Map<String, dynamic>> _fieldSteps() {
    final filled = _filledFields();
    return {
      for (final f in _fields)
        if (_toggles[f.selector] case final action?)
          f.selector: {'kind': 'interact', 'selector': f.selector, 'action': action}
        else if (_selects[f.selector] case final value?)
          f.selector: {
            'kind': 'interact',
            'selector': f.selector,
            'action': 'select_option',
            'value': value,
          }
        else if (filled[f.selector] case final value?)
          f.selector: {
            'kind': 'fill',
            'selector': f.selector,
            'value': value,
            if (_variants.isEmpty && f.selector == _expectSelector)
              'expect': _expectOutcome
            else if (_unique.contains(f.selector) &&
                (_editing || value.isNotEmpty && _canBeUnique(f)))
              'unique': true,
          },
    };
  }

  List<String> get _clicks => [
        for (final cta in _ctas)
          if (_selectedCtas.contains(cta.selector)) cta.selector,
      ];

  /// The wait typed: null for none, NaN for no number.
  num? get _waitSeconds {
    final text = _wait.text.trim();
    if (text.isEmpty) return null;
    final seconds = num.tryParse(text);
    return seconds == null || seconds <= 0 ? double.nan : seconds;
  }

  /// The saved test with the changes in it, all else as it was.
  Map<String, dynamic> _editedTest() {
    final edit = _edit!;
    return {
      for (final e in edit.test.entries)
        if (!const {'novalidate', 'variants'}.contains(e.key)) e.key: e.value,
      'flow': edit.merged(
        fields: _fieldSteps(),
        order: [for (final f in _fields) f.selector],
        clicks: _clicks,
        checks: [for (final c in _checks) (at: c.at, step: c.toStep()!)],
        wait: _waitSeconds,
        removed: _removed,
      ),
      if (_novalidate) 'novalidate': true,
      if (_variants.isNotEmpty) 'variants': [for (final v in _variants) _variantJson(v)],
    };
  }

  /// Saves the changes over the test they were made to, asking for no name:
  /// it keeps its own, so its baselines still match.
  Future<void> _saveEdit({bool run = false}) async {
    if (!_changed) {
      widget.onEdited?.call(saved: false, run: run);
      widget.onClose();
      return;
    }
    if (_problems().firstOrNull case final problem?) return _show(problem);
    final edit = widget.edit!;
    setState(() => _saving = true);
    try {
      final saved = await saveOver(
        context,
        ref.read(apiProvider),
        projectPath: widget.project.path,
        opened: edit,
        version: _version,
        test: _editedTest(),
      );
      if (saved == null) return;
      _saved = true;
      _drafts.drop(_draftId(_selectedPage!));
      if (!mounted) return;
      widget.onProjectUpdated(saved.project);
      setState(() => _saving = false);
      widget.onEdited?.call(saved: true, run: run);
      widget.onClose();
    } catch (e) {
      _setError(rawError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveTest({bool runAfter = false}) async {
    final page = _selectedPage;
    if (page == null) return;
    if (_problems().firstOrNull case final problem?) return _show(problem);
    final tests = widget.project.tests;
    final done = await showDialog<({String name, SavedTest saved})>(
      context: context,
      builder: (_) => _SaveTestDialog(
        initialName: freeTestName(_starter?.name ?? _defaultName(page), tests),
        captureSuffix: _starter == null ? '' : '-after-submit',
        tests: tests,
        run: runAfter,
        save: (draft) => _write(page, draft),
      ),
    );
    if (done == null || !mounted) return;
    final (:name, :saved) = done;
    widget.onProjectUpdated(saved.project);
    if (runAfter) {
      widget.onClose();
      widget.onRunTest?.call(saved.testPath);
      return;
    }
    final runNow = await showDialog<bool>(
      context: context,
      builder: (_) => SavedTestDialog(
        name: name,
        testPath: saved.testPath,
        returnLabel: widget.returnLabel,
        canRun: widget.onRunTest != null,
      ),
    );
    if (!mounted) return;
    widget.onClose();
    if (runNow == true) widget.onRunTest?.call(saved.testPath);
  }

  /// Saves the test under the names in [draft]. What the engine refuses is
  /// the save dialog's to say.
  Future<SavedTest> _write(ScannedPage page, _SaveTestDraft draft) async {
    final captureName =
        draft.captureName.isEmpty ? captureNameFor(draft.name) : draft.captureName;
    final test = {
      'name': draft.name,
      'flow': [
        {'kind': 'visit', 'url': page.url},
        ..._fieldSteps().values,
        if (_waitSeconds case final seconds?) {'kind': 'wait', 'seconds': seconds},
        for (final selector in _clicks)
          {'kind': 'interact', 'selector': selector, 'action': 'click'},
        for (final check in _checks) check.toStep()!,
        {'kind': 'capture', 'name': captureName},
      ],
      if (_novalidate) 'novalidate': true,
      if (_variants.isNotEmpty)
        'variants': [for (final v in _variants) _variantJson(v)],
    };
    setState(() => _saving = true);
    try {
      final saved = await ref.read(apiProvider).saveTest(
        projectPath: widget.project.path,
        test: test,
        filename: draft.filename.isEmpty ? null : draft.filename,
      );
      _saved = true;
      _drafts.drop(_draftId(page));
      return saved;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Map<String, String> _filledFields() {
    final out = <String, String>{};
    for (final f in _fields) {
      final v = _values[f.selector]?.text ?? '';
      if (v.isNotEmpty ||
          (_variants.isEmpty && f.selector == _expectSelector) ||
          (_edit?.blank(f.selector) ?? false) ||
          _variants.any((variant) => variant.kind == _fill && variant.selector == f.selector)) {
        out[f.selector] = v;
      }
    }
    return out;
  }

  String _defaultName(ScannedPage page) {
    final uri = Uri.tryParse(page.url);
    final segments =
        uri?.pathSegments.where((s) => s.isNotEmpty).toList() ?? const <String>[];
    final slug = segments.isEmpty ? 'home' : segments.last;
    return '$slug-smoke';
  }

  void _setError(String message) {
    if (!mounted) return;
    setState(() => _error = message);
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final busy = _loadingPages || _extracting || _saving;
    final problems = _problems();
    return LeaveGuard(
      reason: _saving ? 'Saving the test. This takes a moment.' : null,
      child: Scaffold(
        backgroundColor: c.surface0,
        body: Column(
          children: [
            ScreenHeaderBar(
              header: ScreenHeader(
                title: switch ((widget.edit, _starter)) {
                  (final edit?, _) => 'Edit: ${edit.name}',
                  (_, final starter?) => 'New test: ${starter.name}',
                  _ => 'New test',
                },
                busy: busy,
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: FuzzErrorBanner(
                  message: _error!,
                  onDismiss: () => setState(() => _error = null),
                ),
              ),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!_editing)
                    SizedBox(
                      width: 320,
                      child: Container(
                        decoration: BoxDecoration(
                          color: c.surface2,
                          border: Border(
                            right: BorderSide(color: c.border, width: 0.5),
                          ),
                        ),
                        child: _pagesPane(context),
                      ),
                    ),
                  Expanded(child: _fieldsPane(context, {for (final p in problems) ?p.at})),
                ],
              ),
            ),
            _footer(context, problems),
          ],
        ),
      ),
    );
  }

  Widget _pagesPane(BuildContext context) {
    final c = context.fuzz;
    Widget card(FuzzStateCard card) =>
        Align(alignment: Alignment.topCenter, child: Padding(padding: const EdgeInsets.all(16), child: card));
    if (_loadingPages) {
      return card(const FuzzStateCard(
        kind: FuzzStateKind.loading,
        title: 'Reading the scan…',
        message: 'Its pages are listed here.',
      ));
    }
    final pages = _pages;
    if (pages == null) {
      return card(FuzzStateCard(
        kind: FuzzStateKind.error,
        title: 'The pages couldn\'t be read',
        message: 'The message above says why.',
        actionLabel: 'Try again',
        actionIcon: Icons.refresh,
        onAction: _loadPages,
      ));
    }
    if (pages.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: Text(
            'No pages in the saved scan. Run a scan first.',
            style: FuzzText.body.copyWith(color: c.textSecondary),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final drafted = {
      for (final d in ref.watch(draftsProvider).of(widget.project.path, DraftKind.test))
        if (d.test == null) d.page,
    };
    return ListView.separated(
      controller: _pagesScroll,
      itemCount: pages.length,
      separatorBuilder: (_, _) => Divider(height: 1, color: c.border),
      itemBuilder: (_, i) {
        final p = pages[i];
        final selected = identical(_selectedPage, p) ||
            (_selectedPage != null && _selectedPage!.url == p.url);
        final titled = p.title?.isNotEmpty == true;
        final address = _addressOf(p);
        return Material(
          color: selected ? c.accentBg : c.surface2,
          child: ListTile(
            dense: true,
            selected: selected,
            contentPadding: const EdgeInsets.symmetric(horizontal: FuzzSpace.md),
            horizontalTitleGap: FuzzSpace.md,
            leading: PagePeek(url: p.url, page: p, width: 52),
            title: Text(
              titled ? p.title! : address,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: FuzzText.body.copyWith(
                color: selected ? c.accentText : c.textPrimary,
                fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
              ),
            ),
            subtitle: Text(
              titled ? address : 'No title',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  FuzzText.mono.copyWith(color: c.textMuted, fontSize: 11),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (drafted.contains(p.url)) ...[
                  Tooltip(
                    message: 'Not saved yet: picking the page brings it back',
                    child: Text('Draft', style: FuzzText.caption.copyWith(color: c.accentText)),
                  ),
                  const SizedBox(width: FuzzSpace.sm),
                ],
                if (p.fieldCount case final count?)
                  if (count > 0)
                    _countBadge(context, Icons.edit_note, count, '$count form ${count == 1 ? 'field' : 'fields'}')
                  else
                    const SizedBox.shrink()
                else if (p.ctas.isNotEmpty)
                  _countBadge(context, Icons.ads_click, p.ctas.length, '${p.ctas.length} buttons and links'),
              ],
            ),
            enabled: !_extracting && !_saving,
            onTap: () => _pickPage(p),
          ),
        );
      },
    );
  }

  /// The page's fields, variants, buttons, and checks. Those at a place in
  /// [troubled] keep the test from being saved.
  Widget _fieldsPane(BuildContext context, Set<String> troubled) {
    final c = context.fuzz;
    if (_extracting || (_editing && _loadingPages)) {
      return Center(
        child: SizedBox(
          width: 360,
          child: FuzzStateCard(
            kind: FuzzStateKind.loading,
            title: 'Reading the page…',
            message: _selectedPage?.url ?? widget.edit?.start ?? '',
          ),
        ),
      );
    }
    if (_editing && _seen == null) {
      return Center(
        child: SizedBox(
          width: 420,
          child: FuzzStateCard(
            kind: FuzzStateKind.error,
            title: 'The test\'s page couldn\'t be read',
            message: 'The test starts on ${widget.edit!.start}. Check that the site is running. '
                'The test is as it was.',
            actionLabel: 'Try again',
            actionIcon: Icons.refresh,
            onAction: _openSaved,
          ),
        ),
      );
    }
    if (_selectedPage == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 360,
            child: FuzzStateCard(
              kind: FuzzStateKind.empty,
              title: 'Pick a page',
              message: 'Choose a page on the left to extract its form fields.',
            ),
          ),
        ),
      );
    }
    if (_unread) {
      return Center(
        child: SizedBox(
          width: 360,
          child: FuzzStateCard(
            kind: FuzzStateKind.error,
            title: 'The page couldn\'t be read',
            message: 'The message above says why.',
            actionLabel: 'Try again',
            actionIcon: Icons.refresh,
            onAction: () => _pickPage(_selectedPage!),
          ),
        ),
      );
    }
    if (!_editing && _fields.isEmpty && _ctas.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 360,
            child: FuzzStateCard(
              kind: FuzzStateKind.empty,
              title: 'Nothing to test here',
              message: 'This page has no form fields, buttons, or links. Pick another on the left.',
            ),
          ),
        ),
      );
    }
    final children = <Widget>[];
    if (_editing) {
      children
        ..add(Text(
          'On ${_addressOf(_selectedPage!)}. Saving keeps the test\'s name and its captures\' '
          'names, so its baselines still match.',
          style: FuzzText.body.copyWith(color: c.textSecondary),
        ))
        ..add(const SizedBox(height: 16));
    }
    if (_resumed && _changed) {
      children
        ..add(_resumedNote(context))
        ..add(const SizedBox(height: 16));
    } else if (_starter case final starter?) {
      children
        ..add(_starterNote(context, starter))
        ..add(const SizedBox(height: 16));
    }
    if (_fields.isNotEmpty) {
      children.add(_sectionHeader(context, 'Fields'));
      for (final f in _fields) {
        children.add(const SizedBox(height: 12));
        children.add(_fieldCard(f));
      }
    }
    if (_variants.isNotEmpty) {
      children.add(const SizedBox(height: 20));
      children.add(Row(
        children: [
          _sectionHeader(context, 'Variants (${_variants.length})'),
          const Spacer(),
          if (_variants.length > 1)
            TextButton(
              key: const Key('remove-variants'),
              onPressed: _saving
                  ? null
                  : () => setState(() {
                        for (final v in _variants) {
                          v.value.dispose();
                        }
                        _variants.clear();
                      }),
              child: const Text('Remove all'),
            ),
        ],
      ));
      children.add(const SizedBox(height: 4));
      children.add(Text(
        'The field values above are the control: values the form accepts. '
        'Each variant runs the test again with one field changed.',
        style: FuzzText.caption.copyWith(color: c.textMuted),
      ));
      if (_fields.where((f) => f.selector == _expectSelector).firstOrNull case final field?) {
        children.add(Text(
          'The outcome expected of ${_fieldTitle(field)} waits: with variants, each has its own.',
          key: const Key('expect-waits'),
          style: FuzzText.caption.copyWith(color: c.textMuted),
        ));
      }
      for (final v in _variants) {
        children.add(const SizedBox(height: 8));
        children.add(_place(
            'variant-${v.id}', _variantRow(v, troubled: troubled.contains('variant-${v.id}'))));
      }
    }
    if (_fields.isNotEmpty || _editing) {
      children
        ..add(const SizedBox(height: 20))
        ..add(_place('wait', _waitRow(context)));
    }
    if (_ctas.isNotEmpty) {
      if (children.isNotEmpty) children.add(const SizedBox(height: 20));
      children.add(_place('clicks', _sectionHeader(context, 'Buttons and links')));
      for (final c in _ctas) {
        children.add(const SizedBox(height: 8));
        children.add(_ctaCard(c));
      }
    }
    children.add(const SizedBox(height: 20));
    children.add(Row(
      children: [
        _sectionHeader(context, 'Checks after the clicks'),
        const Spacer(),
        TextButton.icon(
          onPressed: _saving ? null : _addCheck,
          icon: const Icon(Icons.add, size: 16),
          label: const Text('Add check'),
        ),
      ],
    ));
    for (final (i, check) in _checks.indexed) {
      children.add(const SizedBox(height: 8));
      children.add(_place('check-$i', _checkCard(check, troubled: troubled.contains('check-$i'))));
    }
    if (_edit case final edit?) children.addAll(_keptSection(context, edit));
    return ListView(
      controller: _fieldsScroll,
      padding: const EdgeInsets.all(16),
      children: children,
    );
  }

  /// The wait between filling the form and the clicks.
  Widget _waitRow(BuildContext context) {
    final c = context.fuzz;
    return Row(
      children: [
        Expanded(
          child: Text('Wait after filling, for forms with time-based spam checks '
              'such as Drupal Honeypot (5 seconds)',
              style: FuzzText.body.copyWith(color: c.textPrimary)),
        ),
        const SizedBox(width: 12),
        SizedBox(
          width: 120,
          child: TextField(
            key: const Key('wait-after-filling'),
            controller: _wait,
            enabled: !_saving,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(isDense: true, hintText: 'none', suffixText: 'seconds'),
            onChanged: (_) {
              _typing = 'wait';
              setState(() {});
            },
          ),
        ),
      ],
    );
  }

  /// The saved test's steps the builder has no control for, which saving
  /// keeps where they are.
  List<Widget> _keptSection(BuildContext context, TestEdit edit) {
    if (edit.kept.every(_removed.contains)) return const [];
    final c = context.fuzz;
    final here = {for (final f in _fields) f.selector, for (final cta in _ctas) cta.selector};
    return [
      const SizedBox(height: 20),
      _sectionHeader(context, 'Also in this test'),
      const SizedBox(height: 8),
      for (final i in edit.kept)
        if (!_removed.contains(i))
          Row(
            key: ValueKey('kept-$i'),
            children: [
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(
                      text: describeStep(JourneyStep(step: edit.flow[i], action: 0)),
                      style: FuzzText.body.copyWith(color: c.textPrimary),
                    ),
                    if (edit.flow[i]['selector'] case final String s when !here.contains(s))
                      TextSpan(
                        text: '   not on the page as it opens',
                        style: FuzzText.caption.copyWith(color: c.textMuted),
                      ),
                  ]),
                ),
              ),
              IconButton(
                tooltip: 'Remove this step',
                icon: const Icon(Icons.close, size: 18),
                onPressed: _saving ? null : () => setState(() => _removeKept(i)),
              ),
            ],
          ),
    ];
  }

  /// The path of [page], or its whole address when it is on another site.
  String _addressOf(ScannedPage page) {
    final uri = Uri.tryParse(page.url);
    final base = Uri.tryParse(widget.project.baseUrl);
    final same = uri != null &&
        base != null &&
        (uri.scheme, uri.host, uri.port) == (base.scheme, base.host, base.port);
    return same ? pathOf(page.url) : page.url;
  }

  /// How many form fields a page has, or when the scan didn't count them its
  /// buttons and links, kept short so the page's path has the room.
  Widget _countBadge(BuildContext context, IconData icon, int count, String what) {
    final c = context.fuzz;
    return Tooltip(
      message: what,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: c.textMuted),
          const SizedBox(width: 4),
          Text('$count', style: FuzzText.caption.copyWith(color: c.textMuted)),
        ],
      ),
    );
  }

  Widget _sectionHeader(BuildContext context, String title) {
    final c = context.fuzz;
    return Text(
      title.toUpperCase(),
      style: FuzzText.label.copyWith(
        color: c.textMuted,
        letterSpacing: 0.8,
        fontWeight: FontWeight.w500,
      ),
    );
  }

  Widget _ctaCard(ExtractedCta cta) {
    final c = context.fuzz;
    final selected = _selectedCtas.contains(cta.selector);
    final label = cta.label?.isNotEmpty == true ? cta.label! : cta.selector;
    final kindChip = cta.kind == 'link' ? 'link' : 'button';
    return Container(
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(
          color: selected ? c.accentFill : c.border,
          width: selected ? 1 : 0.5,
        ),
      ),
      child: InkWell(
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        onTap: cta.disabled || _saving
            ? null
            : () => setState(() {
                  if (selected) {
                    _selectedCtas.remove(cta.selector);
                  } else {
                    _selectedCtas.add(cta.selector);
                  }
                }),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Checkbox(
                value: selected,
                onChanged: cta.disabled || _saving
                    ? null
                    : (v) => setState(() {
                          if (v == true) {
                            _selectedCtas.add(cta.selector);
                          } else {
                            _selectedCtas.remove(cta.selector);
                          }
                        }),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            label,
                            style: FuzzText.heading
                                .copyWith(color: c.textPrimary),
                          ),
                        ),
                        Text(
                          cta.disabled ? '$kindChip · disabled' : kindChip,
                          style:
                              FuzzText.caption.copyWith(color: c.textMuted),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      cta.selector,
                      style:
                          FuzzText.mono.copyWith(color: c.textSecondary, fontSize: 11),
                    ),
                    if (cta.href != null && cta.href!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        cta.href!,
                        style:
                            FuzzText.mono.copyWith(color: c.textMuted, fontSize: 11),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fieldCard(ExtractedField field) {
    final c = context.fuzz;
    final controller = _values[field.selector]!;
    final suggestions = _suggestions[field.selector] ?? const <FieldSuggestion>[];
    final label = _fieldTitle(field);
    final addable = [
      for (final s in suggestions)
        if (s.expect != null && !(s.needsNovalidate && !_novalidate) && _variantOf(field, s) == null) s,
    ];
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: FuzzText.heading.copyWith(color: c.textPrimary),
                ),
              ),
              Tooltip(
                message: '${field.kind}${field.type != null ? "/${field.type}" : ""}',
                child: Text(
                  fieldKindLabel(field.kind, field.type),
                  style: FuzzText.caption.copyWith(color: c.textMuted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            field.selector,
            style: FuzzText.mono.copyWith(color: c.textSecondary, fontSize: 11),
          ),
          const SizedBox(height: 8),
          if (_isToggle(field))
            _toggleControl(field)
          else if (_isFile(field))
            Text(
              'Tests don\'t set file inputs.',
              style: FuzzText.caption.copyWith(color: c.textMuted),
            )
          else if (_isSelect(field))
            _selectControl(field)
          else ...[
            TextField(
              key: ValueKey('value-${field.selector}'),
              controller: controller,
              enabled: !_saving,
              style: _valueStyle(context),
              decoration: InputDecoration(
                isDense: true,
                hintText: field.validation.required ? 'required' : 'value',
                suffixIcon: controller.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () => setState(() => controller.clear()),
                      ),
              ),
              onChanged: (_) {
                _typing = 'value-${field.selector}';
                setState(() => _onValueEdited(field.selector));
              },
            ),
            if (field.validation.required &&
                controller.text.isEmpty &&
                _variants.any((v) => v.kind == _fill && v.selector == field.selector))
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Needs a value the form accepts: the control run sends this field empty.',
                  key: ValueKey('control-empty-${field.selector}'),
                  style: FuzzText.caption.copyWith(color: c.warningText),
                ),
              ),
            if (_variants.isEmpty) ...[
              const SizedBox(height: 6),
              _expectSelectorRow(field),
            ],
            if (_canBeUnique(field)) _uniqueRow(field),
          ],
          if (!_isFile(field)) ...[
            if (suggestions.any((s) => s.expect != null)) ...[
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerLeft,
                child: WhyOff(
                  addable.isEmpty ? 'Every one that can be a variant is one already.' : null,
                  child: TextButton.icon(
                    onPressed: _saving || addable.isEmpty
                        ? null
                        : () => setState(() {
                              for (final s in addable) {
                                _addVariant(field, s, quiet: true);
                              }
                            }),
                    icon: const Icon(Icons.playlist_add, size: 16),
                    label: const Text('Add all with an expectation'),
                  ),
                ),
              ),
            ],
            if (suggestions.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: suggestions
                    .map((s) => _chip(s, field))
                    .toList(growable: false),
              ),
              if (!_novalidate && suggestions.any((s) => s.needsNovalidate)) ...[
                const SizedBox(height: 4),
                Text(
                  _offChipNote,
                  key: ValueKey('needs-novalidate-${field.selector}'),
                  style: FuzzText.caption.copyWith(color: c.textMuted),
                ),
              ],
            ],
          ],
        ],
      ),
    );
  }

  static const _toggleTypes = {'checkbox', 'radio'};

  bool _isToggle(ExtractedField f) =>
      f.kind == 'input' && _toggleTypes.contains(f.type);

  bool _isFile(ExtractedField f) => f.kind == 'input' && f.type == 'file';

  /// Text inputs and textareas: a mark in an email, number, or URL would
  /// make the value invalid.
  bool _canBeUnique(ExtractedField f) =>
      f.kind == 'textarea' || (f.kind == 'input' && (f.type == null || f.type == 'text'));

  bool _isSelect(ExtractedField f) => f.kind == 'select' && f.options.isNotEmpty;

  static String _optionText(FieldOption o) =>
      o.label.isNotEmpty ? o.label : (o.value.isEmpty ? '(empty option)' : o.value);

  /// Leave the select as the page set it, or choose one of its options.
  Widget _selectControl(ExtractedField field) {
    final c = context.fuzz;
    return Align(
      alignment: Alignment.centerLeft,
      child: DropdownButton<String?>(
        key: ValueKey('select-${field.selector}'),
        value: _selects[field.selector],
        isDense: true,
        style: FuzzText.body.copyWith(color: c.textPrimary),
        items: [
          const DropdownMenuItem(value: null, child: Text('leave')),
          for (final o in field.options)
            DropdownMenuItem(value: o.value, child: Text(_optionText(o))),
          if (_selects[field.selector] case final value? when !_offers(field.selector, value))
            DropdownMenuItem(value: value, child: Text('"$value" (not in the list)')),
        ],
        onChanged: _saving
            ? null
            : (v) => setState(() {
                  if (v == null) {
                    _selects.remove(field.selector);
                  } else {
                    _selects[field.selector] = v;
                  }
                }),
      ),
    );
  }

  /// Leave, check, or uncheck; a radio can only be selected.
  Widget _toggleControl(ExtractedField field) {
    final radio = field.type == 'radio';
    return Align(
      alignment: Alignment.centerLeft,
      child: SegmentedButton<String>(
        segments: [
          const ButtonSegment(value: '', label: Text('leave')),
          ButtonSegment(value: 'check', label: Text(radio ? 'select' : 'check')),
          if (!radio)
            const ButtonSegment(value: 'uncheck', label: Text('uncheck')),
        ],
        selected: {_toggles[field.selector] ?? ''},
        showSelectedIcon: false,
        onSelectionChanged: _saving
            ? null
            : (s) => setState(() {
                  final action = s.first;
                  if (action.isEmpty) {
                    _toggles.remove(field.selector);
                  } else if (radio) {
                    _pickRadio(field);
                  } else {
                    _toggles[field.selector] = action;
                  }
                }),
      ),
    );
  }

  /// A value worth trying. Pressing it makes it a variant, and pressing it
  /// again takes that variant out; while it is one it wears a tick.
  Widget _chip(FieldSuggestion s, ExtractedField field) {
    final color = context.categories.style(s.category);
    final variant = _variantOf(field, s);
    final off = s.needsNovalidate && !_novalidate && variant == null;
    final lines = [
      s.category,
      s.label,
      if (s.interact == null) shownValue(s.value),
      if (s.expect != null) 'expected ${s.expect}',
      if (s.value.contains(payloadPlaceholder)) payloadTokenHelp,
      if (off) _needsNovalidateNote,
      if (variant != null) 'A variant already: ${variant.id}. Press to take it out.',
    ];
    return ActionChip(
      key: ValueKey('chip-${field.selector}-${s.label}'),
      visualDensity: VisualDensity.compact,
      tooltip: lines.join('\n'),
      backgroundColor: color.bg,
      side: variant == null
          ? BorderSide(color: color.border)
          : BorderSide(color: color.fg, width: 1.5),
      avatar: variant != null
          ? Icon(Icons.check,
              key: ValueKey('is-variant-${field.selector}-${s.label}'),
              size: 14,
              color: color.fg,
              semanticLabel: 'A variant')
          : color.icon == null
              ? null
              : Icon(color.icon, size: 13, color: color.iconColor),
      label: Text(
        s.label,
        style: FuzzText.caption.copyWith(color: color.fg),
      ),
      onPressed: _saving || off
          ? null
          : () => setState(() => variant == null ? _addVariant(field, s) : _removeVariant(variant)),
    );
  }

  /// The choices a choice variant's dropdown offers, by override value.
  Map<String, String> _choiceItems(_VariantDraft v, ExtractedField? field) {
    switch (v.kind) {
      case _select:
        final items = {
          for (final o in field?.options ?? const <FieldOption>[]) o.value: _optionText(o),
        };
        items.putIfAbsent(v.value.text, () => '"${v.value.text}" (not in the list)');
        return items;
      case _checkbox:
        return const {
          'check': 'checked',
          'uncheck': 'unchecked',
          'skip': 'left as the page set it',
        };
      default:
        return {
          for (final r in _radioGroup(v.group!))
            r.selector: '${r.label?.isNotEmpty == true ? r.label! : r.selector} chosen',
          'skip': 'none chosen',
        };
    }
  }

  Widget _fillValueEditor(_VariantDraft v) {
    final c = context.fuzz;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: v.value,
          enabled: !_saving,
          style: _valueStyle(context),
          decoration: const InputDecoration(
            isDense: true,
            hintText: '(empty)',
          ),
          onChanged: (_) {
            _typing = 'variant-${v.id}';
            setState(v.onValueEdited);
          },
        ),
        if (v.expectCleared)
          _note('Changed, so what was expected of it was cleared', key: ValueKey('cleared-${v.id}')),
        if (v.value.text.isNotEmpty && v.value.text.trim().isEmpty)
          _note(shownValue(v.value.text)),
        if (v.value.text.contains(payloadPlaceholder))
          Tooltip(
            message: payloadTokenHelp,
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '$payloadPlaceholder becomes a token when the test runs',
                key: ValueKey('token-note-${v.id}'),
                style: FuzzText.caption.copyWith(color: c.textMuted),
              ),
            ),
          ),
      ],
    );
  }

  /// A few small words under a value.
  Widget _note(String text, {Key? key}) => Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text(text,
            key: key, style: FuzzText.caption.copyWith(color: context.fuzz.textMuted)),
      );

  Widget _choiceDropdown(_VariantDraft v, ExtractedField? field) {
    final c = context.fuzz;
    final items = _choiceItems(v, field);
    return DropdownButton<String>(
      key: ValueKey('choice-${v.id}'),
      value: items.containsKey(v.value.text) ? v.value.text : null,
      isDense: true,
      isExpanded: true,
      style: FuzzText.caption.copyWith(color: c.textPrimary),
      items: [
        for (final e in items.entries)
          DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
      ],
      onChanged: _saving
          ? null
          : (choice) => setState(() {
                if (choice != null) v.setChoice(choice);
              }),
    );
  }

  Widget _variantRow(_VariantDraft v, {bool troubled = false}) {
    final c = context.fuzz;
    final field = _fields.where((f) => f.selector == v.selector).firstOrNull;
    return Container(
      key: ValueKey('variant-${v.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: _cardOf(context, troubled: troubled),
      child: Row(
        children: [
          SizedBox(
            width: 180,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(field != null ? _fieldTitle(field) : v.selectors.join(', '),
                    style: FuzzText.caption.copyWith(color: c.textPrimary)),
                Text(v.id,
                    style: FuzzText.mono.copyWith(color: c.textSecondary, fontSize: 11)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: switch (v.kind) {
              _kept => Text(
                  v.selectors.length > 1
                      ? 'Changes ${v.selectors.length} fields at once. Saving keeps it as it is.'
                      : 'Changes something this page doesn\'t show. Saving keeps it as it is.',
                  style: FuzzText.caption.copyWith(color: c.textMuted),
                ),
              _fill => _fillValueEditor(v),
              _ => _choiceDropdown(v, field),
            },
          ),
          const SizedBox(width: 8),
          if (v.kind != _kept)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Should be', style: FuzzText.caption.copyWith(color: c.textMuted)),
                DropdownButton<String?>(
                  value: v.expect,
                  isDense: true,
                  underline: const SizedBox.shrink(),
                  style: FuzzText.caption.copyWith(color: c.textPrimary),
                  items: const [
                    DropdownMenuItem(value: null, child: Text('not set')),
                    DropdownMenuItem(value: 'accepted', child: Text('accepted')),
                    DropdownMenuItem(value: 'rejected', child: Text('rejected')),
                  ],
                  onChanged: _saving ? null : (e) => setState(() => v.setExpect(e)),
                ),
              ],
            ),
          IconButton(
            tooltip: 'Remove variant',
            icon: const Icon(Icons.close, size: 18),
            onPressed: _saving ? null : () => setState(() => _removeVariant(v)),
          ),
        ],
      ),
    );
  }

  Widget _uniqueRow(ExtractedField field) {
    final c = context.fuzz;
    final underTest = _variants.isEmpty && _expectSelector == field.selector;
    return Align(
      alignment: Alignment.centerLeft,
      child: Tooltip(
        message: underTest
            ? 'A value with an expected outcome is the one under test, so it is sent as written.'
            : 'Adds a short code (" fz-" and 8 digits), new on every run, so a site that '
                'refuses text it has already seen (a WordPress comment) judges each run on '
                'its own value. Captures mask the code; results show the value as written.',
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Checkbox(
              key: ValueKey('unique-${field.selector}'),
              value: !underTest && _unique.contains(field.selector),
              visualDensity: VisualDensity.compact,
              onChanged: _saving || underTest
                  ? null
                  : (v) => setState(() => v == true
                      ? _unique.add(field.selector)
                      : _unique.remove(field.selector)),
            ),
            Text(
              'New each run',
              style: FuzzText.caption
                  .copyWith(color: underTest ? c.textMuted : c.textPrimary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _expectSelectorRow(ExtractedField field) {
    final c = context.fuzz;
    final current = _expectSelector == field.selector ? _expectOutcome : null;
    return Row(
      children: [
        Text('Expected outcome',
            style: FuzzText.caption.copyWith(color: c.textMuted)),
        const SizedBox(width: 8),
        DropdownButton<String?>(
          value: current,
          isDense: true,
          underline: const SizedBox.shrink(),
          style: FuzzText.caption.copyWith(color: c.textPrimary),
          items: const [
            DropdownMenuItem(value: null, child: Text('none')),
            DropdownMenuItem(value: 'accepted', child: Text('accepted')),
            DropdownMenuItem(value: 'rejected', child: Text('rejected')),
          ],
          onChanged: _saving
              ? null
              : (v) => setState(() => _setExpect(field.selector, v)),
        ),
        if (_expectCleared == field.selector) ...[
          const SizedBox(width: 8),
          Expanded(
            child: Text('Cleared, since the value changed',
                key: ValueKey('expect-cleared-${field.selector}'),
                style: FuzzText.caption.copyWith(color: c.textMuted)),
          ),
        ],
      ],
    );
  }

  /// A row's card, in the warning colour while it keeps the test from being
  /// saved.
  BoxDecoration _cardOf(BuildContext context, {required bool troubled}) {
    final c = context.fuzz;
    return BoxDecoration(
      color: c.surface2,
      borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
      border: troubled
          ? Border.all(color: c.warningText)
          : Border.all(color: c.border, width: 0.5),
    );
  }

  Widget _checkCard(_CheckDraft check, {bool troubled = false}) {
    final c = context.fuzz;
    final hint = _checkInputLabel[check.check];
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: _cardOf(context, troubled: troubled),
      child: Row(
        children: [
          DropdownButton<String>(
            value: check.check,
            isDense: true,
            style: FuzzText.body.copyWith(color: c.textPrimary),
            items: [
              for (final kind in _checkInputLabel.keys)
                DropdownMenuItem(value: kind, child: Text(checkLabel(kind))),
            ],
            onChanged: _saving
                ? null
                : (v) => setState(() => check.check = v ?? check.check),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: hint == null
                ? Text('No console or page errors since the page loaded',
                    style: FuzzText.caption.copyWith(color: c.textSecondary))
                : check.check == 'field_invalid' && _fields.isNotEmpty
                    ? DropdownButton<String>(
                        value: _fields.any((f) => f.selector == check.input.text)
                            ? check.input.text
                            : null,
                        isExpanded: true,
                        isDense: true,
                        hint: const Text('Field'),
                        items: [
                          for (final f in _fields)
                            DropdownMenuItem(
                                value: f.selector, child: Text(_fieldTitle(f))),
                        ],
                        onChanged: _saving
                            ? null
                            : (v) => setState(() => check.input.text = v ?? ''),
                      )
                    : TextField(
                        controller: check.input,
                        enabled: !_saving,
                        style: _valueStyle(context),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: hint,
                        ),
                        onChanged: (_) {
                          _typing = 'check-${_checks.indexOf(check)}';
                          setState(() {});
                        },
                      ),
          ),
          IconButton(
            tooltip: 'Remove check',
            icon: const Icon(Icons.close, size: 18),
            onPressed: _saving
                ? null
                : () => setState(() {
                      _checks.remove(check);
                      check.input.dispose();
                    }),
          ),
        ],
      ),
    );
  }

  /// Says the test was brought back, with the way to begin again.
  Widget _resumedNote(BuildContext context) {
    final c = context.fuzz;
    return Container(
      key: const Key('resumed-note'),
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      decoration: BoxDecoration(
        color: c.surface1,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              [
                'Picked up where you left off.',
                if (_leftOut > 0)
                  '${_leftOut == 1 ? '1 setting was' : '$_leftOut settings were'} left out: '
                      'the page no longer has what they were for.',
              ].join(' '),
              style: FuzzText.body.copyWith(color: c.textSecondary),
            ),
          ),
          TextButton(
            key: const Key('start-over'),
            onPressed: _saving ? null : _startOver,
            child: const Text('Start over'),
          ),
        ],
      ),
    );
  }

  Widget _starterNote(BuildContext context, StarterTest starter) {
    final c = context.fuzz;
    final page = _selectedPage;
    final path = page == null ? '' : (Uri.tryParse(page.url)?.path ?? '');
    final lines = [
      'Started from the form on ${path.isEmpty ? '/' : path}. Check the values before '
          'the first run: every run really submits the form.',
      ?starter.note,
      if (starter.leftOutNeedsNovalidate > 0)
        '${starter.leftOutNeedsNovalidate} more need "Bypass browser validation": '
            'turn it on, then add them from the chips.',
      if (starter.leftOutOverCap > 0)
        '${starter.leftOutOverCap} more were left off: a test holds at most $_maxVariants variants.',
    ];
    return Container(
      key: const Key('starter-note'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface1,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final line in lines)
            Text(line, style: FuzzText.body.copyWith(color: c.textSecondary)),
        ],
      ),
    );
  }

  /// What keeps the test from being saved, over the buttons, from the moment
  /// it does. Show goes to the first.
  Widget _problemStrip(BuildContext context, List<_Problem> problems) {
    final c = context.fuzz;
    final first = problems.first;
    final more = problems.length - 1;
    return Container(
      key: const Key('problems'),
      color: c.warningBg,
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
      child: Row(
        children: [
          Icon(Icons.info_outline, size: 16, color: c.warningText),
          const SizedBox(width: FuzzSpace.sm),
          Expanded(
            child: Tooltip(
              message: more == 0 ? '' : [for (final p in problems.take(10)) p.text].join('\n'),
              child: Text(
                first.text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: FuzzText.body.copyWith(color: c.warningText),
              ),
            ),
          ),
          if (more > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: FuzzSpace.sm),
              child: Text('and $more more', style: FuzzText.caption.copyWith(color: c.warningText)),
            ),
          TextButton(
            key: const Key('show-problem'),
            style: TextButton.styleFrom(foregroundColor: c.warningText),
            onPressed: first.at == null ? null : () => _show(first),
            child: const Text('Show'),
          ),
        ],
      ),
    );
  }

  Widget _footer(BuildContext context, List<_Problem> problems) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (problems.isNotEmpty) _problemStrip(context, problems),
          _buttons(context),
        ],
      );

  Widget _buttons(BuildContext context) {
    final c = context.fuzz;
    final whyOff = _whyNoSave;
    final filledCount = _filledFields().length + _toggles.length + _selects.length;
    final ctaCount = _selectedCtas.length;
    final summary = _selectedPage == null
        ? 'Pick a page to begin.'
        : _ctas.isEmpty
            ? '$filledCount of ${_fields.length} fields filled'
            : '$filledCount of ${_fields.length} fields · '
                '$ctaCount of ${_ctas.length} buttons and links';
    return Container(
      decoration: BoxDecoration(
        color: c.surface2,
        border: Border(top: BorderSide(color: c.border, width: 0.5)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: LayoutBuilder(builder: (context, box) => Row(
        children: [
          if (_seen != null) ...[
            UndoButtons(onUndo: onUndo, onRedo: onRedo, compact: box.maxWidth < 1040),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Text(
              summary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: FuzzText.body.copyWith(color: c.textSecondary),
            ),
          ),
          const SizedBox(width: 12),
          Tooltip(
            message: 'Turns off the browser\'s own form checks so the value '
                'reaches the server and its validation is tested.',
            child: InkWell(
              onTap: _saving ? null : () => setState(() => _novalidate = !_novalidate),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Switch(
                    key: const ValueKey('novalidate'),
                    value: _novalidate,
                    onChanged: _saving ? null : (v) => setState(() => _novalidate = v),
                  ),
                  const SizedBox(width: 4),
                  Text('Bypass browser validation',
                      style: FuzzText.body.copyWith(color: c.textSecondary)),
                ],
              ),
            ),
          ),
          const SizedBox(width: 16),
          if (_editing) ...[
            Tooltip(
              message: 'A run submits the form ${_submits == 1 ? 'once' : '$_submits times'}. (⌘R)',
              child: OutlinedButton.icon(
                key: const Key('save-and-run'),
                onPressed: onRun?.press,
                icon: const Icon(Icons.play_arrow),
                label: Text([
                  _changed ? 'Save and run' : 'Run',
                  if (_selectedCtas.isNotEmpty)
                    '$_submits ${_submits == 1 ? 'submit' : 'submits'}',
                ].join(': ')),
              ),
            ),
            const SizedBox(width: 8),
          ] else if (widget.onRunTest != null) ...[
            WhyOff(
              whyOff,
              keys: '⌘R',
              child: OutlinedButton.icon(
                key: const Key('save-and-run'),
                onPressed: onRun?.press,
                icon: const Icon(Icons.play_arrow),
                label: Text([
                  'Save and run',
                  if (_selectedCtas.isNotEmpty)
                    '$_submits ${_submits == 1 ? 'submit' : 'submits'}',
                ].join(': ')),
              ),
            ),
            const SizedBox(width: 8),
          ],
          WhyOff(
            whyOff,
            keys: '⌘S',
            child: FilledButton.icon(
              key: const Key('save-test'),
              onPressed: onSave.press,
              icon: const Icon(Icons.save),
              label: Text(_editing ? 'Save changes' : 'Save test'),
            ),
          ),
        ],
      )),
    );
  }
}

/// Something that keeps the test from being saved, in words, and its place
/// in the list.
typedef _Problem = ({String text, String? at});

/// [value] as a tooltip shows it: nothing and spaces in words, and a long one
/// cut short.
String shownValue(String value) {
  const most = 200;
  if (value.isEmpty) return '(empty)';
  if (value.trim().isEmpty) {
    return value.split('').every((c) => c == ' ')
        ? (value.length == 1 ? '1 space' : '${value.length} spaces')
        : 'only spaces and line breaks';
  }
  if (value.length <= most) return value;
  return '${String.fromCharCodes(value.runes.take(most))}… (${value.length} characters)';
}

/// Typed values, selectors, and payloads: the monospaced face at body size,
/// so they read exactly as they will be sent.
TextStyle _valueStyle(BuildContext context) =>
    FuzzText.mono.copyWith(fontSize: 13, color: context.fuzz.textPrimary);

/// What kind of field this is, in words: `input/email` is an email field.
String fieldKindLabel(String kind, String? type) => switch ((kind, type)) {
      ('textarea', _) => 'text area',
      ('select', _) => 'dropdown',
      (_, 'checkbox') || ('checkbox', _) => 'checkbox',
      (_, 'radio') || ('radio', _) => 'radio button',
      ('input', null || 'text') => 'text field',
      ('input', 'tel') => 'phone field',
      ('input', 'url') => 'web address field',
      ('input', final t?) => '$t field',
      _ => type == null ? kind : '$kind $type',
    };

/// The input each expect-step check takes, or null when it takes none.
const _checkInputLabel = <String, String?>{
  'text_visible': 'Text that should be visible',
  'url': 'The URL contains',
  'element_visible': 'CSS selector that should be visible',
  'element_hidden': 'CSS selector that should be hidden',
  'field_invalid': 'CSS selector of the field',
  'response_status': 'Status, e.g. 200 or 4xx',
  'no_console_errors': null,
};

const _checkInputKey = {
  'text_visible': 'text',
  'url': 'value',
  'element_visible': 'selector',
  'element_hidden': 'selector',
  'field_invalid': 'selector',
  'response_status': 'status',
};

const _fill = 'fill';
const _select = 'select';
const _checkbox = 'checkbox';
const _radio = 'radio';

/// A saved variant the builder can't show, which it keeps as it is.
const _kept = 'kept';

/// The key an interact override gives its new setting under, by kind.
const _overrideKey = {_select: 'value', _checkbox: 'action', _radio: 'select'};

const _needsNovalidateNote = 'A value the list does not offer reaches the server only '
    'with browser validation bypassed: turn on "Bypass browser validation" at the bottom.';

const _offChipNote = '"value not in options" is off: a browser can only choose an option '
    'the list offers, so it needs "Bypass browser validation", at the bottom, '
    'for the server\'s own check to be tested.';

/// One variant: another value for one field, and what the form should do
/// with it. Changing the value clears the expectation, which belongs to the
/// value it was set for.
///
/// A fill variant types [value]. A choice variant ([kind] `select`,
/// `checkbox`, or `radio`) overrides the flow's interact step for its
/// control, and [value] holds the override: a select's option, a checkbox's
/// action (`check`, `uncheck`, or `skip`), or a radio's chosen selector or
/// `skip`. A radio variant belongs to [group] and is saved under the radio
/// the control selects there.
class _VariantDraft {
  _VariantDraft({
    required this.id,
    required this.selector,
    required String value,
    this.expect,
    this.kind = _fill,
    this.group,
    this.raw,
  })  : value = TextEditingController(text: value),
        _expectValue = value;

  /// [raw], a saved variant, kept as it is.
  _VariantDraft.kept(Map<String, dynamic> raw)
      : this(id: raw['id'] as String, selector: '', value: '', kind: _kept, raw: raw);

  factory _VariantDraft.fromJson(Map<String, dynamic> json) => _VariantDraft(
        raw: json['raw'] as Map<String, dynamic>?,
        id: json['id'] as String,
        selector: json['selector'] as String,
        value: json['value'] as String,
        expect: json['expect'] as String?,
        kind: json['kind'] as String,
        group: json['group'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'selector': selector,
        'value': value.text,
        'expect': ?expect,
        'kind': kind,
        'group': ?group,
        'raw': ?raw,
      };

  /// What it changes: one field, or for a kept one all it names.
  List<String> get selectors => raw == null
      ? [selector]
      : [
          for (final key in ['fill', 'interact'])
            ...(raw![key] as Map? ?? const {}).keys.cast<String>(),
        ];

  bool changes(Object? selector) => selectors.contains(selector);

  final String id;
  final String selector;
  final String kind;
  final String? group;

  /// The variant as saved, for one the builder keeps as it is.
  final Map<String, dynamic>? raw;
  final TextEditingController value;
  String? expect;
  String _expectValue;

  /// Whether what was expected just went, since the value changed.
  bool expectCleared = false;

  void setChoice(String choice) {
    value.text = choice;
    onValueEdited();
  }

  void setExpect(String? outcome) {
    expectCleared = false;
    expect = outcome;
    _expectValue = value.text;
  }

  void onValueEdited() {
    if (expect == null || value.text == _expectValue) return;
    expect = null;
    expectCleared = true;
  }
}

class _CheckDraft {
  String check = 'text_visible';

  /// Its place in the saved test's flow; null for a check added since.
  int? at;
  final TextEditingController input = TextEditingController();

  /// The `expect` step, or null when the check's input is still empty.
  Map<String, Object>? toStep() {
    final key = _checkInputKey[check];
    if (key == null) return {'kind': 'expect', 'check': check};
    final value = input.text.trim();
    if (value.isEmpty) return null;
    return {'kind': 'expect', 'check': check, key: value};
  }
}

class _SaveTestDraft {
  _SaveTestDraft({
    required this.name,
    required this.filename,
    required this.captureName,
  });

  final String name;
  final String filename;
  final String captureName;
}

/// The default capture name for a test: its name made filename-safe, the way
/// the engine names its files, so two tests built here never share a baseline.
String captureNameFor(String testName) => fileSafeName(testName, empty: 'test');

/// Says where a test was saved, and offers to run it.
class SavedTestDialog extends StatelessWidget {
  const SavedTestDialog({
    super.key,
    required this.name,
    required this.testPath,
    required this.returnLabel,
    required this.canRun,
  });

  final String name;
  final String testPath;
  final String returnLabel;
  final bool canRun;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return AlertDialog(
      title: Text('Saved "$name"'),
      content: Text(testPath, style: FuzzText.mono.copyWith(color: c.textSecondary)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(returnLabel),
        ),
        if (canRun)
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Run now'),
          ),
      ],
    );
  }
}

/// Asks for the test's names and saves it, staying open with what was typed
/// when the engine refuses. A name another test has is caught as it is typed.
class _SaveTestDialog extends StatefulWidget {
  const _SaveTestDialog({
    required this.initialName,
    required this.tests,
    required this.save,
    this.captureSuffix = '',
    this.run = false,
  });

  final String initialName;

  /// Follows the test name in the default capture name.
  final String captureSuffix;

  /// The project's tests, by their paths.
  final List<String> tests;

  /// Whether the test runs once it is saved.
  final bool run;
  final Future<SavedTest> Function(_SaveTestDraft draft) save;

  @override
  State<_SaveTestDialog> createState() => _SaveTestDialogState();
}

class _SaveTestDialogState extends State<_SaveTestDialog> with EnterSubmits<_SaveTestDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.initialName);
  late final TextEditingController _capture =
      TextEditingController(text: _captureFor(widget.initialName));

  String _captureFor(String name) => '${captureNameFor(name)}${widget.captureSuffix}';
  bool _captureEdited = false;
  final TextEditingController _filename = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _busy = false;

  /// Why the engine refused the last save, and the capture name it refused
  /// when that was why.
  String? _error;
  String? _captureTaken;

  /// Files the engine said are there already, which the project doesn't list.
  final _found = <String>{};

  @override
  void dispose() {
    _name.dispose();
    _filename.dispose();
    _capture.dispose();
    super.dispose();
  }

  String? _checkName(String? name) {
    if (name == null || name.trim().isEmpty) return 'Required';
    if (_filename.text.trim().isNotEmpty) return null;
    return testNameTaken(name, [...widget.tests, ..._found]) ? nameTaken : null;
  }

  String? _checkFile(String? file) {
    final path = file?.trim().toLowerCase() ?? '';
    return path.isNotEmpty && [...widget.tests, ..._found].any((t) => t.toLowerCase() == path)
        ? 'The project already has this file.'
        : null;
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    final draft = _SaveTestDraft(
      name: _name.text.trim(),
      filename: _filename.text.trim(),
      captureName: _capture.text.trim(),
    );
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final saved = await widget.save(draft);
      if (mounted) Navigator.of(context).pop((name: draft.name, saved: saved));
    } catch (e) {
      if (!mounted) return;
      final raw = rawError(e);
      setState(() {
        _busy = false;
        if (raw.contains('refusing to overwrite existing file')) {
          _found.add(draft.filename.isEmpty ? testFileOf(draft.name) : draft.filename);
        } else if (raw.contains('would share baselines')) {
          _captureTaken = draft.captureName;
        } else {
          _error = plainError(raw);
        }
      });
      _form.currentState!.validate();
    }
  }

  @override
  VoidCallback? get onSubmit => _busy ? null : _save;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: const Text('Save test'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Form(
              key: _form,
              autovalidateMode: AutovalidateMode.onUserInteraction,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFormField(
                    controller: _name,
                    autofocus: true,
                    enabled: !_busy,
                    decoration: const InputDecoration(labelText: 'Test name'),
                    validator: _checkName,
                    onChanged: (v) {
                      if (!_captureEdited) _capture.text = _captureFor(v.trim());
                    },
                    onFieldSubmitted: (_) => _save(),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _capture,
                    enabled: !_busy,
                    decoration: const InputDecoration(
                      labelText: 'Capture name',
                      helperText:
                          'Names the approved screenshot, so no two tests in the project can share one',
                      helperMaxLines: 2,
                      errorMaxLines: 2,
                    ),
                    validator: (v) => _captureTaken != null && v?.trim() == _captureTaken
                        ? 'Another test in the project has a capture with this name.'
                        : null,
                    onChanged: (_) => _captureEdited = true,
                    onFieldSubmitted: (_) => _save(),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _filename,
                    enabled: !_busy,
                    decoration: const InputDecoration(
                      labelText: 'File in the project (optional)',
                      hintText: 'tests/<name>.json',
                      helperText: 'Left empty, the file is named after the test',
                    ),
                    validator: _checkFile,
                    onFieldSubmitted: (_) => _save(),
                  ),
                  if (_error case final error?) ...[
                    const SizedBox(height: 12),
                    Text(error,
                        key: const Key('save-error'),
                        style: FuzzText.caption.copyWith(color: c.dangerText)),
                  ],
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('save-dialog-save'),
            onPressed: _busy ? null : _save,
            child: Text(widget.run ? 'Save and run' : 'Save'),
          ),
        ],
      ),
    );
  }
}

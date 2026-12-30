import 'package:flutter_test/flutter_test.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/state/test_edit.dart';

ExtractedField _field(String selector, {String kind = 'input', String? type = 'text', String? name, List<String> options = const []}) =>
    ExtractedField.fromJson({
      'selector': selector,
      'kind': kind,
      'type': type,
      'name': name ?? selector.substring(1),
      'label': null,
      'validation': <String, dynamic>{},
      'options': [for (final o in options) {'value': o, 'label': o}],
    });

final _fields = [
  _field('#name'),
  _field('#email', type: 'email'),
  _field('#topic', kind: 'select', type: null, options: ['a', 'b']),
  _field('#small', type: 'radio', name: 'size'),
  _field('#large', type: 'radio', name: 'size'),
  _field('#agree', type: 'checkbox'),
];

const _visit = {'kind': 'visit', 'url': 'http://site.test/contact'};
const _send = {'kind': 'interact', 'selector': '#send', 'action': 'click'};
const _capture = {'kind': 'capture', 'name': 'contact', 'mask_selectors': ['.time']};

Map<String, dynamic> _fill(String selector, String value, {bool unique = false, String? expect}) => {
      'kind': 'fill',
      'selector': selector,
      'value': value,
      if (unique) 'unique': true,
      'expect': ?expect,
    };

TestEdit _edit(List<Map<String, dynamic>> flow) =>
    TestEdit({'name': 'contact', 'flow': flow}, fields: _fields);

List<Map<String, dynamic>> _merged(
  TestEdit edit, {
  Map<String, Map<String, dynamic>>? fields,
  List<String>? clicks,
  List<({int? at, Map<String, dynamic> step})>? checks,
  num? wait,
  bool keepWait = true,
  Set<int> removed = const {},
}) =>
    edit.merged(
      fields: fields ?? {for (final e in edit.fieldAt.entries) e.value: edit.flow[e.key]},
      order: [for (final f in _fields) f.selector],
      clicks: clicks ?? edit.clickAt.values.toList(),
      checks: checks ?? [for (final i in edit.checks) (at: i, step: edit.flow[i])],
      wait: wait ?? (keepWait && edit.waitAt != null ? edit.flow[edit.waitAt!]['seconds'] as num : null),
      removed: removed,
    );

void main() {
  test('a flow nothing changes comes out as it was, whatever is in it', () {
    final flow = <Map<String, dynamic>>[
      _visit,
      {'kind': 'capture', 'name': 'before', 'full_page': false},
      _fill('#email', 'a@b.co', unique: true),
      _fill('#name', ''),
      {'kind': 'interact', 'selector': '#large', 'action': 'check'},
      {'kind': 'interact', 'selector': '#gone', 'action': 'uncheck'},
      {'kind': 'wait', 'seconds': 5.0},
      {'kind': 'submit', 'selector': '#send'},
      {'kind': 'expect', 'check': 'text_visible', 'text': 'Thanks', 'timeout_s': 9.0},
      {'kind': 'scroll', 'to': 'bottom'},
      _capture,
      _fill('#name', 'again'),
      _send,
      {'kind': 'wait', 'seconds': 1.0},
      {'kind': 'capture', 'name': 'after'},
    ];
    final edit = _edit(flow);
    expect(_merged(edit), flow);
    expect(edit.fieldAt, {2: '#email', 3: '#name', 4: '#large'});
    expect(edit.waitAt, 6);
    expect(edit.kept, [1, 5, 9, 10, 11, 12, 13, 14]);
    expect(edit.blank('#name'), isTrue);
    expect(edit.keepsClick({}), isTrue);
    expect(edit.keepsClick({12}), isFalse);
  });

  test('a changed value stays where it is and keeps what the builder has no control for', () {
    final edit = _edit([
      _visit,
      _fill('#email', 'a@b.co', unique: true),
      _fill('#name', 'Ada'),
      _send,
      {'kind': 'expect', 'check': 'text_visible', 'text': 'Thanks', 'timeout_s': 9.0},
      _capture,
    ]);
    expect(
      _merged(edit, fields: {
        '#email': _fill('#email', 'grace@b.co'),
      }, checks: [
        (at: 4, step: {'kind': 'expect', 'check': 'text_visible', 'text': 'Sent'}),
      ]),
      [
        _visit,
        _fill('#email', 'grace@b.co'),
        _send,
        {'kind': 'expect', 'check': 'text_visible', 'text': 'Sent', 'timeout_s': 9.0},
        _capture,
      ],
      reason: 'the name was cleared, and "New each run" turned off',
    );
    expect(
      _merged(edit, checks: [(at: 4, step: {'kind': 'expect', 'check': 'url', 'value': '/thanks'})])[4],
      {'kind': 'expect', 'check': 'url', 'value': '/thanks'},
      reason: 'another kind of check shares nothing with the one it replaces',
    );
  });

  test('new steps go where a new test has them, before the captures', () {
    final edit = _edit([_visit, _fill('#email', 'a@b.co'), _capture]);
    final topic = {'kind': 'interact', 'selector': '#topic', 'action': 'select_option', 'value': 'a'};
    expect(
      _merged(edit, fields: {
        '#name': _fill('#name', 'Ada'),
        '#email': _fill('#email', 'a@b.co'),
        '#topic': topic,
      }, clicks: ['#send', '#more'], wait: 5, checks: [
        (at: null, step: {'kind': 'expect', 'check': 'no_console_errors'}),
      ]),
      [
        _visit,
        _fill('#name', 'Ada'),
        _fill('#email', 'a@b.co'),
        topic,
        {'kind': 'wait', 'seconds': 5},
        _send,
        {'kind': 'interact', 'selector': '#more', 'action': 'click'},
        {'kind': 'expect', 'check': 'no_console_errors'},
        _capture,
      ],
    );
    expect(_merged(_edit([_visit, _capture]), fields: {'#name': _fill('#name', 'Ada')}),
        [_visit, _fill('#name', 'Ada'), _capture]);
  });

  test('a wait can change or go, and a removed step is gone', () {
    final edit = _edit([_visit, _fill('#name', 'Ada'), {'kind': 'wait', 'seconds': 5.0}, _send, {'kind': 'scroll', 'to': 'bottom'}, _capture]);
    expect(_merged(edit, wait: 8)[2], {'kind': 'wait', 'seconds': 8});
    expect(_merged(edit, keepWait: false, removed: {4}), [_visit, _fill('#name', 'Ada'), _send, _capture]);
  });

  test('a second expected outcome is kept, since the builder shows one', () {
    final edit = _edit([
      _visit,
      _fill('#name', 'Ada', expect: 'accepted'),
      _send,
      _fill('#email', 'nope', expect: 'rejected'),
      {'kind': 'interact', 'selector': '#send2', 'action': 'click'},
      _capture,
    ]);
    expect(edit.fieldAt, {1: '#name'});
    expect(edit.kept, [3, 5]);
  });
}

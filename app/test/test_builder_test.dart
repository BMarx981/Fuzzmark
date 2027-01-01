import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/test_builder_screen.dart';
import 'package:fuzzmark_app/state/drafts.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';
import 'package:fuzzmark_app/theme/fuzzmark_tokens.dart';

import 'frame_helpers.dart';

const _projectPath = '/work/site/project.json';
const _pageUrl = 'https://site.test/contact';

final _projectJson = {
  'path': _projectPath,
  'name': 'site',
  'base_url': 'https://site.test/',
};

Map<String, dynamic> _field(String selector, String name,
        {bool required = false, String? type}) =>
    {
      'selector': selector,
      'kind': 'input',
      'type': type ?? (name == 'email' ? 'email' : 'text'),
      'name': name,
      'label': name,
      'validation': {'required': required},
    };

final _jobResults = <String, Map<String, dynamic>>{
  'extract': {
    'fields': [
      _field('#email', 'email'),
      _field('#name', 'name', required: true),
      _field('#news', 'news', type: 'checkbox'),
      _field('#plan', 'plan', type: 'radio'),
      _field('#cv', 'cv', type: 'file'),
    ],
  },
  'suggest': {
    'suggestions': {
      '#email': [
        {'category': 'format-invalid', 'value': 'not-an-email', 'label': 'no at sign', 'expect': 'rejected'},
        {'category': 'format-valid', 'value': 'ada@example.com', 'label': 'plain', 'expect': 'accepted'},
      ],
      '#name': [
        {'category': 'empty', 'value': '', 'label': 'blank', 'expect': 'rejected'},
        {'category': 'i18n', 'value': 'Zoë', 'label': 'diaeresis'},
        {'category': 'security', 'value': "<script data-fzm=\"{fzm}\">__fzm('{fzm}')</script>", 'label': 'script tag'},
      ],
    },
  },
};

final _starterDraft = {
  'form': '#contact',
  'name': 'contact-form',
  'capture': 'contact-form-after-submit',
  'test': {
    'name': 'contact-form',
    'flow': [
      {'kind': 'visit', 'url': _pageUrl},
      {'kind': 'fill', 'selector': '#email', 'value': 'ada@example.com'},
      {'kind': 'fill', 'selector': '#name', 'value': 'Ada Lovelace'},
      {'kind': 'interact', 'selector': '#plan', 'action': 'check'},
      {'kind': 'interact', 'selector': '#send', 'action': 'click'},
      {'kind': 'capture', 'name': 'contact-form-after-submit'},
    ],
    'variants': [
      {'id': 'email-no-at-sign', 'fill': {'#email': {'value': 'not-an-email', 'expect': 'rejected'}}},
      {'id': 'name-blank', 'fill': {'#name': {'value': '', 'expect': 'rejected'}}},
    ],
  },
  'submit': {'selector': '#send', 'label': 'Send'},
  'submits': 3,
  'fields': [],
  'left_out': {'needs_novalidate': 1},
};

const _message = {
  'selector': '#message',
  'kind': 'textarea',
  'type': null,
  'name': 'message',
  'label': 'message',
  'validation': {'required': true},
};

/// The starter draft with a textarea whose control value is new each run.
Map<String, dynamic> _withMessage(Map<String, dynamic> draft) {
  final test = draft['test'] as Map<String, dynamic>;
  final flow = [...(test['flow'] as List)];
  flow.insert(3, {'kind': 'fill', 'selector': '#message', 'value': 'Testing this form with Fuzzmark.', 'unique': true});
  return {...draft, 'test': {...test, 'flow': flow}};
}

/// Answers the builder's calls and keeps the saved test.
class _Engine {
  _Engine({this.message = false});

  /// Whether the page has a textarea as well.
  final bool message;

  Map<String, dynamic>? saved;
  String? saveRefusal;
  final ran = <String>[];
  var closed = false;

  /// The bodies of each starter test request.
  final starterRequests = <Map<String, dynamic>>[];

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, body) async {
          final text = await body.bytesToString();
          final payload = text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
          final path = request.url.path;
          if (path.endsWith('/events')) {
            final kind = path.split('/')[3];
            final result = kind == 'extract' && message
                ? {'fields': [...(_jobResults['extract']!['fields'] as List), _message]}
                : _jobResults[kind];
            final event = {'event': 'finished', 'result': result};
            return http.StreamedResponse(
                Stream.value(utf8.encode('data: ${jsonEncode(event)}\n\n')), 200,
                headers: {'content-type': 'text/event-stream'});
          }
          final Object reply;
          if (path == '/api/starter-test' && payload['form'] == '#gone') {
            starterRequests.add(payload);
            return http.StreamedResponse(
                Stream.value(utf8.encode('{"error": "no form \'#gone\' on this page"}')), 400,
                headers: {'content-type': 'application/json; charset=utf-8'});
          }
          if (path == '/api/starter-test') {
            starterRequests.add(payload);
            reply = payload.containsKey('form')
                ? (message ? _withMessage(_starterDraft) : _starterDraft)
                : {
                    'forms': [
                      {'form': '#search', 'fields': ['Search'], 'field_count': 1, 'submit': 'Search'},
                      {'form': '#contact', 'fields': ['email', 'name', 'plan'], 'field_count': 3, 'submit': 'Send'},
                    ],
                  };
          } else if (path == '/api/projects/pages') {
            reply = {
              'pages': [
                {
                  'url': _pageUrl,
                  'depth': 0,
                  'title': 'Contact',
                  'ctas': [
                    {'selector': '#send', 'kind': 'button', 'label': 'Send'},
                  ],
                },
              ],
            };
          } else if (path.startsWith('/api/jobs/')) {
            final kind = path.split('/').last;
            reply = {'job_id': kind, 'kind': kind};
          } else if (path == '/api/projects/tests/save' && saveRefusal != null) {
            return http.StreamedResponse(
                Stream.value(utf8.encode(jsonEncode({'error': saveRefusal}))), 409);
          } else if (path == '/api/projects/tests/save') {
            saved = payload['test'] as Map<String, dynamic>;
            reply = {..._projectJson, 'test': 'tests/${saved!['name']}.json'};
          } else {
            reply = {'error': 'no route $path'};
          }
          return http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(reply))), 200);
        }),
      );
}

Future<_Engine> _open(
  WidgetTester tester, {
  bool canRun = true,
  bool fromForm = false,
  String? startForm,
  bool message = false,
  Draft? draft,
  List<String> tests = const [],
}) async {
  tester.view.physicalSize = const Size(1600, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final engine = _Engine(message: message);
  await tester.pumpWidget(ProviderScope(
    overrides: [apiProvider.overrideWithValue(engine.api())],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => TestBuilderScreen(
                  project: FuzzmarkProject.fromJson({..._projectJson, 'tests': tests}),
                  initialPageUrl: fromForm ? _pageUrl : null,
                  startFromForm: fromForm,
                  startForm: startForm,
                  draft: draft,
                  onClose: () {
                    engine.closed = true;
                    Navigator.of(context).pop();
                  },
                  onProjectUpdated: (_) {},
                  onRunTest: canRun ? engine.ran.add : null,
                ),
              )),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  if (fromForm || draft != null) {
    await _pumpFor(tester);
  } else {
    await tester.pumpAndSettle();
    await tester.tap(find.text('Contact'));
  }
  for (var i = 0;
      i < 20 && find.text('Send').evaluate().isEmpty && find.text('Which form?').evaluate().isEmpty;
      i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
  return engine;
}

Finder _value(String selector) => find.byKey(ValueKey('value-$selector'));

/// Leaves the builder the way the sidebar or the breadcrumb does.
Future<void> _leave(WidgetTester tester) async {
  Navigator.of(tester.element(find.byType(TestBuilderScreen))).pop();
  await tester.pumpAndSettle();
}

List<Draft> _draftsLeft(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.text('open'))).read(draftsProvider).of(_projectPath);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pump();
}

/// Lets the fake engine answer while a spinner keeps the screen from settling.
Future<void> _pumpFor(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _save(WidgetTester tester,
    {bool novalidate = false, String? name, String? capture}) async {
  if (novalidate) {
    await tester.tap(find.text('Bypass browser validation'));
    await tester.pump();
  }
  await tester.tap(find.text('Save test'));
  await tester.pumpAndSettle();
  if (capture != null) {
    await tester.enterText(find.widgetWithText(TextFormField, 'Capture name'), capture);
  }
  if (name != null) {
    await tester.enterText(find.widgetWithText(TextFormField, 'Test name'), name);
  }
  await tester.tap(find.widgetWithText(FilledButton, 'Save'));
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pumpAndSettle();
}

Finder _card(String selector) =>
    find.ancestor(of: find.text(selector), matching: find.byType(Column)).first;

Finder _input(String selector) =>
    find.descendant(of: _card(selector), matching: find.byType(TextField)).first;

String _text(WidgetTester tester, String selector) =>
    tester.widget<TextField>(_input(selector)).controller!.text;

Finder _variantInput(String id) => find.descendant(
    of: find.byKey(ValueKey('variant-$id')), matching: find.byType(TextField));

Future<void> _type(WidgetTester tester, String selector, String value) async {
  await tester.enterText(_input(selector), value);
  await tester.pump();
}

Future<void> _expect(WidgetTester tester, String selector, String outcome) async {
  await tester.tap(
      find.descendant(of: _card(selector), matching: find.byType(DropdownButton<String?>)));
  await tester.pumpAndSettle();
  await tester.tap(find.text(outcome).last);
  await tester.pumpAndSettle();
}

String _captureName(Map<String, dynamic> test) =>
    (test['flow'] as List).cast<Map<String, dynamic>>().last['name'] as String;

Map<String, dynamic> _step(Map<String, dynamic> test, String selector) =>
    (test['flow'] as List).cast<Map<String, dynamic>>().firstWhere((s) => s['selector'] == selector);

void main() {
  testWidgets('leaving asks nothing and keeps the test, which opens again as it was', (tester) async {
    await _open(tester);
    await tester.enterText(_value('#email'), 'ada@example.com');
    await _tap(tester, find.byKey(const ValueKey('chip-#name-blank')));
    await _tap(tester, find.text('Send'));
    await _tap(tester, find.text('Bypass browser validation'));
    await _leave(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    final draft = _draftsLeft(tester).single;
    expect(draft.page, _pageUrl);

    final engine = await _open(tester, draft: draft);
    expect(find.text('Picked up where you left off.'), findsOneWidget);
    expect(_text(tester, '#email'), 'ada@example.com');
    expect(find.byKey(const ValueKey('variant-name-blank')), findsOneWidget);
    await _save(tester);
    await _pumpFor(tester);
    expect(engine.saved!['novalidate'], isTrue);
    expect((engine.saved!['variants'] as List), hasLength(1));
    expect((engine.saved!['flow'] as List).map((s) => (s as Map)['selector']), contains('#send'));
    await tester.tap(find.text('Back to project'));
    await tester.pumpAndSettle();
    expect(_draftsLeft(tester), isEmpty, reason: 'a saved test is no draft');
  });

  testWidgets('picking the page again brings its work back; start over clears it, and undo returns it',
      (tester) async {
    await _open(tester);
    await tester.enterText(_value('#name'), 'Ada');
    await tester.pump();
    expect(find.text('Draft'), findsOneWidget);
    await _tap(tester, find.text('Contact'));
    await _pumpFor(tester);
    expect(_text(tester, '#name'), 'Ada');

    await _tap(tester, find.byKey(const Key('start-over')));
    expect(_text(tester, '#name'), '');
    expect(find.byKey(const Key('resumed-note')), findsNothing);
    expect(find.text('Draft'), findsNothing);
    await _tap(tester, find.byKey(const Key('undo')));
    expect(_text(tester, '#name'), 'Ada');
    expect(find.text('Draft'), findsOneWidget);
  });

  testWidgets('a starter test left as drafted is no draft; a changed one keeps its form', (tester) async {
    await _open(tester, fromForm: true, startForm: '#contact');
    await _pumpFor(tester);
    await _leave(tester);
    expect(_draftsLeft(tester), isEmpty);

    await _open(tester, fromForm: true, startForm: '#contact');
    await _pumpFor(tester);
    await tester.enterText(_value('#name'), 'Grace');
    await _leave(tester);
    expect(_draftsLeft(tester).single.form, '#contact');

    await tester.tap(find.text('open'));
    await _pumpFor(tester);
    expect(_text(tester, '#name'), 'Grace', reason: 'opened the same way, it carries on');
    await _tap(tester, find.byKey(const Key('start-over')));
    expect(_text(tester, '#name'), 'Ada Lovelace', reason: 'the draft the form gives');
    expect(find.byKey(const Key('starter-note')), findsOneWidget);
  });

  testWidgets('undo brings back removed variants, and takes a run of typing as one change', (tester) async {
    await _open(tester);
    await tester.enterText(_value('#email'), 'a');
    await tester.enterText(_value('#email'), 'ad');
    await tester.enterText(_value('#email'), 'ada');
    await tester.enterText(_value('#name'), 'Ada');
    await _tap(tester, find.byKey(const ValueKey('chip-#name-blank')));
    await _tap(tester, find.byKey(const ValueKey('chip-#email-no at sign')));
    expect(find.text('VARIANTS (2)'), findsOneWidget);

    await _tap(tester, find.byKey(const Key('remove-variants')));
    expect(find.text('VARIANTS (2)'), findsNothing);
    await _tap(tester, find.byKey(const Key('undo')));
    expect(find.text('VARIANTS (2)'), findsOneWidget);
    await _tap(tester, find.byTooltip('Remove variant').first);
    expect(find.text('VARIANTS (1)'), findsOneWidget);

    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    Future<void> keys({bool redo = false}) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      if (redo) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      if (redo) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
    }

    await keys();
    expect(find.text('VARIANTS (2)'), findsOneWidget);
    await keys(redo: true);
    expect(find.text('VARIANTS (1)'), findsOneWidget);
    for (var i = 0; i < 4; i++) {
      await keys();
    }
    expect(_text(tester, '#name'), '');
    expect(_text(tester, '#email'), 'ada');
    await keys();
    expect(_text(tester, '#email'), '');
  });

  testWidgets('the expected outcome goes on one field at a time', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#email', 'not-an-email');
    await _expect(tester, '#email', 'rejected');
    await _type(tester, '#name', '');
    await _expect(tester, '#name', 'rejected');
    expect(find.textContaining('moved to this field'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send'));
    await tester.tap(find.text('Add check'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextField, 'Text that should be visible'), 'Thanks');
    await tester.pump();
    await _save(tester, novalidate: true);

    final test = engine.saved!;
    expect(test['novalidate'], isTrue);
    expect(test.containsKey('variants'), isFalse);
    expect(_step(test, '#email'), {'kind': 'fill', 'selector': '#email', 'value': 'not-an-email'});
    expect(_step(test, '#name'),
        {'kind': 'fill', 'selector': '#name', 'value': '', 'expect': 'rejected'});
    final kinds = (test['flow'] as List).map((s) => (s as Map)['kind']).toList();
    expect(kinds, ['visit', 'fill', 'fill', 'interact', 'expect', 'capture']);
    expect((test['flow'] as List)[4], {'kind': 'expect', 'check': 'text_visible', 'text': 'Thanks'});
  });

  testWidgets('the builder names things in words and shows values in the code font', (tester) async {
    await _open(tester);
    expect(find.text('New test'), findsOneWidget);
    expect(find.text('BUTTONS AND LINKS'), findsOneWidget);
    expect(find.text('CTAS'), findsNothing);
    expect(find.text('d0'), findsNothing);
    expect(find.byTooltip(RegExp(r'^\d+ buttons and links$')), findsWidgets,
        reason: 'this scan did not count form fields');
    expect(find.text('email field'), findsOneWidget);
    expect(find.text('text field'), findsWidgets);
    expect(find.text('input/email'), findsNothing);

    final value = tester.widget<TextField>(find.byKey(const ValueKey('value-#email')));
    expect(value.style!.fontFamily, FuzzFonts.mono);
    expect(value.style!.fontSize, 13);

    await tester.tap(find.text('Add check'));
    await tester.pump();
    expect(find.text('Text is visible'), findsOneWidget);
    expect(find.text('text_visible'), findsNothing);
  });

  testWidgets('typing a different value clears the expectation', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#email', 'not-an-email');
    await _expect(tester, '#email', 'rejected');
    await _type(tester, '#email', 'other@example.com');
    expect(find.byKey(const ValueKey('expect-cleared-#email')), findsOneWidget);
    await tester.tap(find.text('Send'));
    await _save(tester);
    expect(_step(engine.saved!, '#email').containsKey('expect'), isFalse);
    expect(engine.saved!.containsKey('novalidate'), isFalse);
  });

  testWidgets('an expectation without a click is not saved', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#email', 'not-an-email');
    await _expect(tester, '#email', 'rejected');
    await tester.tap(find.text('Save test'));
    await tester.pump();
    expect(find.textContaining('judged after a submit'), findsOneWidget);
    expect(engine.saved, isNull);
  });

  testWidgets('a chip adds a variant and the field stays the control', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#email', 'ada@example.org');
    await _type(tester, '#name', 'Ada');
    await tester.tap(find.text('no at sign'));
    await tester.pump();
    expect(find.text('VARIANTS (1)'), findsOneWidget);
    expect(find.text('email-no-at-sign'), findsOneWidget);
    expect(_text(tester, '#email'), 'ada@example.org');
    expect(find.text('Expected outcome'), findsNothing);
    await tester.tap(find.text('Send'));
    await _save(tester);

    final test = engine.saved!;
    expect(_step(test, '#email'), {'kind': 'fill', 'selector': '#email', 'value': 'ada@example.org'});
    expect(test['variants'], [
      {'id': 'email-no-at-sign', 'fill': {'#email': {'value': 'not-an-email', 'expect': 'rejected'}}},
    ]);
  });

  testWidgets('a security chip shows its payload and explains the token', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#email', 'ada@example.org');
    await _type(tester, '#name', 'Ada');
    final chip = tester.widget<ActionChip>(find.widgetWithText(ActionChip, 'script tag'));
    expect(chip.tooltip, contains("<script data-fzm=\"{fzm}\">__fzm('{fzm}')</script>"));
    expect(chip.tooltip, contains('becomes a token naming this test, variant, and field'));
    final plain = tester.widget<ActionChip>(find.widgetWithText(ActionChip, 'diaeresis'));
    expect(plain.tooltip, isNot(contains('token')));

    await tester.tap(find.text('script tag'));
    await tester.pump();
    expect(find.byKey(const ValueKey('token-note-name-script-tag')), findsOneWidget);
    expect(find.text('{fzm} becomes a token when the test runs'), findsOneWidget);
    await tester.tap(find.text('Send'));
    await _save(tester);
    expect(engine.saved!['variants'], [
      {'id': 'name-script-tag', 'fill': {'#name': {'value': "<script data-fzm=\"{fzm}\">__fzm('{fzm}')</script>"}}},
    ]);
  });

  testWidgets('an empty field takes an accepted chip as its control value', (tester) async {
    final engine = await _open(tester);
    await tester.tap(find.text('plain'));
    await tester.pump();
    expect(_text(tester, '#email'), 'ada@example.com');
    await tester.tap(find.text('blank'));
    await tester.pump();
    expect(_text(tester, '#name'), '');
    await tester.tap(find.text('Send'));
    await _save(tester);

    final test = engine.saved!;
    expect(_step(test, '#email')['value'], 'ada@example.com');
    // A rejected chip leaves its field empty, but the flow still fills it.
    expect(_step(test, '#name'), {'kind': 'fill', 'selector': '#name', 'value': ''});
    expect((test['variants'] as List).map((v) => (v as Map)['id']),
        ['email-plain', 'name-blank']);
  });

  testWidgets('Add all with an expectation adds each once', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#name', 'Ada');
    final addAll = find.descendant(
        of: _card('#email'), matching: find.text('Add all with an expectation'));
    await tester.tap(addAll);
    await tester.pump();
    expect(find.byKey(const ValueKey('is-variant-#email-no at sign')), findsOneWidget);
    expect(find.byKey(const ValueKey('is-variant-#name-blank')), findsNothing);
    await tester.tap(addAll);
    await tester.pump();
    expect(find.text('VARIANTS (2)'), findsOneWidget);
    expect(find.descendant(of: _card('#name'), matching: find.text('Add all with an expectation')),
        findsOneWidget);
    await tester.tap(find.text('no at sign'));
    await tester.pump();
    expect(find.text('VARIANTS (1)'), findsOneWidget, reason: 'pressing a variant\'s chip takes it out');
    expect(find.byKey(const ValueKey('is-variant-#email-no at sign')), findsNothing);
    await tester.tap(addAll);
    await tester.pump();
    await tester.tap(find.text('Send'));
    await _save(tester);
    expect((engine.saved!['variants'] as List).map((v) => (v as Map)['id']),
        ['email-plain', 'email-no-at-sign']);
  });

  testWidgets('a chip says its value, and one that is a variant how to take it out', (tester) async {
    await _open(tester);
    String tip(String selector, String label) =>
        tester.widget<ActionChip>(find.byKey(ValueKey('chip-$selector-$label'))).tooltip!;
    expect(tip('#email', 'no at sign').split('\n'), contains('not-an-email'));
    expect(tip('#name', 'blank').split('\n'), contains('(empty)'));
    await _tap(tester, find.text('no at sign'));
    expect(tip('#email', 'no at sign'), contains('A variant already: email-no-at-sign.'));
    await tester.enterText(_variantInput('email-no-at-sign'), 'other');
    await tester.pump();
    expect(find.byKey(const ValueKey('is-variant-#email-no at sign')), findsNothing,
        reason: 'the variant tries another value now');
    expect(find.byKey(const ValueKey('cleared-email-no-at-sign')), findsOneWidget);
  });

  test('a value reads as it would be typed', () {
    expect(shownValue(''), '(empty)');
    expect(shownValue(' '), '1 space');
    expect(shownValue('   '), '3 spaces');
    expect(shownValue(' \n'), 'only spaces and line breaks');
    expect(shownValue(' a '), ' a ');
    expect(shownValue('x' * 300), '${'x' * 200}… (300 characters)');
  });

  testWidgets('a problem shows over the buttons as it arises, and goes once put right', (tester) async {
    final engine = await _open(tester);
    expect(find.byKey(const Key('problems')), findsNothing);
    await _type(tester, '#email', 'ada@example.org');
    await _tap(tester, find.text('no at sign'));
    expect(find.descendant(of: find.byKey(const Key('problems')), matching: find.textContaining('judged after a submit')),
        findsOneWidget);
    await _tap(tester, find.text('Add check'));
    expect(find.text('and 1 more'), findsOneWidget);
    await _tap(tester, find.text('Send'));
    expect(find.text('Fill in the empty check, or remove it'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('wait-after-filling')), '-1');
    await tester.pump();
    expect(find.text('Enter a wait above 0, or leave it empty'), findsOneWidget);
    await tester.tap(find.text('Save test'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    await tester.enterText(find.byKey(const Key('wait-after-filling')), '2.5');
    await tester.enterText(find.widgetWithText(TextField, 'Text that should be visible'), 'Thanks');
    await tester.pump();
    expect(find.byKey(const Key('problems')), findsNothing);
    await _save(tester);
    expect(engine.saved!['flow'], contains(equals({'kind': 'wait', 'seconds': 2.5})));
  });

  testWidgets('Show goes to the problem, wherever it is in a long page', (tester) async {
    await _open(tester);
    await _type(tester, '#email', 'ada@example.org');
    await _tap(tester, find.text('Send'));
    await _tap(tester, find.text('no at sign'));
    await _tap(tester, find.text('Add check'));
    tester.view.physicalSize = const Size(1600, 560);
    await tester.pumpAndSettle();
    final empty = find.widgetWithText(TextField, 'Text that should be visible');
    tester
        .state<ScrollableState>(
            find.descendant(of: find.byType(ListView).last, matching: find.byType(Scrollable)).first)
        .position
        .jumpTo(0);
    await tester.pumpAndSettle();
    expect(empty.hitTestable(), findsNothing);
    await tester.tap(find.byKey(const Key('show-problem')));
    await tester.pumpAndSettle();
    expect(empty.hitTestable(), findsOneWidget);
  });

  testWidgets('an added check comes into view, above the bar that asks to fill it in',
      (tester) async {
    await _open(tester);
    await _tap(tester, find.text('Send'));
    tester.view.physicalSize = const Size(1600, 560);
    await tester.pumpAndSettle();
    final list = find.descendant(of: find.byType(ListView).last, matching: find.byType(Scrollable));
    await tester.scrollUntilVisible(find.text('Add check'), 100, scrollable: list.first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add check'));
    await tester.pumpAndSettle();
    final empty = find.widgetWithText(TextField, 'Text that should be visible').hitTestable();
    expect(empty, findsOneWidget);
    expect(tester.getBottomLeft(empty).dy,
        lessThan(tester.getTopLeft(find.byKey(const Key('problems'))).dy));
  });

  testWidgets('switched-off buttons say why', (tester) async {
    await _open(tester);
    String why() => tester
        .widget<Tooltip>(find
            .ancestor(of: find.byKey(const Key('save-test')), matching: find.byType(Tooltip))
            .first)
        .message!;
    expect(why(), 'Fill a field, or tick a button or link, first.');
    await _type(tester, '#name', 'Ada');
    expect(why(), '⌘S');
  });

  testWidgets('⌘S and ⌘R save, or say why not, and Enter saves the dialog', (tester) async {
    await _open(tester);
    await pressCommand(tester, LogicalKeyboardKey.keyS);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Fill a field, or tick a button or link, first.'), findsOneWidget);
    await _type(tester, '#name', 'Ada');
    await pressCommand(tester, LogicalKeyboardKey.keyR);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, 'Save and run'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await pressCommand(tester, LogicalKeyboardKey.keyS);
    await tester.pumpAndSettle();
    expect(find.text('Save test'), findsNWidgets(2));
    await pressCommand(tester, LogicalKeyboardKey.keyS);
    await tester.pumpAndSettle();
    expect(find.text('Save test'), findsNWidgets(2), reason: 'the keys wait while a dialog is open');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(SavedTestDialog), findsOneWidget);
  });

  testWidgets('a required field left empty beside its variants says the control needs a value',
      (tester) async {
    await _open(tester);
    await _tap(tester, find.text('blank'));
    expect(find.byKey(const ValueKey('control-empty-#name')), findsOneWidget);
    await _type(tester, '#name', 'Ada');
    expect(find.byKey(const ValueKey('control-empty-#name')), findsNothing);
  });

  testWidgets('an expected outcome waits while there are variants, and is back after them', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#email', 'not-an-email');
    await _expect(tester, '#email', 'rejected');
    await _tap(tester, find.text('blank'));
    expect(find.byKey(const Key('expect-waits')), findsOneWidget);
    await _tap(tester, find.byTooltip('Remove variant'));
    await _tap(tester, find.text('Send'));
    await _save(tester);
    expect(_step(engine.saved!, '#email')['expect'], 'rejected');
  });

  testWidgets('a variant keeps its expectation only for its own value', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#email', 'ada@example.org');
    await tester.tap(find.text('no at sign'));
    await tester.pump();
    await tester.enterText(_variantInput('email-no-at-sign'), 'ada@@example.org');
    await tester.pump();
    // The chip's value is no longer a variant, so it can be added again.
    await tester.tap(find.text('no at sign'));
    await tester.pump();
    await tester.tap(find.text('Send'));
    await _save(tester);
    expect(engine.saved!['variants'], [
      {'id': 'email-no-at-sign', 'fill': {'#email': {'value': 'ada@@example.org'}}},
      {'id': 'email-no-at-sign-2', 'fill': {'#email': {'value': 'not-an-email', 'expect': 'rejected'}}},
    ]);
  });

  testWidgets('removing the last variant brings back the expected outcome', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#email', 'ada@example.org');
    await tester.tap(find.text('no at sign'));
    await tester.pump();
    await tester.tap(find.byTooltip('Remove variant'));
    await tester.pump();
    expect(find.text('VARIANTS (1)'), findsNothing);
    expect(find.text('Expected outcome'), findsNWidgets(2));
    await tester.tap(find.text('Send'));
    await _save(tester);
    expect(engine.saved!.containsKey('variants'), isFalse);
  });

  testWidgets('a test with variants needs a click', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#email', 'ada@example.org');
    await tester.tap(find.text('no at sign'));
    await tester.pump();
    await tester.tap(find.text('Save test'));
    await tester.pump();
    expect(find.textContaining('Variants are judged after a submit'), findsOneWidget);
    expect(engine.saved, isNull);
  });

  testWidgets('checkboxes and radios are checked, not filled, in field order', (tester) async {
    final engine = await _open(tester);
    expect(find.byType(TextField), findsNWidgets(3), reason: 'two fields and the wait');
    expect(find.text("Tests don't set file inputs."), findsOneWidget);
    expect(find.text('uncheck'), findsOneWidget);

    await tester.tap(find.text('select'));
    await tester.tap(find.text('check'));
    await tester.pump();
    expect(find.textContaining('2 of 5 fields'), findsOneWidget);
    await tester.tap(find.text('uncheck'));
    await tester.pump();
    await _save(tester);

    final flow = (engine.saved!['flow'] as List).cast<Map<String, dynamic>>();
    expect(flow.where((s) => s['kind'] != 'capture').toList(), [
      {'kind': 'visit', 'url': _pageUrl},
      {'kind': 'interact', 'selector': '#news', 'action': 'uncheck'},
      {'kind': 'interact', 'selector': '#plan', 'action': 'check'},
    ]);
  });
  testWidgets('the capture is named after the test', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#name', 'Ada');
    await tester.tap(find.text('Send'));
    await _save(tester);
    expect(_captureName(engine.saved!), 'contact-smoke');
  });

  testWidgets('the capture name follows the test name', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#name', 'Ada');
    await tester.tap(find.text('Send'));
    await _save(tester, name: 'Contact email check');
    expect(engine.saved!['name'], 'Contact email check');
    expect(_captureName(engine.saved!), 'Contact-email-check');
  });

  testWidgets('an edited capture name stays when the test name changes', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#name', 'Ada');
    await tester.tap(find.text('Send'));
    await _save(tester, capture: 'thanks', name: 'Contact again');
    expect(_captureName(engine.saved!), 'thanks');
  });

  testWidgets('a name another test has is caught in the save dialog, which offers a free one',
      (tester) async {
    final engine = await _open(tester, tests: ['tests/contact-smoke.json', 'tests/Mine.json']);
    await _type(tester, '#name', 'Ada');
    await tester.tap(find.text('Save test'));
    await tester.pumpAndSettle();
    final name = find.widgetWithText(TextFormField, 'Test name');
    expect(find.descendant(of: name, matching: find.text('contact-smoke-2')), findsOneWidget);
    await tester.enterText(name, 'mine');
    await tester.pump();
    expect(find.text('The project already has a test with this name.'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(engine.saved, isNull);
    await tester.enterText(name, 'mine too');
    await tester.pump();
    expect(find.text('The project already has a test with this name.'), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(engine.saved!['name'], 'mine too');
  });

  testWidgets('a file the project doesn\'t list is caught when the engine refuses it', (tester) async {
    final engine = await _open(tester)
      ..saveRefusal = 'refusing to overwrite existing file: /tmp/site/tests/contact-smoke.json';
    await _type(tester, '#name', 'Ada');
    await _save(tester);
    expect(engine.saved, isNull);
    expect(find.text('The project already has a test with this name.'), findsOneWidget);
    engine.saveRefusal = null;
    await tester.enterText(find.widgetWithText(TextFormField, 'Test name'), 'other');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(engine.saved!['name'], 'other');
  });

  testWidgets('a capture name another test uses is said beside it, and the dialog stays', (tester) async {
    final engine = await _open(tester)
      ..saveRefusal = "test 'contact-smoke' would share baselines with another test";
    await _type(tester, '#name', 'Ada');
    await tester.tap(find.text('Send'));
    await _save(tester);
    expect(engine.saved, isNull);
    expect(find.text('Another test in the project has a capture with this name.'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets('Test this form asks which form, then opens its starter test as a draft',
      (tester) async {
    final engine = await _open(tester, fromForm: true);
    await _pumpFor(tester);
    expect(find.text('Which form?'), findsOneWidget);
    expect(engine.starterRequests, [
      {'path': _projectPath, 'url': _pageUrl},
    ]);
    await tester.tap(find.text('The form sent with "Send"'));
    await _pumpFor(tester);
    await tester.pumpAndSettle();
    expect(engine.starterRequests.last, {'path': _projectPath, 'url': _pageUrl, 'form': '#contact'});
    expect(find.text('New test: contact-form'), findsOneWidget);
    expect(find.byKey(const Key('starter-note')), findsOneWidget);
    expect(find.textContaining('every run really submits the form'), findsOneWidget);
    expect(find.textContaining('1 more need "Bypass browser validation"'), findsOneWidget);
    expect(_text(tester, '#name'), 'Ada Lovelace');
    expect(_text(tester, '#email'), 'ada@example.com');
    expect(find.text('VARIANTS (2)'), findsOneWidget);
    expect(find.byKey(const ValueKey('variant-email-no-at-sign')), findsOneWidget);
    expect(find.text('Save and run: 3 submits'), findsOneWidget);
    expect(engine.saved, isNull, reason: 'a draft saves nothing on its own');

    await tester.tap(find.byKey(const Key('save-and-run')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextFormField, 'contact-form'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'contact-form-after-submit'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Save and run'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(engine.saved, {
      'name': 'contact-form',
      'flow': [
        {'kind': 'visit', 'url': _pageUrl},
        {'kind': 'fill', 'selector': '#email', 'value': 'ada@example.com'},
        {'kind': 'fill', 'selector': '#name', 'value': 'Ada Lovelace'},
        {'kind': 'interact', 'selector': '#plan', 'action': 'check'},
        {'kind': 'interact', 'selector': '#send', 'action': 'click'},
        {'kind': 'capture', 'name': 'contact-form-after-submit'},
      ],
      'variants': [
        {'id': 'email-no-at-sign', 'fill': {'#email': {'value': 'not-an-email', 'expect': 'rejected'}}},
        {'id': 'name-blank', 'fill': {'#name': {'value': '', 'expect': 'rejected'}}},
      ],
    });
    expect(engine.closed, isTrue);
    expect(engine.ran, ['tests/contact-form.json']);
  });

  testWidgets('New each run is on where the starter set it and is saved with the fill',
      (tester) async {
    final engine = await _open(tester, fromForm: true, startForm: '#contact', message: true);
    await _pumpFor(tester);
    await tester.pumpAndSettle();
    expect(_text(tester, '#message'), 'Testing this form with Fuzzmark.');
    Checkbox box(String selector) =>
        tester.widget<Checkbox>(find.byKey(ValueKey('unique-$selector')));
    expect(box('#message').value, isTrue);
    expect(box('#name').value, isFalse);
    expect(find.byKey(const ValueKey('unique-#email')), findsNothing,
        reason: 'a mark would make an email invalid');
    expect(find.text('New each run'), findsNWidgets(2));
    await _save(tester);
    expect(_step(engine.saved!, '#message'), {
      'kind': 'fill',
      'selector': '#message',
      'value': 'Testing this form with Fuzzmark.',
      'unique': true,
    });
    expect(_step(engine.saved!, '#name').containsKey('unique'), isFalse);
  });

  testWidgets('New each run can be turned on and off by hand', (tester) async {
    final engine = await _open(tester, message: true);
    await _type(tester, '#name', 'Ada');
    await _type(tester, '#message', 'Hello');
    await tester.tap(find.byKey(const ValueKey('unique-#name')));
    await tester.pump();
    await tester.tap(find.text('Send'));
    await tester.pump();
    await _save(tester);
    expect(_step(engine.saved!, '#name')['unique'], isTrue);
    expect(_step(engine.saved!, '#message').containsKey('unique'), isFalse,
        reason: 'off unless the starter set it');
  });

  testWidgets('a value with an expected outcome is sent as written', (tester) async {
    final engine = await _open(tester, message: true);
    await _type(tester, '#name', 'Ada');
    await tester.tap(find.byKey(const ValueKey('unique-#name')));
    await tester.pump();
    await _expect(tester, '#name', 'accepted');
    final box = tester.widget<Checkbox>(find.byKey(const ValueKey('unique-#name')));
    expect(box.value, isFalse);
    expect(box.onChanged, isNull);
    await tester.tap(find.text('Send'));
    await tester.pump();
    await _save(tester);
    expect(_step(engine.saved!, '#name'),
        {'kind': 'fill', 'selector': '#name', 'value': 'Ada', 'expect': 'accepted'});
  });

  testWidgets('a starter test for a named form does not ask which form', (tester) async {
    final engine = await _open(tester, fromForm: true, startForm: '#contact');
    await _pumpFor(tester);
    await tester.pumpAndSettle();
    expect(find.text('Which form?'), findsNothing);
    expect(engine.starterRequests, [
      {'path': _projectPath, 'url': _pageUrl, 'form': '#contact'},
    ]);
    expect(find.text('New test: contact-form'), findsOneWidget);
    expect(_text(tester, '#email'), 'ada@example.com');
  });

  testWidgets('a named form the page no longer has asks which form', (tester) async {
    final engine = await _open(tester, fromForm: true, startForm: '#gone');
    await _pumpFor(tester);
    expect(find.text('Which form?'), findsOneWidget);
    expect(engine.starterRequests, [
      {'path': _projectPath, 'url': _pageUrl, 'form': '#gone'},
      {'path': _projectPath, 'url': _pageUrl},
    ]);
  });

  testWidgets('cancelling the form choice leaves an empty builder', (tester) async {
    final engine = await _open(tester, fromForm: true);
    await _pumpFor(tester);
    await tester.tap(find.text('Cancel'));
    await _pumpFor(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('starter-note')), findsNothing);
    expect(_text(tester, '#name'), '');
    expect(engine.starterRequests, hasLength(1));
  });

  testWidgets('the run button counts a submit for the control and each variant', (tester) async {
    await _open(tester);
    expect(find.text('Save and run'), findsOneWidget, reason: 'nothing submits yet');
    await _type(tester, '#name', 'Ada');
    await tester.tap(find.text('Send'));
    await tester.pump();
    expect(find.text('Save and run: 1 submit'), findsOneWidget);
    await tester.tap(find.text('no at sign'));
    await tester.pump();
    expect(find.text('Save and run: 2 submits'), findsOneWidget);
  });

  testWidgets('after saving, Run now closes the builder and runs the saved test',
      (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#name', 'Ada');
    await tester.tap(find.text('Send'));
    await _save(tester);
    expect(find.text('Saved "contact-smoke"'), findsOneWidget);
    expect(find.text('tests/contact-smoke.json'), findsOneWidget);
    expect(engine.closed, isFalse);
    await tester.tap(find.text('Run now'));
    await tester.pumpAndSettle();
    expect(engine.closed, isTrue);
    expect(engine.ran, ['tests/contact-smoke.json']);
    expect(find.byType(TestBuilderScreen), findsNothing);
  });

  testWidgets('after saving, going back runs nothing', (tester) async {
    final engine = await _open(tester);
    await _type(tester, '#name', 'Ada');
    await tester.tap(find.text('Send'));
    await _save(tester);
    await tester.tap(find.text('Back to project'));
    await tester.pumpAndSettle();
    expect(engine.closed, isTrue);
    expect(engine.ran, isEmpty);
  });

  testWidgets('without a way to run, the saved dialog only goes back', (tester) async {
    final engine = await _open(tester, canRun: false);
    await _type(tester, '#name', 'Ada');
    await tester.tap(find.text('Send'));
    await _save(tester);
    expect(find.text('Run now'), findsNothing);
    expect(engine.saved, isNotNull);
  });

  test('capture names are filename-safe like the engine makes them', () {
    expect(captureNameFor('contact-smoke'), 'contact-smoke');
    expect(captureNameFor(' Sign up / Zoë '), 'Sign-up---Zoë');
    expect(captureNameFor('///'), 'test');
  });
}

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/test_builder_screen.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';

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
      ],
    },
  },
};

/// Answers the builder's calls and keeps the saved test.
class _Engine {
  Map<String, dynamic>? saved;
  String? saveRefusal;
  final ran = <String>[];
  var closed = false;

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, body) async {
          final text = await body.bytesToString();
          final payload = text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
          final path = request.url.path;
          if (path.endsWith('/events')) {
            final kind = path.split('/')[3];
            final event = {'event': 'finished', 'result': _jobResults[kind]};
            return http.StreamedResponse(
                Stream.value(utf8.encode('data: ${jsonEncode(event)}\n\n')), 200,
                headers: {'content-type': 'text/event-stream'});
          }
          final Object reply;
          if (path == '/api/projects/pages') {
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

Future<_Engine> _open(WidgetTester tester, {bool canRun = true}) async {
  tester.view.physicalSize = const Size(1600, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final engine = _Engine();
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
                  project: FuzzmarkProject.fromJson(_projectJson),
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
  await tester.pumpAndSettle();
  await tester.tap(find.text('Contact'));
  for (var i = 0; i < 20 && find.text('Send').evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
  return engine;
}

Future<void> _save(WidgetTester tester,
    {bool novalidate = false, String? name, String? capture}) async {
  await tester.tap(find.text('Save test'));
  await tester.pumpAndSettle();
  if (capture != null) {
    await tester.enterText(find.widgetWithText(TextFormField, 'Capture name'), capture);
  }
  if (name != null) {
    await tester.enterText(find.widgetWithText(TextFormField, 'Test name'), name);
  }
  if (novalidate) {
    await tester.tap(find.text('Bypass browser validation'));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.widgetWithText(FilledButton, 'Save'));
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pumpAndSettle();
}

String _captureName(Map<String, dynamic> test) =>
    (test['flow'] as List).cast<Map<String, dynamic>>().last['name'] as String;

Map<String, dynamic> _step(Map<String, dynamic> test, String selector) =>
    (test['flow'] as List).cast<Map<String, dynamic>>().firstWhere((s) => s['selector'] == selector);

void main() {
  testWidgets('a chip sets the expectation and it moves to the last field given one',
      (tester) async {
    final engine = await _open(tester);
    await tester.tap(find.text('no at sign'));
    await tester.pump();
    await tester.tap(find.text('blank'));
    await tester.pump();
    await tester.tap(find.text('Send'));
    await tester.tap(find.text('Add check'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextField, 'Text that should be visible'), 'Thanks');
    await tester.pump();
    await _save(tester, novalidate: true);

    final test = engine.saved!;
    expect(test['novalidate'], isTrue);
    expect(_step(test, '#email'), {'kind': 'fill', 'selector': '#email', 'value': 'not-an-email'});
    expect(_step(test, '#name'),
        {'kind': 'fill', 'selector': '#name', 'value': '', 'expect': 'rejected'});
    final kinds = (test['flow'] as List).map((s) => (s as Map)['kind']).toList();
    expect(kinds, ['visit', 'fill', 'fill', 'interact', 'expect', 'capture']);
    expect((test['flow'] as List)[4], {'kind': 'expect', 'check': 'text_visible', 'text': 'Thanks'});
  });

  testWidgets('typing a different value clears the expectation', (tester) async {
    final engine = await _open(tester);
    await tester.tap(find.text('no at sign'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextField, 'not-an-email'), 'other@example.com');
    await tester.pump();
    await tester.tap(find.text('Send'));
    await _save(tester);
    expect(_step(engine.saved!, '#email').containsKey('expect'), isFalse);
    expect(engine.saved!.containsKey('novalidate'), isFalse);
  });

  testWidgets('a suggestion without an expectation sets none', (tester) async {
    final engine = await _open(tester);
    await tester.tap(find.text('diaeresis'));
    await tester.pump();
    await tester.tap(find.text('Send'));
    await _save(tester);
    expect(_step(engine.saved!, '#name'), {'kind': 'fill', 'selector': '#name', 'value': 'Zoë'});
  });

  testWidgets('an expectation without a click is not saved', (tester) async {
    final engine = await _open(tester);
    await tester.tap(find.text('no at sign'));
    await tester.pump();
    await tester.tap(find.text('Save test'));
    await tester.pump();
    expect(find.textContaining('judged after a submit'), findsOneWidget);
    expect(engine.saved, isNull);
  });

  testWidgets('checkboxes and radios are checked, not filled, in field order', (tester) async {
    final engine = await _open(tester);
    expect(find.byType(TextField), findsNWidgets(2));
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
    await tester.tap(find.text('diaeresis'));
    await tester.pump();
    await tester.tap(find.text('Send'));
    await _save(tester);
    expect(_captureName(engine.saved!), 'contact-smoke');
  });

  testWidgets('the capture name follows the test name', (tester) async {
    final engine = await _open(tester);
    await tester.tap(find.text('diaeresis'));
    await tester.pump();
    await tester.tap(find.text('Send'));
    await _save(tester, name: 'Contact email check');
    expect(engine.saved!['name'], 'Contact email check');
    expect(_captureName(engine.saved!), 'Contact-email-check');
  });

  testWidgets('an edited capture name stays when the test name changes', (tester) async {
    final engine = await _open(tester);
    await tester.tap(find.text('diaeresis'));
    await tester.pump();
    await tester.tap(find.text('Send'));
    await _save(tester, capture: 'thanks', name: 'Contact again');
    expect(_captureName(engine.saved!), 'thanks');
  });

  testWidgets('a capture name another test uses shows the engine refusal', (tester) async {
    final engine = await _open(tester)
      ..saveRefusal = "test 'contact-smoke' would share baselines with another test";
    await tester.tap(find.text('diaeresis'));
    await tester.pump();
    await tester.tap(find.text('Send'));
    await _save(tester);
    expect(engine.saved, isNull);
    expect(find.textContaining('would share baselines'), findsOneWidget);
  });

  testWidgets('after saving, Run now closes the builder and runs the saved test',
      (tester) async {
    final engine = await _open(tester);
    await tester.tap(find.text('diaeresis'));
    await tester.pump();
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
    await tester.tap(find.text('diaeresis'));
    await tester.pump();
    await tester.tap(find.text('Send'));
    await _save(tester);
    await tester.tap(find.text('Back to project'));
    await tester.pumpAndSettle();
    expect(engine.closed, isTrue);
    expect(engine.ran, isEmpty);
  });

  testWidgets('without a way to run, the saved dialog only goes back', (tester) async {
    final engine = await _open(tester, canRun: false);
    await tester.tap(find.text('diaeresis'));
    await tester.pump();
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

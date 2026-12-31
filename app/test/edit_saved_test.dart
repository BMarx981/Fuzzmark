import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/project_screen.dart';
import 'package:fuzzmark_app/screens/results_screen.dart';
import 'package:fuzzmark_app/screens/test_builder_screen.dart';
import 'package:fuzzmark_app/state/drafts.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';

import 'frame_helpers.dart';

const _path = '/work/site/project.json';
const _base = 'http://site.test/';
const _test = 'tests/contact.json';

/// A saved test with more in it than the builder shows.
Map<String, dynamic> _saved() => {
      'name': 'contact',
      'flow': [
        {'kind': 'visit', 'url': '${_base}contact'},
        {'kind': 'fill', 'selector': '#email', 'value': 'ada@example.com'},
        {'kind': 'fill', 'selector': '#pass', 'value': 'hunter2'},
        {'kind': 'fill', 'selector': '#gone', 'value': 'x'},
        {'kind': 'wait', 'seconds': 5.0},
        {'kind': 'interact', 'selector': '#send', 'action': 'click'},
        {'kind': 'expect', 'check': 'text_visible', 'text': 'Thanks', 'timeout_s': 9.0},
        {'kind': 'capture', 'name': 'contact-after-submit', 'mask_selectors': ['.time']},
      ],
      'viewports': [
        {'name': 'phone', 'width': 390, 'height': 844},
      ],
      'variants': [
        {'id': 'email-no-at', 'fill': {'#email': {'value': 'nope', 'expect': 'rejected'}}},
        {'id': 'both', 'fill': {'#email': {'value': ''}, '#gone': {'value': ''}}},
      ],
    };

Map<String, dynamic> _field(String selector, String type) => {
      'selector': selector,
      'kind': 'input',
      'type': type,
      'name': selector.substring(1),
      'label': selector.substring(1),
      'validation': <String, dynamic>{},
    };

class _Engine {
  Map<String, dynamic> file = _saved();
  var version = 1;
  final saves = <Map<String, dynamic>>[];
  final paths = <String>[];
  var edited = false;
  var siteDown = false;

  final project = {
    'path': _path,
    'name': 'site',
    'base_url': _base,
    'scan': 'scan.json',
    'tests': [_test],
  };

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, bytes) async {
          final text = await bytes.bytesToString();
          final path = request.url.path;
          final body = text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
          paths.add(path);
          http.StreamedResponse answer(Object json, [int status = 200]) => http.StreamedResponse(
              Stream.value(utf8.encode(jsonEncode(json))), status,
              headers: {'content-type': 'application/json; charset=utf-8'});
          if (path.endsWith('/events')) {
            final event = switch (path.split('/')[3]) {
              'extract' when siteDown => {'event': 'failed', 'error': 'net::ERR_CONNECTION_REFUSED at ${_base}contact'},
              'extract' => {
                  'event': 'finished',
                  'result': {
                    'fields': [_field('#name', 'text'), _field('#email', 'email'), _field('#pass', 'password')],
                  },
                },
              'suggest' => {'event': 'finished', 'result': {'suggestions': <String, Object>{}}},
              _ => {'event': 'cancelled'},
            };
            return http.StreamedResponse(
                Stream.value(utf8.encode('data: ${jsonEncode(event)}\n\n')), 200,
                headers: {'content-type': 'text/event-stream'});
          }
          switch (path) {
            case '/api/projects/next':
              return answer({
                'items': <Object>[],
                'more': 0,
                'marks': <String, Object>{},
                'tests': [
                  {
                    'path': _test,
                    'name': 'contact',
                    'kind': 'form',
                    'journey': false,
                    'variants': 2,
                    'captures': 1,
                    'ran_at': 1766000000.0,
                    'edited': edited,
                  },
                ],
              });
            case '/api/projects/pages':
              return answer({
                'base_url': _base,
                'pages': [
                  {
                    'url': '${_base}contact',
                    'depth': 0,
                    'title': 'Contact',
                    'ctas': [
                      {'selector': '#menu', 'kind': 'link', 'label': 'Menu', 'href': '/menu'},
                    ],
                  },
                ],
              });
            case '/api/projects/journey-ideas':
              return answer({'ideas': <Object>[]});
            case '/api/projects/tests/load':
              return answer({'test': file, 'test_path': _test, 'journey': false, 'version': 'v$version'});
            case '/api/projects/tests/save':
              if (body['version'] != null && body['version'] != 'v$version') {
                return answer({'error': 'the test\'s file changed since it was opened: /x'}, 412);
              }
              saves.add(body);
              file = body['test'] as Map<String, dynamic>;
              version++;
              edited = true;
              return answer({...project, 'test': _test});
            case '/api/projects/tests/last-run':
              return answer({
                'result': {'test_name': 'contact', 'captures': <Object>[]},
                'run_dir': '/work/site/runs/contact',
                'result_path': '/work/site/runs/contact/result.json',
              });
            case '/api/projects/tests/report':
              return answer({'report_dir': '/r', 'report': {'test_name': 'contact', 'entries': <Object>[]}});
          }
          if (path.startsWith('/api/jobs/')) {
            final kind = path.split('/').last;
            return answer({'job_id': kind, 'kind': kind});
          }
          return answer({'error': 'no route $path'}, 404);
        }),
      );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<_Engine> _open(WidgetTester tester, {Size size = const Size(1400, 2000)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final engine = _Engine();
  await tester.pumpWidget(ProviderScope(
    overrides: [apiProvider.overrideWithValue(engine.api())],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: ProjectScreen(project: FuzzmarkProject.fromJson(engine.project), onClose: () {}),
    ),
  ));
  await _settle(tester);
  return engine;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

Future<void> _edit(WidgetTester tester) => _tap(tester, find.byKey(const Key('edit-$_test')));

Finder _value(String selector) => find.byKey(ValueKey('value-$selector'));

Future<void> _type(WidgetTester tester, String selector, String text) async {
  await tester.enterText(_value(selector), text);
  await _settle(tester);
}

String _shown(WidgetTester tester, String selector) =>
    tester.widget<TextField>(_value(selector)).controller!.text;

bool _enabled(WidgetTester tester, String label) => tester
    .widget<ButtonStyleButton>(
        find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>()).first)
    .enabled;

Drafts _drafts(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ProjectScreen))).read(draftsProvider);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a saved test opens with all it holds and saves over itself, asking nothing',
      (tester) async {
    final engine = await _open(tester);
    await _edit(tester);
    expect(find.text('Edit: contact'), findsOneWidget);
    expect(_shown(tester, '#email'), 'ada@example.com');
    expect(find.text('#send'), findsWidgets, reason: 'a button the scan does not list is offered');
    expect(find.byKey(const ValueKey('variant-email-no-at')), findsOneWidget);
    expect(find.textContaining('Changes 2 fields at once'), findsOneWidget);
    expect(find.textContaining('Fill #gone'), findsOneWidget);
    expect(find.textContaining('not on the page as it opens'), findsOneWidget);
    expect(find.textContaining('Capture: contact-after-submit'), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const Key('wait-after-filling'))).controller!.text, '5');
    expect(_enabled(tester, 'Save changes'), isFalse, reason: 'nothing has changed yet');
    expect(find.text('Run: 3 submits'), findsOneWidget);

    await _type(tester, '#email', 'grace@example.com');
    await _type(tester, '#name', 'Grace');
    expect(find.text('Save and run: 3 submits'), findsOneWidget);
    await _tap(tester, find.text('Save changes'));

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(TestBuilderScreen), findsNothing);
    final before = _saved();
    final flow = [...before['flow'] as List];
    flow[1] = {'kind': 'fill', 'selector': '#email', 'value': 'grace@example.com'};
    flow.insert(1, {'kind': 'fill', 'selector': '#name', 'value': 'Grace'});
    expect(engine.saves.single, {
      'path': _path,
      'test': {...before, 'flow': flow},
      'filename': _test,
      'force': true,
      'version': 'v1',
    });
    expect(_drafts(tester).of(_path), isEmpty);

    expect(find.text('Saved the changes to contact.'), findsOneWidget);
    await _tap(tester, find.text('Undo'));
    expect(engine.file, _saved(), reason: 'the test is as it was before the edit');
  });

  testWidgets('⌘S saves over the test, and ⌘R saves and runs it', (tester) async {
    final engine = await _open(tester);
    await _edit(tester);
    await pressCommand(tester, LogicalKeyboardKey.keyS);
    await _settle(tester);
    expect(find.text('Nothing has changed since the test was saved.'), findsOneWidget);
    await _type(tester, '#email', 'grace@example.com');
    await pressCommand(tester, LogicalKeyboardKey.keyS);
    await _settle(tester);
    expect(engine.saves, hasLength(1));
    expect(find.byType(TestBuilderScreen), findsNothing);

    await _edit(tester);
    await _type(tester, '#email', 'ada@example.com');
    await pressCommand(tester, LogicalKeyboardKey.keyR);
    await _settle(tester);
    expect(engine.saves, hasLength(2));
    expect(engine.paths, contains('/api/jobs/run'));
    expect(find.byType(ResultsScreen), findsOneWidget);
  });

  testWidgets('leaving keeps the changes, which come back; start over takes them out', (tester) async {
    final engine = await _open(tester);
    await _edit(tester);
    await _type(tester, '#email', 'grace@example.com');
    await tester.enterText(find.byKey(const Key('wait-after-filling')), '8');
    await _settle(tester);
    await _tap(tester, find.descendant(
        of: find.byKey(const ValueKey('kept-3')), matching: find.byTooltip('Remove this step')));
    expect(find.byKey(const ValueKey('variant-both')), findsNothing,
        reason: 'a variant goes with a step it changes');
    await goBack(tester);
    await _settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('changes not saved yet'), findsOneWidget);
    expect(engine.saves, isEmpty);

    await _tap(tester, find.text('Continue'));
    expect(find.text('Picked up where you left off.'), findsOneWidget);
    expect(_shown(tester, '#email'), 'grace@example.com');
    expect(find.byKey(const ValueKey('kept-3')), findsNothing);
    await _tap(tester, find.byKey(const Key('start-over')));
    expect(_shown(tester, '#email'), 'ada@example.com');
    expect(find.byKey(const ValueKey('kept-3')), findsOneWidget);
    expect(find.byKey(const ValueKey('variant-both')), findsOneWidget);
    expect(_drafts(tester).of(_path), isEmpty);
    await _tap(tester, find.byKey(const Key('undo')));
    await _tap(tester, find.text('Save changes'));
    final flow = (engine.saves.single['test'] as Map)['flow'] as List;
    expect(flow.map((s) => (s as Map)['selector']), isNot(contains('#gone')));
    expect(flow, contains(equals({'kind': 'wait', 'seconds': 8})));
  });

  testWidgets('a password in a saved test stays out of the draft on disk, and in the test',
      (tester) async {
    final engine = await _open(tester);
    await _edit(tester);
    await _type(tester, '#email', 'grace@example.com');
    await goBack(tester);
    await _settle(tester);
    final prefs = await SharedPreferences.getInstance();
    final disk = prefs.getString(Drafts.prefsKey)!;
    expect(disk, contains('grace@example.com'));
    expect(disk, isNot(contains('hunter2')));

    // As after quitting: only what is on disk is left.
    final kept = Draft.fromJson((jsonDecode(disk) as List).single)!;
    _drafts(tester).keep(kept);
    await _settle(tester);
    await _tap(tester, find.text('Continue'));
    expect(_shown(tester, '#pass'), 'hunter2');
    await _tap(tester, find.text('Save changes'));
    expect((engine.saves.single['test'] as Map)['flow'],
        contains(equals({'kind': 'fill', 'selector': '#pass', 'value': 'hunter2'})));
  });

  testWidgets('a file changed meanwhile is replaced only when the user says so', (tester) async {
    final engine = await _open(tester);
    await _edit(tester);
    await _type(tester, '#email', 'grace@example.com');
    engine.version = 7;
    await _tap(tester, find.text('Save changes'));
    expect(find.text('"contact" changed while you were editing'), findsOneWidget);
    await _tap(tester, find.text('Don\'t save'));
    expect(engine.saves, isEmpty);
    expect(_shown(tester, '#email'), 'grace@example.com');
    await _tap(tester, find.text('Save changes'));
    await _tap(tester, find.text('Replace it with mine'));
    expect(engine.saves.single.containsKey('version'), isFalse);
    expect(find.byType(TestBuilderScreen), findsNothing);
  });

  testWidgets('a page that does not open leaves the test as it was, with a way to try again',
      (tester) async {
    final engine = await _open(tester);
    engine.siteDown = true;
    await _edit(tester);
    expect(find.text('The test\'s page couldn\'t be read'), findsOneWidget);
    expect(_enabled(tester, 'Save changes'), isFalse);
    engine.siteDown = false;
    await _tap(tester, find.text('Try again'));
    expect(_shown(tester, '#email'), 'ada@example.com');
  });

  testWidgets('from the results, saving says the run is older, and Save and run runs there',
      (tester) async {
    final engine = await _open(tester);
    await _tap(tester, find.byKey(const Key('test-$_test')));
    expect(find.byKey(const Key('edited-since')), findsNothing);
    await _tap(tester, find.byKey(const Key('edit-test')));
    await _type(tester, '#email', 'grace@example.com');
    await _tap(tester, find.text('Save changes'));
    expect(find.byType(ResultsScreen), findsOneWidget);
    expect(find.byKey(const Key('edited-since')), findsOneWidget);
    expect(engine.paths, isNot(contains('/api/jobs/run')));

    await _tap(tester, find.byKey(const Key('edit-test')));
    await _tap(tester, find.text('Run: 3 submits'));
    expect(find.byType(ResultsScreen), findsOneWidget);
    expect(engine.paths.where((p) => p == '/api/jobs/run'), hasLength(1));
    expect(engine.saves, hasLength(1), reason: 'a test not changed is run without saving');
  });

  testWidgets('the builder fits the smallest window', (tester) async {
    // Measured in the app's own font: the test font is twice as wide.
    await tester.runAsync(() async {
      final loader = FontLoader('Geist');
      for (final weight in ['Regular', 'Medium', 'SemiBold']) {
        loader.addFont(rootBundle.load('assets/fonts/Geist-$weight.ttf'));
      }
      await loader.load();
    });
    await _open(tester, size: const Size(960, 640));
    await tester.ensureVisible(find.byKey(const Key('edit-$_test')));
    await _edit(tester);
    await tester.ensureVisible(_value('#email'));
    await _type(tester, '#email', 'grace@example.com');
    expect(tester.takeException(), isNull);
    expect(find.text('Save and run: 3 submits'), findsOneWidget);
  });
}

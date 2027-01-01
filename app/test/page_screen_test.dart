import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/login_panel.dart';
import 'package:fuzzmark_app/screens/page_screen.dart';
import 'package:fuzzmark_app/screens/project_screen.dart';
import 'package:fuzzmark_app/screens/results_screen.dart';
import 'package:fuzzmark_app/screens/test_builder_screen.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';

import 'frame_helpers.dart';

const _base = 'https://site.test/';

Map<String, dynamic> _page(
  String path, {
  String? title,
  int? fields,
  String? access,
  List<String> tests = const [],
}) =>
    {
      'url': '$_base$path',
      'depth': 1,
      'title': title,
      'error': null,
      'parent_url': path.isEmpty ? null : _base,
      'field_count': fields,
      'access': access,
      'ctas': [
        {'selector': '#send', 'kind': 'button', 'label': 'Send'},
      ],
      'tests': tests,
    };

/// Answers like the engine. Saving a test adds it to the page it visits.
class _Engine {
  _Engine(this.pages);

  final List<Map<String, dynamic>> pages;
  final tests = <String>[];
  final extracted = <String>[];
  final opened = <Uri>[];
  final runs = <String>[];
  bool browserOpens = true;

  /// The pages a starter test was asked for.
  final starterUrls = <String>[];

  /// What `/api/projects/journey-ideas` answers; null answers 404, as an
  /// engine from before journey ideas does.
  List<Map<String, dynamic>>? ideas;

  Map<String, dynamic> get project => {
        'path': '/work/site/project.json',
        'name': 'site',
        'base_url': _base,
        'scan': 'scan.json',
        'tests': tests,
      };

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, bytes) async {
          final path = request.url.path;
          final text = await bytes.bytesToString();
          final body = text.isEmpty
              ? <String, dynamic>{}
              : jsonDecode(text) as Map<String, dynamic>;
          http.StreamedResponse send(String body, [int status = 200]) =>
              http.StreamedResponse(Stream.value(utf8.encode(body)), status,
                  headers: {'content-type': 'application/json; charset=utf-8'});
          http.StreamedResponse reply(Object json) => send(jsonEncode(json));
          if (path.endsWith('/events')) {
            final event = {
              'event': 'finished',
              'result': {'fields': <Object>[]},
            };
            return send('data: ${jsonEncode(event)}\n\n');
          }
          switch (path) {
            case '/api/projects/pages':
              return reply({'base_url': _base, 'pages': pages});
            case '/api/projects/journey-ideas' when ideas != null:
              return reply({'ideas': ideas});
            case '/api/starter-test':
              starterUrls.add(body['url'] as String);
              return send('{"error": "no form here"}', 422);
            case '/api/jobs/extract':
              extracted.add(body['url'] as String);
              return reply({'job_id': 'extract', 'kind': 'extract'});
            case '/api/jobs/run':
              runs.add(body['test'] as String);
              return send('{"error": "no runs here"}', 400);
            case '/api/projects/tests/save':
              final test = body['test'] as Map<String, dynamic>;
              final file = 'tests/${test['name']}.json';
              final url = ((test['flow'] as List).first as Map)['url'];
              tests.add(file);
              (pages.firstWhere((p) => p['url'] == url)['tests'] as List).add(file);
              return reply({...project, 'test': file});
          }
          return send('{"error": "no route $path"}', 404);
        }),
      );
}

/// Opens the project screen, then the page called [label] from its tree.
Future<void> _openPage(WidgetTester tester, _Engine engine, String label) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      apiProvider.overrideWithValue(engine.api()),
      openUrlProvider.overrideWithValue((uri) async {
        engine.opened.add(uri);
        return engine.browserOpens;
      }),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: ProjectScreen(
        project: FuzzmarkProject.fromJson(engine.project),
        onClose: () {},
      ),
    ),
  ));
  await tester.pumpAndSettle();
  await openSection(tester, 'pages');
  await tester.scrollUntilVisible(find.text(label), 400,
      scrollable: onScreen(find.byType(Scrollable)).first);
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
  expect(find.byType(PageScreen), findsOneWidget);
}

/// Opens the builder from the page and waits for its fields. Closing a job's
/// event stream finishes in real time, which the fake clock never reaches.
Future<void> _newTest(WidgetTester tester) async {
  await tester.tap(find.text('New test'));
  await tester.pump();
  for (var i = 0; i < 50 && find.text('Send').evaluate().isEmpty; i++) {
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Future<void> _back(WidgetTester tester) async {
  await goBack(tester);
  await tester.pumpAndSettle();
}

Future<void> _openProject(WidgetTester tester, _Engine engine) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [apiProvider.overrideWithValue(engine.api())],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: ProjectScreen(
        project: FuzzmarkProject.fromJson(engine.project),
        onClose: () {},
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Overview lists the scan\'s journey ideas after what is next and the tests',
      (tester) async {
    final engine = _Engine([
      _page('', title: 'Home', fields: 0),
      _page('contact', title: 'Contact', fields: 4),
    ])
      ..ideas = [
        {
          'kind': 'form',
          'title': 'Home › Contact › test the form',
          'name': 'contact-form-journey',
          'page': '${_base}contact',
          'steps': [
            {'step': {'kind': 'visit', 'url': _base}, 'target': null, 'url': _base},
            {
              'step': {'kind': 'interact', 'selector': 'nav .contact', 'action': 'click'},
              'target': 'Contact',
              'url': '${_base}contact',
            },
          ],
          'then': 'test-form',
        },
      ];
    await _openProject(tester, engine);
    expect(find.text('Journey ideas'), findsOneWidget);
    expect(find.text('Home › Contact › test the form'), findsOneWidget);
    double top(String text) => tester.getTopLeft(onScreen(find.text(text))).dy;
    expect(top('Next up'), lessThan(top('Tests')));
    expect(top('Tests'), lessThan(top('Journey ideas')));
    await openSection(tester, 'journeys');
    expect(find.text('Journey ideas'), findsOneWidget);
  });

  testWidgets('a page with form fields offers Test this form, which opens a starter test',
      (tester) async {
    final engine = _Engine([
      _page('', title: 'Home', fields: 0),
      _page('contact', title: 'Contact', fields: 4),
    ]);
    await _openPage(tester, engine, 'Home');
    expect(find.text('Test this form'), findsNothing, reason: 'Home has no fields');
    expect(find.byKey(const Key('new-or-form')), findsNothing);
    expect(find.widgetWithText(FilledButton, 'New test'), findsOneWidget);
    await _back(tester);
    await tester.tap(find.text('Contact'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(OutlinedButton, 'New test'), findsOneWidget);
    expect(onScreen(find.byType(FilledButton)), findsOneWidget, reason: 'one filled button');
    expect(find.byKey(const Key('new-or-form')), findsOneWidget, reason: 'it says how they differ');
    await tester.tap(find.text('Test this form'));
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    final builder = tester.widget<TestBuilderScreen>(find.byType(TestBuilderScreen));
    expect(builder.startFromForm, isTrue);
    expect(builder.initialPageUrl, '${_base}contact');
    expect(engine.starterUrls, isEmpty,
        reason: 'the builder asks for a starter only once it has found fields on the page');
  });

  testWidgets('no ideas, or an engine without them, shows no ideas section',
      (tester) async {
    final engine = _Engine([_page('', title: 'Home', fields: 0)]);
    await _openProject(tester, engine);
    expect(onScreen(find.text('Tests')), findsOneWidget);
    expect(find.text('Journey ideas'), findsNothing);

    engine.ideas = [];
    await _openProject(tester, engine);
    expect(find.text('Journey ideas'), findsNothing);
  });

  testWidgets('a new test starts on the page and shows there once saved',
      (tester) async {
    final engine = _Engine([
      _page('', title: 'Home', fields: 0),
      _page('contact', title: 'Contact', fields: 4, tests: <String>[]),
    ]);
    await _openPage(tester, engine, 'Contact');
    expect(find.text('${_base}contact'), findsOneWidget);
    expect(find.text('4 form fields.'), findsOneWidget);
    expect(find.text('No tests for this page yet'), findsOneWidget);

    await _newTest(tester);
    expect(engine.extracted, ['${_base}contact']);
    expect(find.text('Pick a page'), findsNothing);

    await tester.tap(find.text('Send'));
    await tester.pump();
    await tester.tap(find.text('Save test'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back to page'));
    await tester.pumpAndSettle();
    expect(find.byType(TestBuilderScreen), findsNothing);
    expect(find.byType(PageScreen), findsOneWidget);
    expect(find.byKey(const Key('test-tests/contact-smoke.json')), findsOneWidget);
    expect(find.text('No tests for this page yet'), findsNothing);

    await _back(tester);
    expect(find.byType(PageScreen), findsNothing);
    expect(find.byKey(const Key('page-test-tests/contact-smoke.json')), findsOneWidget);
  });

  testWidgets('Run now after saving starts the saved test and comes back to the page',
      (tester) async {
    final engine = _Engine([
      _page('', title: 'Home', fields: 0),
      _page('contact', title: 'Contact', fields: 4, tests: <String>[]),
    ]);
    await _openPage(tester, engine, 'Contact');
    await _newTest(tester);
    await tester.tap(find.text('Send'));
    await tester.pump();
    await tester.tap(find.text('Save test'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Run now'));
    await tester.pumpAndSettle();
    expect(find.byType(TestBuilderScreen), findsNothing);
    final run = tester.widget<ResultsScreen>(find.byType(ResultsScreen));
    expect((run.testPath, run.start), ('tests/contact-smoke.json', ResultsStart.run));
    expect(engine.runs, ['tests/contact-smoke.json']);
    await _back(tester);
    expect(find.byType(PageScreen), findsOneWidget);
    expect(find.byKey(const Key('test-tests/contact-smoke.json')), findsOneWidget);
  });

  testWidgets('running a test comes back to the page', (tester) async {
    await _openPage(
      tester,
      _Engine([
        _page('', title: 'Home', tests: ['tests/home.json']),
        _page('contact', title: 'Contact', tests: ['tests/contact.json']),
      ]),
      'Contact',
    );
    expect(find.byKey(const Key('test-tests/home.json')), findsNothing);
    await tester.tap(find.byKey(const Key('run-tests/contact.json')));
    await tester.pumpAndSettle();
    expect(tester.widget<ResultsScreen>(find.byType(ResultsScreen)).testPath,
        'tests/contact.json');
    await _back(tester);
    expect(find.byType(PageScreen), findsOneWidget);
  });

  testWidgets('the page opens in the browser, or says it could not',
      (tester) async {
    final engine = _Engine([_page('a?b=1', title: 'A')]);
    await _openPage(tester, engine, 'A');
    await tester.tap(find.text('Open in browser'));
    await tester.pumpAndSettle();
    expect(engine.opened, [Uri.parse('${_base}a?b=1')]);
    expect(find.textContaining('Could not open'), findsNothing);

    engine.browserOpens = false;
    await tester.tap(find.text('Open in browser'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not open'), findsOneWidget);
  });

  testWidgets('only web pages and files are handed to the system',
      (tester) async {
    final page = _page('', title: 'Odd')..['url'] = 'tel:+15551234567';
    final engine = _Engine([page]);
    await _openPage(tester, engine, 'Odd');
    await tester.tap(find.text('Open in browser'));
    await tester.pumpAndSettle();
    expect(engine.opened, isEmpty);
    expect(find.textContaining('Could not open'), findsOneWidget);
  });

  testWidgets('a page behind a login says how to reach it', (tester) async {
    await _openPage(
      tester,
      _Engine([_page('members', title: 'Members', access: 'login-required')]),
      'Members',
    );
    expect(find.textContaining('saw a login instead of this page'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'New test'), findsOneWidget);
    expect(onScreen(find.byType(FilledButton)), findsOneWidget, reason: 'one filled button');
    await tester.tap(find.widgetWithText(FilledButton, 'Log in…'));
    await tester.pumpAndSettle();
    expect(find.byType(LoginDialog), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, 'Log in…'), findsOneWidget);
  });

  testWidgets('a page behind a login offers a re-scan once the login is saved', (tester) async {
    var saved = false, rescans = 0;
    await tester.pumpWidget(ProviderScope(
      overrides: [apiProvider.overrideWithValue(_Engine([]).api())],
      child: MaterialApp(
        theme: buildLightTheme(),
        home: Scaffold(
          body: PageScreen(
            projectPath: '/work/site/project.json',
            page: ScannedPage.fromJson(_page('members', title: 'Members', access: 'login-required')),
            onNewTest: () {},
            onRunTest: (_) {},
            onOpenTest: (_) {},
            hasLogin: () => saved,
            onLogIn: () async => saved = true,
            onRescan: () => rescans++,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('page-rescan')), findsNothing);
    await tester.tap(find.byKey(const Key('page-log-in')));
    await tester.pumpAndSettle();
    expect(find.text('Log in again…'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Re-scan'));
    expect(rescans, 1);
  });

  for (final n in [1, 40, 80]) {
    testWidgets('the builder shows page $n of 80 picked in its list',
        (tester) async {
      final engine = _Engine([
        for (var i = 1; i <= 80; i++) _page('p$i', title: 'Page $i', fields: 1),
      ]);
      await _openPage(tester, engine, 'Page $n');
      await _newTest(tester);
      expect(engine.extracted, ['${_base}p$n']);
      final row = find.widgetWithText(ListTile, 'Page $n').hitTestable();
      expect(row, findsOneWidget);
      expect(tester.widget<ListTile>(row).selected, isTrue);
    });
  }
}

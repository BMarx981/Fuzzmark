import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/login_panel.dart';
import 'package:fuzzmark_app/screens/next_up_section.dart';
import 'package:fuzzmark_app/screens/project_screen.dart';
import 'package:fuzzmark_app/screens/results_screen.dart';
import 'package:fuzzmark_app/screens/test_builder_screen.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';

import 'frame_helpers.dart';

const _path = '/work/site/project.json';
const _base = 'http://site.test/';

Map<String, dynamic> _page(String path, {String? parent, int fields = 0, String? access}) => {
      'url': '$_base$path',
      'depth': parent == null ? 0 : 1,
      'title': path.isEmpty ? 'Home' : path,
      'error': null,
      'parent_url': parent == null ? null : '$_base$parent',
      'field_count': access == null ? fields : null,
      'link_count': 2,
      'access': access,
      'ctas': <Object>[],
      'tests': <Object>[],
    };

const _items = [
  {
    'kind': 'findings',
    'title': '2 findings in contact-email',
    'test': 'tests/contact-email.json',
    'count': 2,
    'action': 'open-report',
  },
  {
    'kind': 'review',
    'title': '3 captures to review in blog-to-post',
    'test': 'tests/blog-to-post.json',
    'count': 3,
    'unchecked': 0,
    'action': 'open-report',
  },
  {
    'kind': 'untested-form',
    'title': 'The "Send message" form on /contact has no test',
    'page': '${_base}contact',
    'form': '#contact',
    'pages': 1,
    'action': 'test-form',
  },
  {
    'kind': 'login',
    'title': '/admin needs a login',
    'pages': ['${_base}admin'],
    'count': 1,
    'expired': false,
    'action': 'log-in',
  },
  {
    'kind': 'never-run',
    'title': 'search has never run',
    'test': 'tests/search.json',
    'action': 'run',
  },
];

class _Engine {
  _Engine({this.items = _items, this.more = 0, this.tests = _tests});

  static const _tests = ['tests/contact-email.json', 'tests/blog-to-post.json', 'tests/search.json'];

  final List<String> tests;

  List<Map<String, Object>> items;
  int more;
  bool lastRunFails = false;
  final scanEvents = StreamController<List<int>>();
  final calls = <(String, Map<String, dynamic>)>[];

  Iterable<String> get paths => calls.map((c) => c.$1);

  int count(String path) => paths.where((p) => p == path).length;

  Map<String, dynamic> get project => {
        'path': _path,
        'name': 'site',
        'base_url': _base,
        'scan': 'scan.json',
        'baselines': 'baselines',
        'tests': tests,
      };

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, bytes) async {
          final text = await bytes.bytesToString();
          final path = request.url.path;
          final body = text.isEmpty
              ? Map<String, dynamic>.from(request.url.queryParameters)
              : jsonDecode(text) as Map<String, dynamic>;
          calls.add((path, body));
          if (path == '/api/jobs/scan1/events') {
            return http.StreamedResponse(scanEvents.stream, 200);
          }
          Object reply;
          var status = 200;
          switch (path) {
            case '/api/projects/next':
              reply = {
                'items': items,
                'more': more,
                'marks': {
                  '${_base}contact': ['untested-form'],
                  '${_base}admin': ['login'],
                  _base: ['finding', 'review'],
                },
              };
            case '/api/projects/pages':
              reply = {
                'base_url': _base,
                'pages': [
                  _page(''),
                  _page('contact', parent: '', fields: 3),
                  _page('admin', parent: '', access: 'login-required'),
                ],
              };
            case '/api/projects/journey-ideas':
              reply = {'ideas': <Object>[]};
            case '/api/projects/tests/last-run':
              if (lastRunFails) {
                status = 400;
                reply = {'error': 'no saved run for ${body['test']}; run the test first'};
              } else {
                reply = {
                  'result': {'test_name': 'contact-email', 'captures': <Object>[]},
                  'run_dir': '/work/site/runs/contact-email',
                  'result_path': '/work/site/runs/contact-email/result.json',
                };
              }
            case '/api/projects/tests/report':
              status = 400;
              reply = {'error': 'no report in this test'};
            case '/api/jobs/scan':
              reply = {'job_id': 'scan1', 'kind': 'scan'};
            default:
              status = 404;
              reply = {'error': 'no route $path'};
          }
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode(reply))),
            status,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
}

Future<void> _pumpFor(WidgetTester tester, [int frames = 10]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pump(WidgetTester tester, _Engine engine, {Size size = const Size(1400, 1400)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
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
  await _pumpFor(tester);
}

Future<void> _back(WidgetTester tester) async {
  await goBack(tester);
  await _pumpFor(tester, 30);
}

void main() {
  testWidgets('cards show up to 5 things, in order, with their actions', (tester) async {
    final engine = _Engine();
    await _pump(tester, engine);
    expect(engine.calls.firstWhere((c) => c.$1 == '/api/projects/next').$2,
        {'path': _path, 'limit': '200'});
    expect(find.text('Next up'), findsOneWidget);
    for (final (i, item) in _items.indexed) {
      final card = find.byKey(Key('next-item-$i'));
      expect(find.descendant(of: card, matching: find.text(item['title'] as String)), findsOneWidget);
    }
    String label(int i) => tester
        .widget<Text>(find.descendant(of: find.byKey(Key('next-action-$i')), matching: find.byType(Text)))
        .data!;
    expect([for (var i = 0; i < 5; i++) label(i)],
        ['Open results', 'Review', 'Test it', 'Log in', 'Run…']);
    expect(find.byKey(const Key('next-more')), findsNothing);
    expect(find.descendant(of: find.byKey(const Key('next-up')), matching: find.byType(FilledButton)),
        findsNothing, reason: 'the project has tests, so New test is the filled button');
  });

  testWidgets('things past the first five open with a click', (tester) async {
    final engine = _Engine(items: [
      ..._items,
      for (final n in ['a', 'b'])
        {'kind': 'never-run', 'title': '$n has never run', 'test': 'tests/$n.json', 'action': 'run'},
    ]);
    await _pump(tester, engine);
    expect(find.text('a has never run'), findsNothing);
    await tester.tap(find.text('Show 2 more'));
    await _pumpFor(tester);
    expect(find.text('a has never run'), findsOneWidget);
    expect(find.text('b has never run'), findsOneWidget);
    await tester.tap(find.text('Show fewer'));
    await _pumpFor(tester);
    expect(find.text('a has never run'), findsNothing);
  });

  testWidgets('with no tests, Test it is the one filled button', (tester) async {
    Finder filled(String label) => find.widgetWithText(FilledButton, label);
    final form = _items[2];
    await _pump(tester, _Engine(items: [form, {...form, 'title': 'Another form'}], tests: const []));
    expect(filled('Test it'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Test it'), findsOneWidget);
    expect(filled('New test'), findsNothing);
    expect(find.textContaining('"Test it" above drafts one'), findsOneWidget);

    await _pump(tester, _Engine(items: const [], tests: const []));
    expect(filled('New test'), findsOneWidget, reason: 'no form is offered');
  });

  testWidgets('the tree marks the same pages', (tester) async {
    final engine = _Engine();
    await _pump(tester, engine);
    await openSection(tester, 'pages');
    expect(find.byKey(const Key('mark-untested-form-${_base}contact')), findsOneWidget);
    expect(find.byKey(const Key('mark-login-${_base}admin')), findsOneWidget);
    expect(find.byKey(const Key('mark-finding-$_base')), findsOneWidget);
    expect(find.byKey(const Key('mark-review-$_base')), findsOneWidget);
    expect(find.byKey(const Key('mark-untested-form-$_base')), findsNothing);
  });

  testWidgets('the cards sit three to a row, fewer in a narrow window, above the tests', (tester) async {
    Rect card(int i) => tester.getRect(find.byKey(Key('next-item-$i')));
    await _pump(tester, _Engine());
    expect({for (var i = 0; i < 3; i++) card(i).top}, hasLength(1));
    expect({for (var i = 0; i < 3; i++) card(i).height}, hasLength(1));
    expect(card(3).top, greaterThan(card(0).bottom));
    expect(card(3).width, card(0).width);
    expect(tester.getTopLeft(onScreen(find.text('Tests'))).dy, greaterThan(card(4).bottom));

    await _pump(tester, _Engine(), size: const Size(860, 1400));
    expect(card(1).top, card(0).top);
    expect(card(2).top, greaterThan(card(0).bottom));

    await _pump(tester, _Engine(), size: const Size(700, 1800));
    expect(card(1).top, greaterThan(card(0).bottom));
  });

  testWidgets('nothing waiting says so', (tester) async {
    final engine = _Engine(items: const [], more: 0);
    await _pump(tester, engine);
    expect(find.byKey(const Key('next-empty')), findsOneWidget);
    expect(find.byKey(const Key('next-more')), findsNothing);
  });

  testWidgets('during a scan an empty list says forms show up as found', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(
        body: NextUpSection(
          next: NextUp.fromJson(const {'items': [], 'more': 0}),
          scanning: true,
          onAction: (_) {},
        ),
      ),
    ));
    expect(find.byKey(const Key('next-scanning')), findsOneWidget);
    expect(find.byKey(const Key('next-empty')), findsNothing);
    expect(find.textContaining('Nothing waiting'), findsNothing);
  });

  testWidgets('a list the engine cannot read leaves the rest of the screen', (tester) async {
    tester.view.physicalSize = const Size(1400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final broken = _Engine();
    var reads = 0;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiProvider.overrideWithValue(broken.api()),
        nextUpProvider.overrideWith((ref, path) {
          reads++;
          return Future.error(EngineApiException(500, 'no'));
        }),
      ],
      child: MaterialApp(
        theme: buildLightTheme(),
        home: ProjectScreen(project: FuzzmarkProject.fromJson(broken.project), onClose: () {}),
      ),
    ));
    await _pumpFor(tester);
    expect(find.text('Could not read what to do next.'), findsOneWidget);
    final asked = reads;
    await tester.tap(find.byKey(const Key('next-retry')));
    await _pumpFor(tester);
    expect(reads, greaterThan(asked));
    expect(find.byKey(const Key('test-tests/search.json')), findsOneWidget);
    await openSection(tester, 'pages');
    expect(find.text('Home'), findsOneWidget);
  });

  testWidgets('a findings item opens the latest results, then the list is read again',
      (tester) async {
    final engine = _Engine();
    await _pump(tester, engine);
    expect(engine.count('/api/projects/next'), 1);
    await tester.tap(find.byKey(const Key('next-action-0')));
    await _pumpFor(tester);
    expect(engine.calls.lastWhere((c) => c.$1 == '/api/projects/tests/last-run').$2,
        {'path': _path, 'test': 'tests/contact-email.json'});
    final report = tester.widget<ResultsScreen>(find.byType(ResultsScreen));
    expect(report.testPath, 'tests/contact-email.json');
    expect(report.start, ResultsStart.latest);
    final reads = engine.count('/api/projects/next');
    await _back(tester);
    expect(find.byType(ResultsScreen), findsNothing);
    expect(engine.count('/api/projects/next'), reads + 1);
  });

  testWidgets('results that cannot be opened say why, and the test can still run', (tester) async {
    final engine = _Engine()..lastRunFails = true;
    await _pump(tester, engine);
    await tester.tap(find.byKey(const Key('next-action-1')));
    await _pumpFor(tester);
    expect(find.text('This test has no results yet. Run it first.'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Run test'), findsOneWidget);
  });

  testWidgets('an untested form opens its starter test on that form', (tester) async {
    final engine = _Engine();
    await _pump(tester, engine);
    await tester.tap(find.byKey(const Key('next-action-2')));
    await _pumpFor(tester);
    final builder = tester.widget<TestBuilderScreen>(find.byType(TestBuilderScreen));
    expect(builder.initialPageUrl, '${_base}contact');
    expect(builder.startFromForm, isTrue);
    expect(builder.startForm, '#contact');
    expect(builder.returnLabel, 'Back to project');
  });

  testWidgets('a login item opens the login dialog', (tester) async {
    final engine = _Engine();
    await _pump(tester, engine);
    await tester.tap(find.byKey(const Key('next-action-3')));
    await _pumpFor(tester);
    expect(find.byType(LoginDialog), findsOneWidget);
  });

  testWidgets('a test never run opens ready to run, without starting it', (tester) async {
    final engine = _Engine();
    await _pump(tester, engine);
    await tester.tap(find.byKey(const Key('next-action-4')));
    await _pumpFor(tester);
    final run = tester.widget<ResultsScreen>(find.byType(ResultsScreen));
    expect(run.testPath, 'tests/search.json');
    expect(run.start, ResultsStart.ready);
    expect(engine.paths, isNot(contains('/api/jobs/run')));
  });

  testWidgets('a finished scan reads the list again', (tester) async {
    final engine = _Engine();
    await _pump(tester, engine);
    await tester.tap(find.byKey(const Key('scan-open')));
    await _pumpFor(tester);
    await tester.tap(find.byKey(const Key('scan-go')));
    await _pumpFor(tester);
    expect(engine.count('/api/projects/next'), 1);
    engine.scanEvents.add(utf8.encode('data: ${jsonEncode({
          'event': 'finished',
          'result': {
            'site_map': {'base_url': _base, 'pages': <Object>[], 'skipped': <Object>[]},
          },
        })}\n\n'));
    await _pumpFor(tester);
    expect(engine.count('/api/projects/next'), 2);
  });
}

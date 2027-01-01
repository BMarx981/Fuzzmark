import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/pages_section.dart';
import 'package:fuzzmark_app/screens/project_screen.dart';
import 'package:fuzzmark_app/screens/results_screen.dart';
import 'package:fuzzmark_app/state/page_tree.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';

import 'frame_helpers.dart';

const _base = 'https://site.test/';

Map<String, dynamic> _page(
  String path, {
  String? parent,
  String? title,
  int? fields,
  String? access,
  List<String> tests = const [],
}) =>
    {
      'url': '$_base$path',
      'depth': 0,
      'title': title,
      'error': null,
      'parent_url': parent == null ? null : '$_base$parent',
      'field_count': fields,
      'access': access,
      'tests': tests,
    };

List<(String, int)> _tree(List<Map<String, dynamic>> pages) =>
    buildPageTree(pages.map(ScannedPage.fromJson).toList())
        .map((n) => (n.page.url.substring(_base.length), n.level))
        .toList();

/// Pumps the project screen over an engine that answers the pages call with
/// whatever [pages] returns at the time; null means it fails.
Future<void> _pump(
  WidgetTester tester,
  List<Map<String, dynamic>>? Function() pages, {
  List<String> tests = const [],
  String? scan = 'scan.json',
}) async {
  tester.view.physicalSize = const Size(1200, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final api = FuzzmarkApi(
    baseUri: Uri.parse('http://engine'),
    client: MockClient((request) async {
      expect(request.url.path, '/api/projects/pages');
      final body = pages();
      return body == null
          ? http.Response('{"error": "scan file not found"}', 400)
          : http.Response(jsonEncode({'base_url': _base, 'pages': body}), 200);
    }),
  );
  await tester.pumpWidget(ProviderScope(
    overrides: [apiProvider.overrideWithValue(api)],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: ProjectScreen(
        project: FuzzmarkProject.fromJson({
          'path': '/work/site/project.json',
          'name': 'site',
          'base_url': _base,
          'scan': scan,
          'tests': tests,
        }),
        onClose: () {},
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  group('buildPageTree', () {
    test('puts each page under the one it was found on, in scan order', () {
      expect(
        _tree([
          _page(''),
          _page('a', parent: ''),
          _page('b', parent: ''),
          _page('a/1', parent: 'a'),
          _page('a/1/x', parent: 'a/1'),
          _page('a/2', parent: 'a'),
        ]),
        [('', 0), ('a', 1), ('a/1', 2), ('a/1/x', 3), ('a/2', 2), ('b', 1)],
      );
    });

    test('a page whose parent was not saved starts at the top level', () {
      expect(
        _tree([
          _page(''),
          _page('deep', parent: 'left-out'),
          _page('deep/1', parent: 'deep'),
        ]),
        [('', 0), ('deep', 0), ('deep/1', 1)],
      );
    });

    test('pages that name each other as parent all show once', () {
      expect(
        _tree([
          _page('a', parent: 'b'),
          _page('b', parent: 'a'),
          _page('c', parent: 'c'),
        ]),
        [('c', 0), ('a', 0), ('b', 1)],
      );
    });
  });

  testWidgets('pages show their fields and tests; a test on none is under Tests',
      (tester) async {
    await _pump(
      tester,
      () => [
        _page('', title: 'Home', fields: 0),
        _page('contact',
            parent: '', title: 'Contact', fields: 4, tests: ['tests/contact.json']),
        _page('search?q=1', parent: '', fields: 1),
        _page('members', parent: '', title: 'Log in', access: 'login-required'),
      ],
      tests: ['tests/contact.json', 'tests/old.json'],
    );
    await openSection(tester, 'pages');
    expect(find.text('4 pages · 2 with form fields'), findsOneWidget);
    expect(find.text('no fields'), findsOneWidget);
    expect(find.text('4 fields'), findsOneWidget);
    expect(find.text('1 field'), findsOneWidget);
    expect(find.text('needs a login'), findsOneWidget);
    expect(find.text('/contact'), findsOneWidget);
    expect(find.text('/search?q=1'), findsOneWidget);

    expect(find.byKey(const Key('page-test-tests/contact.json')), findsOneWidget);
    expect(find.text('tests/contact.json'), findsNothing, reason: 'its name, not its path');
    expect(find.byKey(const Key('page-test-tests/old.json')), findsNothing);
    expect(find.byKey(const Key('pages-query')), findsNothing, reason: 'four need no search');

    await tester.tap(find.byKey(const Key('page-run-tests/contact.json')));
    await tester.pumpAndSettle();
    expect(tester.widget<ResultsScreen>(find.byType(ResultsScreen)).testPath,
        'tests/contact.json');

    await openSection(tester, 'tests');
    expect(find.byKey(const Key('test-tests/contact.json')), findsOneWidget);
    expect(find.byKey(const Key('test-tests/old.json')), findsOneWidget);
  });

  testWidgets('a scan without counts asks for a re-scan instead of saying zero',
      (tester) async {
    await _pump(tester, () => [_page('', title: 'Home')]);
    expect(find.text('No tests yet'), findsOneWidget);
    await openSection(tester, 'pages');
    expect(find.textContaining('re-scan to see which have form fields'),
        findsOneWidget);
    expect(find.text('no fields'), findsNothing);
  });

  testWidgets('tests stay reachable when the scan cannot be read',
      (tester) async {
    var broken = true;
    await _pump(
      tester,
      () => broken ? null : [_page('', title: 'Home', tests: ['tests/a.json'])],
      tests: ['tests/a.json'],
    );
    expect(find.byKey(const Key('test-tests/a.json')), findsOneWidget);
    await openSection(tester, 'pages');
    expect(find.text('There is no saved scan to read. Scan the site again.'), findsOneWidget);

    broken = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('There is no saved scan to read. Scan the site again.'), findsNothing);
    expect(find.text('Home'), findsOneWidget);
    expect(find.byKey(const Key('page-test-tests/a.json')), findsOneWidget);
  });

  testWidgets('a test in the tree shows its latest result and opens it', (tester) async {
    final opened = <String>[], run = <String>[];
    Map<String, dynamic> facts(String name, {int? ranAt, Map<String, int>? result}) => {
          'path': 'tests/$name.json',
          'name': name,
          'ran_at': ?ranAt,
          'result': ?result,
        };
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: buildLightTheme(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: PagesSection(
              pages: [
                ScannedPage.fromJson(
                    _page('', tests: ['tests/bad.json', 'tests/new.json', 'tests/gone.json'])),
              ],
              facts: [
                ProjectTestFacts.fromJson(
                    facts('bad', ranAt: 1700000000, result: {'findings': 2, 'review': 3})),
                ProjectTestFacts.fromJson(facts('new')),
              ],
              onOpenPage: (_) {},
              onOpenTest: opened.add,
              onRunTest: run.add,
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    Finder inRow(String name, String text) => find.descendant(
        of: find.byKey(Key('page-test-tests/$name.json')), matching: find.text(text));
    expect(inRow('bad', '2 values mishandled'), findsOneWidget, reason: 'the worst alone');
    expect(inRow('bad', '3 to review'), findsNothing);
    expect(inRow('new', 'Never run'), findsOneWidget);
    expect(inRow('gone', 'Its file can\'t be read'), findsOneWidget);
    await tester.tap(inRow('bad', 'bad'));
    await tester.tap(find.byKey(const Key('page-run-tests/new.json')));
    expect(opened, ['tests/bad.json']);
    expect(run, ['tests/new.json']);
  });

  testWidgets('many pages can be searched and narrowed to those with fields', (tester) async {
    await _pump(
      tester,
      () => [
        _page('', title: 'Home', fields: 0),
        for (var i = 1; i < 9; i++) _page('p$i', parent: '', title: 'Page $i', fields: i == 3 ? 2 : 0),
        _page('p3/more', parent: 'p3', title: 'Deep', fields: 1),
      ],
    );
    await openSection(tester, 'pages');
    final query = find.byKey(const Key('pages-query'));
    await tester.enterText(query, 'P3');
    await tester.pumpAndSettle();
    expect(find.text('2 of 10 pages'), findsOneWidget);
    expect(find.text('Page 3'), findsOneWidget);
    expect(find.text('Deep'), findsOneWidget);
    expect(find.text('Home'), findsNothing);

    await tester.enterText(query, 'page');
    await tester.tap(find.byKey(const Key('pages-forms-only')));
    await tester.pumpAndSettle();
    expect(find.text('1 of 10 pages'), findsOneWidget);
    await tester.tap(find.text('Grid'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('page-card-${_base}p3')), findsOneWidget);
    expect(find.byKey(const Key('page-card-$_base')), findsNothing);

    await tester.enterText(query, 'nowhere');
    await tester.pumpAndSettle();
    expect(find.text('No page with form fields matches "nowhere".'), findsOneWidget);
    await tester.tap(find.text('Show all pages'));
    await tester.pumpAndSettle();
    expect(find.text('10 pages · 2 with form fields'), findsOneWidget);
    expect(tester.widget<TextField>(query).controller!.text, isEmpty);
  });

  testWidgets('without a scan there is nothing to load, and tests still list',
      (tester) async {
    await _pump(tester, () => fail('asked for pages'),
        scan: null, tests: ['tests/a.json']);
    expect(find.text('No pages yet'), findsOneWidget);
    expect(find.byKey(const Key('test-tests/a.json')), findsOneWidget);
    await openSection(tester, 'pages');
    expect(find.text('No pages yet'), findsOneWidget);
  });

  testWidgets('a long site scrolls, and deep pages keep their title',
      (tester) async {
    final pages = [
      _page('', title: 'Home', fields: 0),
      for (var i = 1; i < 60; i++)
        _page('p$i',
            parent: i == 1 ? '' : 'p${i - 1}', title: 'Page $i', fields: 1),
    ];
    await _pump(tester, () => pages);
    await openSection(tester, 'pages');
    await tester.scrollUntilVisible(find.text('Page 59'), 400,
        scrollable: onScreen(find.byType(Scrollable)).first);
    expect(tester.getSize(find.text('Page 59')).width, greaterThan(40));
  });

  testWidgets('settings hold the environment, the login, the scan, and the files',
      (tester) async {
    await _pump(tester, () => [_page('')]);
    expect(find.text('Form service sandboxes'), findsNothing);
    await openSection(tester, 'settings');
    expect(find.text('at most 50 pages · the rest at their defaults'), findsOneWidget);
    expect(onScreen(find.byType(FilledButton)), findsNothing);
    for (final label in [
      'Environment',
      'Success signal',
      'Form service sandboxes',
      'Not logged in',
      'Scan starts at',
      'Scan settings',
      'Project file',
      'Scan file',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    await tester.tap(find.byKey(const Key('settings-scan')));
    await tester.pumpAndSettle();
    expect(find.text('Scan the site'), findsOneWidget);
  });
}

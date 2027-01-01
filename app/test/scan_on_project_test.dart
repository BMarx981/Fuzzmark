import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/add_page_dialog.dart';
import 'package:fuzzmark_app/screens/pages_section.dart';
import 'package:fuzzmark_app/screens/project_screen.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';
import 'package:fuzzmark_app/theme/fuzzmark_widgets.dart';

import 'frame_helpers.dart';

const _path = '/work/site/project.json';
const _base = 'http://site.test/';

Map<String, dynamic> _page(String path, {String? parent, int? fields, int? links, String? source}) => {
      'url': '$_base$path',
      'depth': parent == null ? 0 : 1,
      'title': null,
      'error': null,
      'parent_url': parent == null ? null : '$_base$parent',
      'field_count': fields,
      'link_count': links,
      'access': null,
      'ctas': <Object>[],
      'tests': <Object>[],
      'source': source,
    };

/// Answers like the engine: a scan adds pages the test pushes, and the
/// pages route reads what is saved so far.
class _Engine {
  _Engine({this.scan, List<Map<String, dynamic>>? pages}) : pages = pages ?? [];

  String? scan;
  String baseUrl = _base;
  final List<Map<String, dynamic>> pages;
  final removed = <String>[];
  final startPages = <String>[];

  /// The project's saved `scan_settings`, when it has them.
  Map<String, dynamic>? scanSettings;

  /// The engine's refusal of the next page added, when set.
  String? addRefusal;
  bool incomplete = false;
  final calls = <(String, Map<String, dynamic>)>[];
  final events = StreamController<List<int>>();

  Iterable<String> get paths => calls.map((c) => c.$1);

  Map<String, dynamic> body(String path) => calls.lastWhere((c) => c.$1 == path).$2;

  int count(String path) => paths.where((p) => p == path).length;

  void push(Map<String, dynamic> event) => events.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));

  /// Saves [page] as the scan would, then says so.
  void find(Map<String, dynamic> page) {
    pages.add(page);
    push({'event': 'page_found', 'url': page['url'], 'depth': page['depth']});
  }

  Map<String, dynamic> get project => {
        'path': _path,
        'name': 'site',
        'base_url': baseUrl,
        if (scan != null) 'scan': scan,
        if (removed.isNotEmpty) 'removed_pages': removed,
        if (startPages.isNotEmpty) 'start_pages': startPages,
        if (scanSettings != null) 'scan_settings': scanSettings,
      };

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, bytes) async {
          final text = await bytes.bytesToString();
          final path = request.url.path;
          final body = text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
          calls.add((path, body));
          if (path == '/api/jobs/scan1/events') {
            return http.StreamedResponse(events.stream, 200);
          }
          final Object reply;
          var status = 200;
          switch (path) {
            case '/api/projects/pages/add':
              final url = body['url'] as String;
              if (addRefusal case final refusal?) {
                status = 400;
                reply = {'error': refusal};
              } else if (removed.contains(url)) {
                removed.remove(url);
                reply = {'status': 'restored', 'url': url, 'project': project};
              } else if (pages.any((p) => p['url'] == url)) {
                reply = {'status': 'present', 'url': url, 'project': project};
              } else {
                startPages.add(url);
                reply = {'status': 'added', 'url': url, 'project': project, 'job_id': 'scan1', 'kind': 'scan'};
              }
            case '/api/jobs/scan':
              scan ??= 'scan.json';
              reply = {'job_id': 'scan1', 'kind': 'scan'};
            case '/api/projects/pages':
              reply = {
                'base_url': baseUrl,
                'pages': pages.where((p) => !removed.contains(p['url'])).toList(),
                'incomplete': incomplete,
                'removed_pages': removed,
              };
            case '/api/projects/pages/remove':
              removed.addAll((body['urls'] as List).cast<String>());
              reply = project;
            case '/api/projects/pages/restore':
              removed.removeWhere((body['urls'] as List).contains);
              reply = project;
            case '/api/projects/base_url':
              baseUrl = body['base_url'] as String;
              reply = project;
            case '/api/projects/journey-ideas':
              reply = {'ideas': <Object>[]};
            default:
              reply = project;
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

Future<void> _pump(WidgetTester tester, _Engine engine,
    {bool startScan = false, String section = 'overview'}) async {
  tester.view.physicalSize = const Size(1400, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [apiProvider.overrideWithValue(engine.api())],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: ProjectScreen(
        project: FuzzmarkProject.fromJson(engine.project),
        onClose: () {},
        startScan: startScan,
      ),
    ),
  ));
  await _pumpFor(tester);
  if (section != 'overview') await openSection(tester, section);
}

Future<void> _openSettings(WidgetTester tester, {bool more = false}) async {
  await tester.tap(find.byKey(const Key('scan-open')));
  await _pumpFor(tester);
  if (more) {
    await tester.tap(find.byKey(const Key('scan-more')));
    await _pumpFor(tester, 2);
  }
}

String _summary(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('scan-more-summary'))).data!;

void main() {
  testWidgets('scan settings start the scan with their limits and a changed address',
      (tester) async {
    final engine = _Engine();
    await _pump(tester, engine);
    expect(find.text('No pages yet'), findsOneWidget);
    await _openSettings(tester, more: true);
    expect(find.text('Scan the site'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('scan-base-url')), 'http://site.test/shop/');
    await tester.enterText(find.byKey(const Key('scan-depth')), '2');
    await tester.enterText(find.byKey(const Key('scan-pages')), '20');
    await tester.tap(find.byKey(const Key('scan-other-hosts')));
    await tester.tap(find.byKey(const Key('scan-go')));
    await _pumpFor(tester);

    expect(engine.body('/api/projects/base_url'), {'path': _path, 'base_url': 'http://site.test/shop/'});
    final scan = engine.body('/api/jobs/scan');
    expect((scan['max_depth'], scan['max_pages'], scan['allow_cross_origin'], scan['ignore_robots']),
        (2, 20, true, false));
    expect(engine.paths.toList().indexOf('/api/projects/base_url'),
        lessThan(engine.paths.toList().indexOf('/api/jobs/scan')));

    engine.push({'event': 'cancelled'});
    await _pumpFor(tester);
    await _openSettings(tester);
    expect(_summary(tester), '2 links deep · follows other hosts',
        reason: 'the next scan offers the last limits');
    await tester.tap(find.byKey(const Key('scan-more')));
    await _pumpFor(tester, 2);
    expect(tester.widget<TextField>(find.byKey(const Key('scan-depth'))).controller!.text, '2');
  });

  testWidgets('the dialog shows the address and page limit, and folds the rest', (tester) async {
    final engine = _Engine();
    await _pump(tester, engine);
    await _openSettings(tester);
    expect(find.byKey(const Key('scan-base-url')), findsOneWidget);
    expect(find.byKey(const Key('scan-pages')), findsOneWidget);
    for (final key in ['scan-depth', 'scan-delay', 'scan-ignore-robots', 'scan-other-hosts', 'scan-sitemap',
        'scan-page-pictures']) {
      expect(find.byKey(Key(key)), findsNothing, reason: key);
    }
    expect(_summary(tester), 'all at their defaults');

    await tester.tap(find.byKey(const Key('scan-more')));
    await _pumpFor(tester, 2);
    expect(find.byKey(const Key('scan-depth')), findsOneWidget);
    expect(find.byKey(const Key('scan-use-defaults')), findsNothing);
    await tester.enterText(find.byKey(const Key('scan-depth')), '0');
    await tester.enterText(find.byKey(const Key('scan-delay')), '1.5');
    await tester.tap(find.byKey(const Key('scan-ignore-robots')));
    await tester.tap(find.byKey(const Key('scan-sitemap')));
    await _pumpFor(tester, 2);
    expect(_summary(tester), 'start page only · 1.5 s between pages · ignores robots.txt · no sitemap');

    await tester.tap(find.byKey(const Key('scan-use-defaults')));
    await _pumpFor(tester, 2);
    expect(_summary(tester), 'all at their defaults');
    await tester.tap(find.byKey(const Key('scan-go')));
    await _pumpFor(tester);
    final scan = engine.body('/api/jobs/scan');
    expect((scan['max_depth'], scan['rate_limit'], scan['ignore_robots'], scan['use_sitemap']),
        (3, 0.0, false, true));
  });

  testWidgets('a project\'s saved settings fill the dialog and start the next scan', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page('')])
      ..scanSettings = {'max_depth': 1, 'max_pages': 12, 'rate_limit': 2, 'use_sitemap': false};
    await _pump(tester, engine);
    await _openSettings(tester);
    expect(tester.widget<TextField>(find.byKey(const Key('scan-pages'))).controller!.text, '12');
    expect(_summary(tester), '1 link deep · 2 s between pages · no sitemap');
    await tester.tap(find.byKey(const Key('scan-go')));
    await _pumpFor(tester);
    final scan = engine.body('/api/jobs/scan');
    expect((scan['max_depth'], scan['max_pages'], scan['rate_limit'], scan['use_sitemap']),
        (1, 12, 2.0, false));
  });

  testWidgets('Start on the home screen scans with the project\'s saved settings', (tester) async {
    final engine = _Engine()..scanSettings = {'max_pages': 8, 'ignore_robots': true};
    await _pump(tester, engine, startScan: true);
    final scan = engine.body('/api/jobs/scan');
    expect((scan['max_depth'], scan['max_pages'], scan['ignore_robots']), (3, 8, true));
  });

  testWidgets('a bad setting under More settings opens it to show the error', (tester) async {
    final engine = _Engine()..scanSettings = {'max_depth': 2};
    await _pump(tester, engine);
    await _openSettings(tester, more: true);
    await tester.enterText(find.byKey(const Key('scan-depth')), '-1');
    await tester.tap(find.byKey(const Key('scan-more')));
    await _pumpFor(tester, 2);
    expect(find.byKey(const Key('scan-depth')), findsNothing);
    await tester.tap(find.byKey(const Key('scan-go')));
    await _pumpFor(tester);
    expect(find.text('Link depth must be 0 or more.'), findsOneWidget);
    expect(find.byKey(const Key('scan-depth')), findsOneWidget);
    expect(engine.paths, isNot(contains('/api/jobs/scan')));
  });

  test('a project without scan_settings has none, and a partial one takes defaults', () {
    expect(FuzzmarkProject.fromJson({'path': _path, 'name': 's', 'base_url': _base}).scanSettings, isNull);
    final partial = FuzzmarkProject.fromJson({
      'path': _path,
      'name': 's',
      'base_url': _base,
      'scan_settings': {'max_pages': 9},
    }).scanSettings!;
    expect(partial, const CrawlBoundsRequest(maxPages: 9));
  });

  testWidgets('bad limits are refused in the dialog', (tester) async {
    final engine = _Engine();
    await _pump(tester, engine);
    await _openSettings(tester);
    await tester.enterText(find.byKey(const Key('scan-pages')), '0');
    await tester.tap(find.byKey(const Key('scan-go')));
    await _pumpFor(tester);
    expect(find.text('Most pages must be 1 or more.'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('scan-pages')), '5');
    await tester.enterText(find.byKey(const Key('scan-base-url')), 'site.test');
    await tester.tap(find.byKey(const Key('scan-go')));
    await _pumpFor(tester);
    expect(find.textContaining('must begin with http://'), findsOneWidget);
    expect(engine.paths, isNot(contains('/api/jobs/scan')));
  });

  testWidgets('pages fill the tree while the first scan runs, and any page opens', (tester) async {
    final engine = _Engine();
    await _pump(tester, engine, startScan: true, section: 'pages');
    expect(find.text('Scanning… 0 pages found'), findsOneWidget);
    expect(find.text('Pages appear here as they are found.'), findsOneWidget);

    engine.find(_page('', links: 12));
    engine.find(_page('contact', parent: '', fields: 3, links: 4));
    await _pumpFor(tester, 20);
    expect(find.text('Scanning… 2 pages found'), findsOneWidget);
    expect(find.text('/contact'), findsOneWidget);
    expect(find.text('3 fields'), findsOneWidget);
    expect(find.text('12 links'), findsOneWidget);
    expect(engine.count('/api/projects/pages'), lessThanOrEqualTo(3),
        reason: 'rereads are batched while pages arrive');

    await tester.tap(find.text('/contact'));
    await _pumpFor(tester);
    expect(find.textContaining('site.test/contact'), findsWidgets);
  });

  testWidgets('Stop cancels, and the pages found are kept', (tester) async {
    final engine = _Engine();
    await _pump(tester, engine, startScan: true, section: 'pages');
    engine.find(_page(''));
    engine.find(_page('about', parent: ''));
    await _pumpFor(tester, 20);
    await tester.tap(find.byKey(const Key('scan-stop')));
    await _pumpFor(tester);
    expect(engine.paths, contains('/api/jobs/scan1/cancel'));
    engine.incomplete = true;
    engine.push({'event': 'cancelled'});
    await _pumpFor(tester, 20);
    expect(find.text('Scan stopped: the 2 pages it found are kept. Re-scan for the rest.'),
        findsOneWidget);
    expect(find.text('/about'), findsOneWidget);
    expect(find.byKey(const Key('scan-open')), findsOneWidget);
    expect(find.byKey(const Key('scan-note')), findsNothing,
        reason: 'the stop line already says it');
  });

  testWidgets('a failed scan says why and keeps its pages', (tester) async {
    final engine = _Engine();
    await _pump(tester, engine, startScan: true);
    engine.find(_page(''));
    await _pumpFor(tester, 20);
    engine.push({'event': 'error', 'message': 'scan failed: the browser went away'});
    await _pumpFor(tester, 20);
    expect(find.textContaining('Scan failed: the browser went away. The page it found is kept.'),
        findsOneWidget);
  });

  const refused = 'the start page http://site.test/ did not open: Page.goto: '
      'net::ERR_CONNECTION_REFUSED at http://site.test/';
  const why = 'Nothing answered at http://site.test/. Check that the site is running, then try again.';

  testWidgets('a first scan that cannot open the site says why and offers another', (tester) async {
    final engine = _Engine();
    await _pump(tester, engine, startScan: true);
    engine.push({'event': 'started', 'base_url': _base, 'max_depth': 3, 'max_pages': 50});
    engine.push({'event': 'error', 'message': refused});
    await _pumpFor(tester, 20);
    expect(find.text(why), findsOneWidget);
    expect(find.text('No pages yet'), findsOneWidget);
    expect(find.textContaining('Nothing waiting'), findsNothing);
    expect(find.text('Re-scan'), findsNothing);
    await openSection(tester, 'pages');
    expect(find.text(why), findsOneWidget);
    expect(find.text('No pages yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a re-scan that cannot open the site keeps the last scan', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page('')]);
    await _pump(tester, engine);
    await _openSettings(tester);
    await tester.tap(find.byKey(const Key('scan-go')));
    await _pumpFor(tester);
    engine.push({'event': 'error', 'message': refused});
    await _pumpFor(tester, 20);
    expect(find.text('$why The pages from the last scan are kept.'), findsOneWidget);
    expect(find.text('Re-scan'), findsOneWidget);
  });

  testWidgets('pages that did not load say so in the tree, the grid, and on their own',
      (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [
      _page('', fields: 2),
      {..._page('slow', parent: ''), 'error': 'Page.goto: Timeout 15000ms exceeded.'},
      {..._page('gone', parent: '', fields: 1, links: 3), 'status': 404},
    ]);
    await _pump(tester, engine, section: 'pages');
    expect(find.text('3 pages · 2 with form fields · 2 with an error'), findsOneWidget);
    Text error(String path) =>
        tester.widget<Text>(find.byKey(Key('page-error-$_base$path')));
    expect(error('slow').data, 'didn\'t open');
    expect(error('gone').data, 'error 404');
    expect(find.byTooltip('The page didn\'t get there within 15 seconds. It may be slow, or have '
        'changed. Try again.'), findsOneWidget);
    await tester.tap(find.text('Grid'));
    await _pumpFor(tester);
    expect(error('slow').data, 'didn\'t open');
    await tester.tap(find.text('/slow').first);
    await _pumpFor(tester);
    expect(find.textContaining('The page didn\'t open in the last scan.'), findsOneWidget);
    await goBack(tester);
    await _pumpFor(tester);
    await tester.tap(find.text('/gone').first);
    await _pumpFor(tester);
    expect(find.text('The site answered this page with an error (404) in the last scan.'), findsOneWidget);
  });

  testWidgets('an added page that does not open says so', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page('')]);
    await _pump(tester, engine, section: 'pages');
    await tester.tap(find.byKey(const Key('add-page')));
    await _pumpFor(tester);
    await tester.enterText(find.byKey(const Key('add-page-url')), 'gone');
    await tester.tap(find.byKey(const Key('add-page-go')));
    await _pumpFor(tester);
    final gone = {..._page('gone', source: 'added'), 'status': 404};
    engine.find(gone);
    engine.push({
      'event': 'finished',
      'result': {
        'site_map': {'base_url': _base, 'pages': [gone], 'skipped': <Object>[]},
      },
    });
    await _pumpFor(tester, 20);
    expect(find.text('Added /gone, but the site answered it with an error (404).'), findsOneWidget);
  });

  testWidgets('a saved scan that did not finish says so', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page('')])..incomplete = true;
    await _pump(tester, engine, section: 'pages');
    expect(find.textContaining('The last scan stopped before it finished'), findsOneWidget);
  });

  testWidgets('a removed page leaves the tree, and Undo or Restore brings it back', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [
      _page(''),
      _page('calendar', parent: ''),
      _page('about', parent: ''),
    ]);
    await _pump(tester, engine, section: 'pages');
    await tester.tap(find.byKey(const Key('page-menu-${_base}calendar')));
    await _pumpFor(tester);
    await tester.tap(find.text('Remove from the tree'));
    await _pumpFor(tester);
    expect(engine.body('/api/projects/pages/remove'), {'path': _path, 'urls': ['${_base}calendar']});
    expect(find.text('/calendar'), findsNothing);
    expect(find.text('Removed /calendar. Later scans skip it.'), findsOneWidget);
    expect(find.textContaining('1 removed'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await _pumpFor(tester);
    expect(engine.body('/api/projects/pages/restore'), {'path': _path, 'urls': ['${_base}calendar']});
    expect(find.text('/calendar'), findsOneWidget);

    await tester.tap(find.byKey(const Key('page-menu-${_base}about')));
    await _pumpFor(tester);
    await tester.tap(find.text('Remove from the tree'));
    await _pumpFor(tester);
    ScaffoldMessenger.of(tester.element(find.byType(PagesSection))).clearSnackBars();
    await _pumpFor(tester);
    await tester.tap(find.byKey(const Key('restore-pages')));
    await _pumpFor(tester);
    await tester.tap(find.byKey(const Key('removed-${_base}about')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('restore-go')));
    await _pumpFor(tester);
    expect(engine.body('/api/projects/pages/restore'), {'path': _path, 'urls': ['${_base}about']});
    expect(find.text('/about'), findsOneWidget);
  });

  testWidgets('with every page removed, Pages says so and offers them back', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page('')])..removed.add(_base);
    await _pump(tester, engine, section: 'pages');
    expect(find.text('Every page is removed'), findsOneWidget);
    expect(onScreen(find.textContaining('0 pages')), findsNothing);
    expect(onScreen(find.byType(FilledButton)), findsNothing, reason: 'the card has the filled one');
    await tester.tap(
        find.descendant(of: find.byType(FuzzStateCard), matching: find.text('Restore…')));
    await _pumpFor(tester);
    expect(find.byType(RemovedPagesDialog), findsOneWidget);
  });

  testWidgets('Add a page scans that page alone, and the tree tags it', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page(''), _page('map', source: 'sitemap')]);
    await _pump(tester, engine, section: 'pages');
    expect(find.byKey(const Key('source-sitemap-${_base}map')), findsOneWidget);
    await tester.tap(find.byKey(const Key('add-page')));
    await _pumpFor(tester);
    expect(tester.widget<TextField>(find.byKey(const Key('add-page-url'))).controller!.text, _base);
    await tester.enterText(find.byKey(const Key('add-page-url')), 'contact');
    await tester.tap(find.byKey(const Key('add-page-go')));
    await _pumpFor(tester);
    expect(engine.body('/api/projects/pages/add'), {'path': _path, 'url': '${_base}contact'});
    expect(find.text('Add a page'), findsOneWidget, reason: 'the dialog closed; the button stays');
    expect(find.text('Adding /contact…'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const Key('add-page'))).onPressed, isNull,
        reason: 'no adding while a scan runs');

    final contact = _page('contact', fields: 4, source: 'added');
    engine.find(contact);
    engine.push({
      'event': 'finished',
      'result': {
        'site_map': {'base_url': _base, 'pages': [contact], 'skipped': <Object>[]},
      },
    });
    await _pumpFor(tester, 20);
    expect(find.text('/contact'), findsOneWidget);
    expect(find.byKey(const Key('source-added-${_base}contact')), findsOneWidget);
    expect(find.text('Added /contact. Every scan visits it from now on.'), findsOneWidget);
    expect(find.byKey(const Key('scan-status')), findsNothing);
  });

  testWidgets('a page robots.txt refuses says so in plain words and the project is read again',
      (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page('')]);
    await _pump(tester, engine, section: 'pages');
    await tester.tap(find.byKey(const Key('add-page')));
    await _pumpFor(tester);
    await tester.enterText(find.byKey(const Key('add-page-url')), 'private');
    await tester.tap(find.byKey(const Key('add-page-go')));
    await _pumpFor(tester);
    expect(engine.startPages, ['${_base}private']);

    engine.startPages.clear();
    const words = "The site's robots.txt asks scanners not to visit this page, so it wasn't added.";
    engine.push({
      'event': 'finished',
      'result': {
        'site_map': {
          'base_url': _base,
          'pages': <Object>[],
          'skipped': [
            {'url': '${_base}private', 'reason': 'robots'},
          ],
          'refused_pages': [
            {'url': '${_base}private', 'reason': 'robots', 'message': words},
          ],
        },
      },
    });
    await _pumpFor(tester, 20);
    expect(find.text('/private: $words'), findsOneWidget);
    expect(find.textContaining('(robots)'), findsNothing);
    expect(engine.paths, contains('/api/projects/load'));
  });

  testWidgets('a page skipped at the page limit says so without the reason code', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page('')]);
    await _pump(tester, engine, section: 'pages');
    await tester.tap(find.byKey(const Key('add-page')));
    await _pumpFor(tester);
    await tester.enterText(find.byKey(const Key('add-page-url')), 'big');
    await tester.tap(find.byKey(const Key('add-page-go')));
    await _pumpFor(tester);
    engine.push({
      'event': 'finished',
      'result': {
        'site_map': {
          'base_url': _base,
          'pages': <Object>[],
          'skipped': [
            {'url': '${_base}big', 'reason': 'max-pages'},
          ],
        },
      },
    });
    await _pumpFor(tester, 20);
    expect(find.text('The scan stopped at its page limit before /big.'), findsOneWidget);
  });

  testWidgets('a refused address says why in the dialog', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page('')])
      ..addRefusal = 'That page is on another site. Add pages on http://site.test.';
    await _pump(tester, engine, section: 'pages');
    await tester.tap(find.byKey(const Key('add-page')));
    await _pumpFor(tester);
    await tester.tap(find.byKey(const Key('add-page-go')));
    await _pumpFor(tester);
    expect(find.textContaining('Type the page'), findsOneWidget);
    expect(engine.paths, isNot(contains('/api/projects/pages/add')));
    await tester.enterText(find.byKey(const Key('add-page-url')), 'http://other.test/contact');
    await tester.tap(find.byKey(const Key('add-page-go')));
    await _pumpFor(tester);
    expect(find.text('That page is on another site. Add pages on http://site.test.'), findsOneWidget);
    expect(find.byKey(const Key('add-page-url')), findsOneWidget, reason: 'the dialog stays open');
    expect(engine.paths, isNot(contains('/api/jobs/scan1/events')));
  });

  testWidgets('a page already in the tree, or removed, is not scanned again', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page(''), _page('about', parent: ''), _page('old', parent: '')])
      ..removed.add('${_base}old');
    await _pump(tester, engine, section: 'pages');
    expect(find.text('/old'), findsNothing);
    for (final (path, message) in [('/about', '/about is already in the tree.'), ('/old', 'Restored /old.')]) {
      await tester.tap(find.byKey(const Key('add-page')));
      await _pumpFor(tester);
      await tester.enterText(find.byKey(const Key('add-page-url')), path);
      await tester.tap(find.byKey(const Key('add-page-go')));
      await _pumpFor(tester);
      expect(find.text(message), findsOneWidget);
      ScaffoldMessenger.of(tester.element(find.byType(PagesSection))).clearSnackBars();
      await _pumpFor(tester);
    }
    expect(find.text('/old'), findsOneWidget);
    expect(engine.paths, isNot(contains('/api/jobs/scan1/events')));
  });

  testWidgets('a full address and a path both resolve on the site', (tester) async {
    expect(AddPageDialog.resolve('http://site.test/shop/', '/contact'), 'http://site.test/contact');
    expect(AddPageDialog.resolve('http://site.test/shop/', 'contact?x=1'), 'http://site.test/contact?x=1');
    expect(AddPageDialog.resolve('http://site.test/', 'https://site.test/a'), 'https://site.test/a');
  });

  testWidgets('the scan dialog reads the sitemap unless unticked', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page('')]);
    await _pump(tester, engine);
    await _openSettings(tester, more: true);
    expect(find.text('Read the sitemap'), findsOneWidget);
    await tester.tap(find.byKey(const Key('scan-go')));
    await _pumpFor(tester);
    expect(engine.body('/api/jobs/scan')['use_sitemap'], isTrue);
    engine.push({'event': 'cancelled'});
    await _pumpFor(tester);
    await _openSettings(tester, more: true);
    await tester.tap(find.byKey(const Key('scan-sitemap')));
    await tester.tap(find.byKey(const Key('scan-go')));
    await _pumpFor(tester);
    expect(engine.body('/api/jobs/scan')['use_sitemap'], isFalse);
  });

  testWidgets('the scan keeps page pictures unless unticked', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page('')]);
    await _pump(tester, engine);
    await _openSettings(tester, more: true);
    expect(find.text('Page pictures'), findsOneWidget);
    await tester.tap(find.byKey(const Key('scan-go')));
    await _pumpFor(tester);
    expect(engine.body('/api/jobs/scan')['page_pictures'], isTrue);
    engine.push({'event': 'cancelled'});
    await _pumpFor(tester);
    await _openSettings(tester, more: true);
    await tester.ensureVisible(find.byKey(const Key('scan-page-pictures')));
    await tester.tap(find.byKey(const Key('scan-page-pictures')));
    await _pumpFor(tester, 2);
    expect(_summary(tester), 'no page pictures');
    await tester.tap(find.byKey(const Key('scan-go')));
    await _pumpFor(tester);
    expect(engine.body('/api/jobs/scan')['page_pictures'], isFalse);
  });

  testWidgets('page pictures saved as off show in Settings and in the dialog', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page('')])..scanSettings = {'page_pictures': false};
    await _pump(tester, engine, section: 'settings');
    expect(find.text('at most 50 pages · no page pictures'), findsOneWidget);
    await tester.tap(find.text('Change and scan…'));
    await _pumpFor(tester);
    await tester.tap(find.byKey(const Key('scan-more')));
    await _pumpFor(tester, 2);
    CheckboxListTile box() => tester.widget(find.byKey(const Key('scan-page-pictures')));
    expect(box().value, isFalse);
    await tester.ensureVisible(find.byKey(const Key('scan-use-defaults')));
    await tester.tap(find.byKey(const Key('scan-use-defaults')));
    await _pumpFor(tester, 2);
    expect(box().value, isTrue);
  });

  testWidgets('the scan dialog fits the smallest window with every line it can show', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page('')])..removed.add('${_base}calendar');
    await _pump(tester, engine);
    tester.view.physicalSize = const Size(960, 640);
    await _pumpFor(tester);
    await _openSettings(tester, more: true);
    await tester.enterText(find.byKey(const Key('scan-depth')), '-1');
    await tester.tap(find.byKey(const Key('scan-go')));
    await _pumpFor(tester);
    expect(find.text('Link depth must be 0 or more.'), findsOneWidget);
    expect(find.byKey(const Key('scan-use-defaults')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the scan dialog says removed pages are skipped', (tester) async {
    final engine = _Engine(scan: 'scan.json', pages: [_page('')])..removed.add('${_base}calendar');
    await _pump(tester, engine);
    await _openSettings(tester);
    expect(find.textContaining('The page you removed is skipped.'), findsOneWidget);
  });
}

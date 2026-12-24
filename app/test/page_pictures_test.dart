// The scan's page pictures on the project's screens and the projects screen
// (item 24, step 2).

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/page_screen.dart';
import 'package:fuzzmark_app/screens/page_thumb.dart';
import 'package:fuzzmark_app/screens/project_screen.dart';
import 'package:fuzzmark_app/screens/projects_screen.dart';
import 'package:fuzzmark_app/state/pages_view.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/recents.dart';
import 'package:fuzzmark_app/theme.dart';

import 'frame_helpers.dart';

const _path = '/work/site/project.json';
const _base = 'http://site.test/';

late Directory _dir;

Map<String, dynamic> _picture(String name, {num at = 1}) => {'path': '${_dir.path}/$name.png', 'at': at};

Map<String, dynamic> _page(String path,
        {String? title, int? fields, String? access, String? source, bool pictured = true}) =>
    {
      'url': '$_base$path',
      'depth': 0,
      'title': title,
      'error': null,
      'parent_url': null,
      'field_count': fields,
      'access': access,
      'source': source,
      'tests': <Object>[],
      'picture': pictured ? _picture('page') : null,
    };

Map<String, dynamic> _test(String name, List<String> pages) => {
      'path': 'tests/$name.json',
      'name': name,
      'kind': pages.length > 1 ? 'journey' : 'form',
      'journey': pages.length > 1,
      'pages': [for (final p in pages) '$_base$p'],
    };

class _Engine {
  List<Map<String, dynamic>> pages = [
    _page('', title: 'Home', fields: 0),
    _page('contact', title: 'Contact', fields: 4),
    _page('account', access: 'login-required', pictured: false),
    _page('spring', title: 'Spring box', fields: 1, source: 'added', pictured: false),
  ];
  List<Map<String, dynamic>> tests = [
    _test('contact-form', ['contact']),
    _test('tour', ['', 'contact', 'contact/thanks', 'spring', 'account']),
  ];
  List<Map<String, dynamic>> items = [];
  List<Map<String, dynamic>> ideas = [];
  List<Map<String, dynamic>> projects = [];

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient((request) async {
          final Object reply = switch (request.url.path) {
            '/api/projects/pages' => {'base_url': _base, 'pages': pages},
            '/api/projects/next' => {
                'items': items,
                'marks': {
                  '${_base}contact': ['untested-form'],
                },
                'tests': tests,
              },
            '/api/projects/journey-ideas' => {'ideas': ideas},
            '/api/projects/summaries' => {'projects': projects},
            _ => {'path': _path, 'name': 'site', 'base_url': _base},
          };
          return http.Response.bytes(utf8.encode(jsonEncode(reply)), 200);
        }),
      );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Lets pictures be read from disk, which fake time doesn't.
Future<void> _loadPictures(WidgetTester tester) async {
  for (var i = 0; i < 25; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
}

Future<void> _pump(WidgetTester tester, _Engine engine,
    {String section = 'overview', Size size = const Size(1400, 1400)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    key: UniqueKey(),
    overrides: [apiProvider.overrideWithValue(engine.api())],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: ProjectScreen(
        project: FuzzmarkProject.fromJson({
          'path': _path,
          'name': 'site',
          'base_url': _base,
          'scan': 'scan.json',
          'tests': [for (final t in engine.tests) t['path']],
        }),
        onClose: () {},
      ),
    ),
  ));
  await _settle(tester);
  if (section != 'overview') await openSection(tester, section);
}

PagePicture? _pictureIn(WidgetTester tester, Finder within) =>
    tester.widget<PageThumb>(find.descendant(of: within, matching: find.byType(PageThumb)).first).picture;

IconData _iconIn(WidgetTester tester, Finder within) =>
    tester.widget<PageThumb>(find.descendant(of: within, matching: find.byType(PageThumb)).first).icon;

void main() {
  setUpAll(() async {
    _dir = await Directory.systemTemp.createTemp('fuzzmark-pictures-');
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const Color(0xFF00AA00), BlendMode.src);
    final image = await recorder.endRecording().toImage(64, 36);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('${_dir.path}/page.png').writeAsBytes(png!.buffer.asUint8List());
  });
  tearDownAll(() => _dir.delete(recursive: true));
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a picture shows, and a missing or absent one is a placeholder', (tester) async {
    Widget thumb(PagePicture? p) => MaterialApp(
        theme: buildLightTheme(), home: Center(child: PageThumb(picture: p, width: 64)));
    final placeholder = find.byKey(const ValueKey('page-placeholder'));
    await tester.pumpWidget(thumb(PagePicture(path: '${_dir.path}/page.png', at: 1)));
    await _loadPictures(tester);
    expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
    expect(placeholder, findsNothing);
    expect(tester.getSize(find.byType(PageThumb)), const Size(64, 36));

    await tester.pumpWidget(thumb(PagePicture(path: '${_dir.path}/gone.png', at: 1)));
    await _loadPictures(tester);
    expect(placeholder, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(thumb(null));
    expect(placeholder, findsOneWidget);
  });

  test('a re-scan\'s picture is not the old one from the cache', () {
    PagePictureImage image(double at) => PagePictureImage(PagePicture(path: '/a.jpg', at: at));
    expect(image(1), image(1));
    expect(image(1), isNot(image(2)));
  });

  testWidgets('each tree row has a small picture, larger under the pointer', (tester) async {
    await _pump(tester, _Engine(), section: 'pages');
    final peeks = find.byType(PagePeek);
    expect(peeks, findsNWidgets(4));
    expect(_pictureIn(tester, peeks.at(0))!.path, endsWith('page.png'));
    expect(_pictureIn(tester, peeks.at(2)), isNull);
    expect(_iconIn(tester, peeks.at(2)), Icons.lock_outline);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(peeks.at(1)));
    await tester.pump(const Duration(milliseconds: 400));
    await _settle(tester);
    final large = find.byKey(const ValueKey('page-peek'));
    expect(large, findsOneWidget);
    expect(tester.getSize(large).width, 400);
    await mouse.moveTo(Offset.zero);
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester);
    expect(large, findsNothing);
    await tester.tap(peeks.at(1));
    await _settle(tester);
    expect(find.byType(PageScreen), findsOneWidget);
  });

  testWidgets('the grid has a card per page, and the choice is remembered', (tester) async {
    await _pump(tester, _Engine(), section: 'pages');
    expect(find.byKey(const Key('pages-grid')), findsNothing);
    await tester.tap(find.text('Grid'));
    await _settle(tester);
    expect(find.byKey(const Key('pages-grid')), findsOneWidget);
    Finder inCard(String path, Finder f) =>
        find.descendant(of: find.byKey(Key('page-card-$_base$path')), matching: f);
    expect(inCard('contact', find.text('Contact')), findsOneWidget);
    expect(inCard('contact', find.text('/contact')), findsOneWidget);
    expect(inCard('contact', find.text('4 fields')), findsOneWidget);
    expect(inCard('contact', find.byKey(const Key('mark-untested-form-${_base}contact'))), findsOneWidget);
    expect(inCard('spring', find.text('added')), findsOneWidget);
    expect(inCard('account', find.text('needs a login')), findsOneWidget);
    expect(_iconIn(tester, find.byKey(const Key('page-card-${_base}account'))), Icons.lock_outline);
    final first = tester.getTopLeft(find.byKey(const Key('page-card-$_base')));
    expect(tester.getTopLeft(find.byKey(const Key('page-card-${_base}spring'))).dy, first.dy,
        reason: 'four to a row');

    await _pump(tester, _Engine(), section: 'pages');
    expect(find.byKey(const Key('pages-grid')), findsOneWidget);
    await tester.tap(inCard('contact', find.text('Contact')));
    await _settle(tester);
    expect(find.byType(PageScreen), findsOneWidget);

    await _pump(tester, _Engine(), section: 'pages');
    await tester.tap(find.text('Tree'));
    await _settle(tester);
    expect((await SharedPreferences.getInstance()).getString(PagesViewController.key), 'tree');
    expect(find.byKey(const Key('pages-grid')), findsNothing);
  });

  testWidgets('tests show the pages they go through, in order', (tester) async {
    await _pump(tester, _Engine());
    expect(find.text('Pages it visits'), findsOneWidget);
    final tour = find.byKey(const Key('test-tests/tour.json'));
    final peeks = find.descendant(of: tour, matching: find.byType(PagePeek));
    expect(tester.widgetList<PagePeek>(peeks).map((p) => p.url),
        [_base, '${_base}contact', '${_base}contact/thanks']);
    expect(tester.getCenter(peeks.at(0)).dx, lessThan(tester.getCenter(peeks.at(1)).dx));
    expect(_pictureIn(tester, peeks.at(2)), isNull, reason: 'the scan has no thanks page');
    expect(find.descendant(of: tour, matching: find.text('+2')), findsOneWidget);
    final form = find.byKey(const Key('test-tests/contact-form.json'));
    expect(find.descendant(of: form, matching: find.byType(PagePeek)), findsOneWidget);
    expect(find.descendant(of: form, matching: find.byIcon(Icons.arrow_forward)), findsNothing);
  });

  testWidgets('in the smallest window the pages go under the test\'s name', (tester) async {
    await _pump(tester, _Engine(), size: const Size(960, 640));
    expect(find.text('Pages it visits'), findsNothing);
    final tour = find.byKey(const Key('test-tests/tour.json'));
    expect(find.descendant(of: tour, matching: find.byType(PagePeek)), findsNWidgets(3));
    expect(tester.takeException(), isNull);
    await openSection(tester, 'pages');
    await tester.tap(find.text('Grid'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Next up and journey ideas show the picture of their page', (tester) async {
    final engine = _Engine()
      ..items = [
        {'kind': 'findings', 'title': '1 finding in tour', 'test': 'tests/tour.json', 'action': 'open-report'},
        {'kind': 'untested-form', 'title': 'No test', 'page': '${_base}contact', 'pages': 1, 'action': 'test-form'},
        {'kind': 'login', 'title': '/account needs a login', 'pages': ['${_base}account'], 'action': 'log-in'},
      ]
      ..ideas = [
        for (final page in ['contact', 'spring'])
          {
            'kind': 'form',
            'title': 'Home › $page',
            'name': page,
            'page': '$_base$page',
            'then': 'test-form',
            'steps': <Object>[],
          },
      ];
    await _pump(tester, engine);
    for (final (i, pictured) in [true, true, false].indexed) {
      expect(_pictureIn(tester, find.byKey(Key('next-item-$i'))) != null, pictured, reason: 'item $i');
    }
    expect(_iconIn(tester, find.byKey(const Key('next-item-2'))), Icons.lock_outline);
    expect(_pictureIn(tester, find.byKey(const Key('idea-contact'))), isNotNull);
    expect(_pictureIn(tester, find.byKey(const Key('idea-spring'))), isNull);
  });

  testWidgets('recent projects show their home page', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final recents = await RecentProjects.load();
    await recents.add('/work/bare/project.json');
    await recents.add(_path);
    final engine = _Engine()
      ..projects = [
        {'path': _path, 'name': 'site', 'base_url': _base, 'tests': 1, 'picture': _picture('page')},
        {'path': '/work/bare/project.json', 'name': 'bare', 'base_url': _base, 'tests': 0},
      ];
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiProvider.overrideWithValue(engine.api()),
        recentsProvider.overrideWithValue(recents),
        projectsRootProvider.overrideWithValue(''),
      ],
      child: MaterialApp(theme: buildLightTheme(), home: ProjectsScreen(onOpen: (_) {})),
    ));
    await _settle(tester);
    expect(_pictureIn(tester, find.byKey(const ValueKey('recent-$_path'))), isNotNull);
    expect(_pictureIn(tester, find.byKey(const ValueKey('recent-/work/bare/project.json'))), isNull);
  });
}

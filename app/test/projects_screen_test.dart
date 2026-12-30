import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/project_screen.dart';
import 'package:fuzzmark_app/screens/projects_screen.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/recents.dart';
import 'package:fuzzmark_app/theme.dart';

import 'frame_helpers.dart';

const _made = '/home/me/Fuzzmark/shop.test/project.json';
const _old = '/work/shop/project.json';

Map<String, dynamic> _project(String path, {String name = 'shop.test'}) => {
      'path': path,
      'name': name,
      'base_url': 'http://shop.test/',
      'resolved': {
        'environment': {'environment': 'local', 'host': 'shop.test', 'source': 'rule:dot-test'},
      },
    };

/// Answers like the engine and records what it was asked.
class _Engine {
  final calls = <(String, Map<String, dynamic>)>[];

  /// The scan's events; the test adds them, and the stream stays open.
  final scanEvents = StreamController<List<int>>();

  void push(Map<String, dynamic> event) =>
      scanEvents.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));

  /// What `/api/projects/start` answers: the project, and whether it is new.
  Map<String, dynamic> startReply = {..._project(_made), 'created': true};
  int startStatus = 200;

  int initStatus = 200;
  Map<String, dynamic>? initReply;

  /// The engine's unfinished jobs.
  List<Map<String, dynamic>> running = const [];

  List<Map<String, dynamic>> summaries = const [];

  Iterable<String> get paths => calls.map((c) => c.$1);

  Map<String, dynamic> body(String path) => calls.lastWhere((c) => c.$1 == path).$2;

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, bytes) async {
          final text = await bytes.bytesToString();
          final path = request.url.path;
          calls.add((path, text.isEmpty ? {} : jsonDecode(text) as Map<String, dynamic>));
          if (path == '/api/jobs/scan1/events') {
            return http.StreamedResponse(scanEvents.stream, 200);
          }
          final (int status, Object reply) = switch (path) {
            '/api/projects/start' => (startStatus, startReply),
            '/api/projects/init' => (initStatus, initReply ?? _project(_made)),
            '/api/jobs' => (200, {'jobs': running}),
            '/api/projects/summaries' => (200, {'projects': summaries}),
            '/api/jobs/scan' => (200, {'job_id': 'scan1', 'kind': 'scan'}),
            '/api/projects/settings' => (
                200,
                _project(_made, name: calls.last.$2['name'] as String? ?? 'shop.test'),
              ),
            _ => (404, {'error': 'not found'}),
          };
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode(reply))),
            status,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
}

Future<RecentProjects> _recents(List<String> paths) async {
  SharedPreferences.setMockInitialValues({'recent_projects': paths});
  return RecentProjects.load();
}

Future<void> _pumpFor(WidgetTester tester, [int frames = 10]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pumpProjects(
  WidgetTester tester,
  _Engine engine,
  RecentProjects recents, {
  void Function(FuzzmarkProject, bool)? onStart,
  void Function(FuzzmarkProject)? onOpen,
  String? root,
}) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      apiProvider.overrideWithValue(engine.api()),
      recentsProvider.overrideWithValue(recents),
      if (root != null) projectsRootProvider.overrideWithValue(root),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: ProjectsScreen(onOpen: onOpen ?? (_) {}, onStart: onStart),
    ),
  ));
  await _pumpFor(tester);
}

FilledButton _startButton(WidgetTester tester) =>
    tester.widget(find.byKey(const Key('start-go')));

void main() {
  group('startFolderFor', () {
    test('names the folder after the host, as the engine does', () {
      expect(startFolderFor(''), isNull);
      expect(startFolderFor('   '), isNull);
      expect(startFolderFor('fuzzmark-drupal.ddev.site'), 'fuzzmark-drupal.ddev.site');
      expect(startFolderFor('http://localhost:8000/x'), 'localhost-8000');
      expect(startFolderFor('HTTPS://Example.com:443/shop?x=1'), 'example.com');
      expect(startFolderFor('https://me@site.test'), 'site.test');
    });
  });

  testWidgets('the logo and the name head the home screen', (tester) async {
    await _pumpProjects(tester, _Engine(), await _recents(const []));
    final brand = find.byKey(const Key('home-brand'));
    expect(brand, findsOneWidget);
    expect(find.descendant(of: brand, matching: find.text('Fuzzmark')), findsOneWidget);
    final logo = tester.widget<Image>(find.descendant(of: brand, matching: find.byType(Image)));
    expect((logo.image as AssetImage).assetName, 'assets/logo.png');
    expect(find.bySemanticsLabel('Fuzzmark logo'), findsOneWidget);
  });

  testWidgets('Start is off until an address is typed, and the caption names the folder',
      (tester) async {
    final engine = _Engine();
    await _pumpProjects(tester, engine, await _recents(const []));
    expect(_startButton(tester).onPressed, isNull);
    expect(find.textContaining('Type the address of a site'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('start-url')), 'fuzzmark-drupal.ddev.site');
    await tester.pump();
    expect(_startButton(tester).onPressed, isNotNull);
    expect(find.textContaining('Creates ~/Fuzzmark/fuzzmark-drupal.ddev.site and scans it'),
        findsOneWidget);
    expect(find.textContaining('Name and folder can be changed later'), findsOneWidget);
  });

  testWidgets('a long projects folder is cut in the middle, with the whole path in a tooltip',
      (tester) async {
    const root = '/private/var/folders/xy/abcdefghijklmnopqrstuvwxyz/T/fuzzmark-it-6u8w5Y';
    await _pumpProjects(tester, _Engine(), await _recents(const []), root: root);
    final caption = tester.widget<Text>(find.byKey(const Key('start-caption'))).data!;
    expect(caption, isNot(contains(root)));
    expect(caption, contains('…/'));
    expect(caption, contains('/fuzzmark-it-6u8w5Y'));
    expect(find.byTooltip(root), findsOneWidget);
  });

  testWidgets('Start makes the project, remembers it, and asks for its first scan',
      (tester) async {
    final engine = _Engine();
    final recents = await _recents(const [_old]);
    engine.summaries = [
      {'path': _old, 'name': 'Old shop', 'base_url': 'http://old.test/', 'environment': 'local', 'tests': 3},
    ];
    (FuzzmarkProject, bool)? started;
    await _pumpProjects(tester, engine, recents, onStart: (p, created) => started = (p, created));

    await tester.enterText(find.byKey(const Key('start-url')), ' shop.test ');
    await tester.pump();
    await tester.tap(find.byKey(const Key('start-go')));
    await _pumpFor(tester);

    expect(engine.body('/api/projects/start'), {'url': 'shop.test', 'recent': [_old]});
    expect(started?.$1.path, _made);
    expect(started?.$2, isTrue);
    expect(recents.paths, [_made, _old]);
    expect(find.textContaining('already tests this site'), findsNothing);
  });

  testWidgets('Enter starts too, and a site with a project opens it with a note', (tester) async {
    final engine = _Engine()..startReply = {..._project(_old, name: 'Old shop'), 'created': false};
    (FuzzmarkProject, bool)? started;
    await _pumpProjects(tester, engine, await _recents(const [_old]),
        onStart: (p, created) => started = (p, created));

    await tester.enterText(find.byKey(const Key('start-url')), 'http://shop.test');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _pumpFor(tester);

    expect(started?.$1.name, 'Old shop');
    expect(started?.$2, isFalse);
    expect(find.text('Opened "Old shop", which already tests this site.'), findsOneWidget);
  });

  testWidgets('without onStart, Start opens the project as Open does', (tester) async {
    final engine = _Engine();
    FuzzmarkProject? opened;
    await _pumpProjects(tester, engine, await _recents(const []), onOpen: (p) => opened = p);
    await tester.enterText(find.byKey(const Key('start-url')), 'shop.test');
    await tester.pump();
    await tester.tap(find.byKey(const Key('start-go')));
    await _pumpFor(tester);
    expect(opened?.path, _made);
  });

  testWidgets('an address the engine refuses says why and opens nothing', (tester) async {
    final engine = _Engine()
      ..startStatus = 400
      ..startReply = {'error': 'Start takes an http:// or https:// address; use More options for any other'};
    var started = false;
    final recents = await _recents(const []);
    await _pumpProjects(tester, engine, recents, onStart: (_, _) => started = true);
    await tester.enterText(find.byKey(const Key('start-url')), 'ftp://shop.test');
    await tester.pump();
    await tester.tap(find.byKey(const Key('start-go')));
    await _pumpFor(tester);
    expect(started, isFalse);
    expect(recents.paths, isEmpty);
    final field = find.byKey(const Key('start-url'));
    expect(find.descendant(of: field, matching: find.textContaining('use More options for any other')),
        findsOneWidget, reason: 'the reason is under the field');
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    await tester.enterText(field, 'http://shop.test');
    await tester.pump();
    expect(find.textContaining('use More options for any other'), findsNothing);
  });

  testWidgets('Start scans a project of the site whose first scan found nothing', (tester) async {
    final engine = _Engine()
      ..startReply = {..._project(_old, name: 'Old shop'), 'created': false, 'scanned': false};
    bool? scan;
    await _pumpProjects(tester, engine, await _recents(const [_old]), onStart: (_, s) => scan = s);
    await tester.enterText(find.byKey(const Key('start-url')), 'http://shop.test');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _pumpFor(tester);
    expect(scan, isTrue);
  });

  testWidgets('recent projects show their site, when it was scanned, environment, and tests',
      (tester) async {
    final twoHoursAgo =
        DateTime.now().subtract(const Duration(hours: 2)).millisecondsSinceEpoch / 1000;
    final engine = _Engine()
      ..summaries = [
        {'path': _old, 'name': 'Old shop', 'base_url': 'http://old.test/', 'environment': 'local', 'tests': 3, 'scanned_at': twoHoursAgo},
        {'path': _made, 'name': 'New shop', 'base_url': 'http://new.test/', 'environment': 'local'},
        {'path': '/gone/blog/project.json', 'missing': true},
      ];
    await _pumpProjects(tester, engine, await _recents(const [_old, _made, '/gone/blog/project.json']));
    expect(engine.body('/api/projects/summaries'), {
      'paths': [_old, _made, '/gone/blog/project.json'],
    });
    expect(find.text('Old shop'), findsOneWidget);
    expect(find.text('http://old.test/'), findsOneWidget);
    expect(find.text(' · scanned 2 hours ago'), findsOneWidget);
    expect(find.text('http://new.test/'), findsOneWidget);
    expect(find.text(' · not scanned yet'), findsOneWidget);
    expect(find.text(_old), findsNothing, reason: 'the path is in the tooltip');
    expect(find.byTooltip(_old), findsOneWidget);
    expect(find.text('local   3 tests'), findsOneWidget);
    expect(find.text('blog'), findsOneWidget);
    expect(find.text('Not found: /gone/blog/project.json'), findsOneWidget);
  });

  testWidgets('Forget takes a project off the list at once, and Undo puts it back in its place',
      (tester) async {
    final recents = await _recents(['/a/project.json', '/b/project.json', '/c/project.json']);
    await _pumpProjects(tester, _Engine(), recents);
    await tester.tap(find.byTooltip('Forget').at(1));
    await _pumpFor(tester, 20);
    expect(recents.paths, ['/a/project.json', '/c/project.json']);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.text('Undo'));
    await _pumpFor(tester);
    expect(recents.paths, ['/a/project.json', '/b/project.json', '/c/project.json']);
    expect(find.byTooltip('Forget'), findsNWidgets(3));
  });

  testWidgets('More options makes a project in the usual folder and scans it', (tester) async {
    final engine = _Engine();
    final recents = await _recents(const []);
    (FuzzmarkProject, bool)? started;
    await _pumpProjects(tester, engine, recents, onStart: (p, scan) => started = (p, scan));
    await tester.enterText(find.byKey(const Key('start-url')), 'shop.test');
    await tester.pump();
    await tester.tap(find.byKey(const Key('more-options')));
    await _pumpFor(tester);
    expect(find.text('New project'), findsOneWidget);
    expect(find.text('~/Fuzzmark'), findsOneWidget);
    expect(find.text('Creates ~/Fuzzmark/shop.test and scans the site.'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('new-name')), 'My Shop');
    await tester.pump();
    expect(find.text('Creates ~/Fuzzmark/my-shop and scans the site.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('new-create')));
    await _pumpFor(tester);
    expect(engine.body('/api/projects/init'),
        {'path': '~/Fuzzmark/my-shop/project.json', 'name': 'My Shop', 'base_url': 'shop.test'});
    expect(started?.$1.path, _made);
    expect(started?.$2, isTrue);
    expect(recents.paths, [_made]);
  });

  testWidgets('a folder that is taken says so in the dialog, which stays', (tester) async {
    final engine = _Engine()
      ..initStatus = 400
      ..initReply = {'error': 'refusing to overwrite existing file: /home/me/Fuzzmark/shop/project.json'};
    await _pumpProjects(tester, engine, await _recents(const []));
    await tester.tap(find.byKey(const Key('more-options')));
    await _pumpFor(tester);
    await tester.tap(find.byKey(const Key('new-create')));
    await tester.pump();
    expect(find.text('Required'), findsNWidgets(2));
    await tester.enterText(find.byKey(const Key('new-name')), 'shop');
    await tester.enterText(find.byKey(const Key('new-address')), 'http://shop.test');
    await tester.tap(find.byKey(const Key('new-create')));
    await _pumpFor(tester);
    expect(find.text('There is already a project in /home/me/Fuzzmark/shop. Choose another name or folder.'),
        findsOneWidget);
    expect(find.text('New project'), findsOneWidget);
  });

  testWidgets('the smallest window fits a refusal, long recent projects, and the new-project dialog',
      (tester) async {
    const long = '/work/a-rather-long-folder-name-for-a-client/and-its-shop/project.json';
    final engine = _Engine()
      ..startStatus = 400
      ..startReply = {'error': 'not a web address: http://a very long thing that is not an address at all'}
      ..initStatus = 400
      ..initReply = {'error': 'refusing to overwrite existing file: $long'}
      ..summaries = [
        {
          'path': long,
          'name': 'staging.a-rather-long-client-name.example.com:8443',
          'base_url': 'https://staging.a-rather-long-client-name.example.com:8443/shop/',
          'environment': 'production',
          'tests': 12,
        },
      ];
    await _pumpProjects(tester, engine, await _recents(const [long]));
    tester.view.physicalSize = const Size(960, 640);
    await tester.enterText(find.byKey(const Key('start-url')), 'x y');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _pumpFor(tester);
    expect(find.textContaining('Not a web address'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const Key('more-options')));
    await _pumpFor(tester);
    await tester.tap(find.byKey(const Key('new-create')));
    await _pumpFor(tester);
    expect(find.byKey(const Key('new-error')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a scan still running is followed from its first page, not started again',
      (tester) async {
    final engine = _Engine()
      ..running = [
        {'job_id': 'run9', 'kind': 'run', 'state': 'running'},
        {'job_id': 'scan1', 'kind': 'scan', 'state': 'running', 'label': 'http://shop.test/'},
      ];
    engine.push({'event': 'page_found', 'url': 'http://shop.test/', 'depth': 0});
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiProvider.overrideWithValue(engine.api())],
      child: MaterialApp(
        theme: buildLightTheme(),
        home: ProjectScreen(
          project: FuzzmarkProject.fromJson(_project(_made)),
          onClose: () {},
          startScan: true,
        ),
      ),
    ));
    await _pumpFor(tester, 20);
    expect(find.text('Scanning… 1 page found'), findsOneWidget);
    expect(find.byKey(const Key('scan-stop')), findsOneWidget);
    expect(engine.paths, isNot(contains('/api/jobs/scan')));
  });

  testWidgets('a project made from a URL starts its scan on the project screen',
      (tester) async {
    final engine = _Engine();
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiProvider.overrideWithValue(engine.api())],
      child: MaterialApp(
        theme: buildLightTheme(),
        home: ProjectScreen(
          project: FuzzmarkProject.fromJson(_project(_made)),
          onClose: () {},
          startScan: true,
        ),
      ),
    ));
    await _pumpFor(tester, 20);
    expect(find.text('Scanning… 0 pages found'), findsOneWidget);
    expect(find.byKey(const Key('scan-stop')), findsOneWidget);
    final scan = engine.body('/api/jobs/scan');
    expect(scan['path'], _made);
    expect((scan['max_depth'], scan['max_pages']), (3, 50));
    expect(engine.paths.where((p) => p == '/api/jobs/scan'), hasLength(1));
  });

  testWidgets('project settings rename the project and say how to move its folder',
      (tester) async {
    final engine = _Engine();
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiProvider.overrideWithValue(engine.api())],
      child: MaterialApp(
        theme: buildLightTheme(),
        home: ProjectScreen(
          project: FuzzmarkProject.fromJson(_project(_made)),
          onClose: () {},
        ),
      ),
    ));
    await _pumpFor(tester);
    await openSection(tester, 'settings');
    await tester.tap(find.text('Edit'));
    await _pumpFor(tester);
    expect(find.textContaining('The project is in /home/me/Fuzzmark/shop.test. To move it'),
        findsOneWidget);
    await tester.enterText(find.byKey(const Key('settings-name')), '  The shop ');
    await tester.tap(find.text('Save'));
    await _pumpFor(tester);
    expect(engine.body('/api/projects/settings'), {'path': _made, 'name': 'The shop'});
    expect(find.text('The shop'), findsWidgets);
  });

  testWidgets('an opened project does not start a scan', (tester) async {
    final engine = _Engine();
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiProvider.overrideWithValue(engine.api())],
      child: MaterialApp(
        theme: buildLightTheme(),
        home: ProjectScreen(
          project: FuzzmarkProject.fromJson(_project(_made)),
          onClose: () {},
        ),
      ),
    ));
    await _pumpFor(tester, 20);
    expect(find.byKey(const Key('scan-status')), findsNothing);
    expect(engine.paths, isNot(contains('/api/jobs/scan')));
  });
}

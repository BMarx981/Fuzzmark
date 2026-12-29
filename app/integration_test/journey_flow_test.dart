// Drives the real app against a real engine from a typed URL to a saved and
// run journey: Start makes the project and scans it, Add a page adds the
// contact page no link reaches and a journey starts on it, the journey builder
// walks the engine's `/journey/` fixture pages (home, the scroll-loaded
// posts list, a post, and its comment form with a starter test), goes to the
// contact page and another post by their addresses and moves the post's
// group before the contact page's, Save and
// Run now run it, and the results show its pages. Needs no site: it serves
// the fixture pages itself with the engine's Python. Run from app/:
//
//   flutter test integration_test/journey_flow_test.dart -d macos \
//     --dart-define=FUZZMARK_BIN=$PWD/../engine/.venv/bin/fuzzmark
//
// With --dart-define=FUZZMARK_SITE=<url> it instead types that URL into
// Start and times the way to a first run: the scan, Next up's first form
// with no test, its starter test saved and run, which submits the form on
// the site; with no such form, a journey of the home page saved and run.
// FUZZMARK_SHOTS names a folder for screenshots of each screen.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'keep_in_front.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/main.dart';
import 'package:fuzzmark_app/screens/projects_screen.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/recents.dart';

import '../test/frame_helpers.dart';

const _bin = String.fromEnvironment('FUZZMARK_BIN');
const _shots = String.fromEnvironment('FUZZMARK_SHOTS');
const _site = String.fromEnvironment('FUZZMARK_SITE');
const _name = 'blog-journey';
const _alpha = 'a[href="/journey/posts/alpha"]';
const _firstRunLimit = Duration(minutes: 2);

/// Each test fails after this, rather than hanging the run.
const _testLimit = Timeout(Duration(minutes: 5));

var _phaseClock = Stopwatch();

/// Prints the phase the test reached and the time since it started, so a
/// test that stops shows where.
void _phase(String name) {
  debugPrint('journey-flow: ${(_phaseClock.elapsedMilliseconds / 1000).toStringAsFixed(1)}s $name');
}

final _root = GlobalKey();

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots.isEmpty) return;
  await tester.runAsync(() async {
    final boundary = _root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_shots).create(recursive: true);
    await File('$_shots/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

Future<void> _waitFor(WidgetTester tester, Finder finder,
    {int seconds = 60, bool gone = false}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (finder.evaluate().isEmpty != gone) {
    if (DateTime.now().isAfter(end)) {
      fail('timed out after ${seconds}s waiting for $finder${gone ? ' to go' : ''}');
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
}

/// Waits for the journey builder to finish a step and stand on [path].
Future<void> _at(WidgetTester tester, String path) async {
  await _waitFor(tester, find.byType(LinearProgressIndicator), gone: true);
  await _waitFor(tester, find.byKey(ValueKey('here-$path')));
}

String get _engineDir => File(_bin).absolute.parent.parent.parent.path;

Future<(Process, FuzzmarkApi)> _startEngine() async {
  final token = 'it-${DateTime.now().microsecondsSinceEpoch}';
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  final proc = await Process.start(
    _bin,
    ['serve', '--host', '127.0.0.1', '--port', '$port'],
    environment: {'FUZZMARK_ENGINE_TOKEN': token},
  );
  proc.stdout.drain<void>();
  proc.stderr.drain<void>();
  final api = FuzzmarkApi(baseUri: Uri.parse('http://127.0.0.1:$port'), token: token);
  for (var i = 0; i < 75; i++) {
    try {
      await api.health();
      return (proc, api);
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }
  proc.kill();
  throw StateError('fuzzmark serve did not answer on port $port');
}

/// Serves the engine's fixture pages with the engine's own Python, and
/// answers with the server and its base URL.
Future<(Process, String)> _startFixtures() async {
  final python = '${File(_bin).absolute.parent.path}/python';
  final proc = await Process.start(python, ['-m', 'tests.serve_fixtures'],
      workingDirectory: _engineDir);
  proc.stderr.drain<void>();
  final base = await proc.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .first
      .timeout(const Duration(seconds: 20));
  return (proc, base.trim());
}

/// Pumps the app on an engine, with no recent projects and Start making
/// projects in [root].
Future<void> _pumpApp(WidgetTester tester, FuzzmarkApi api, String root) async {
  SharedPreferences.setMockInitialValues({});
  final recents = (await tester.runAsync(RecentProjects.load))!;
  await tester.pumpWidget(RepaintBoundary(
    key: _root,
    child: ProviderScope(
      overrides: [
        recentsProvider.overrideWithValue(recents),
        apiProvider.overrideWithValue(api),
        engineBootProvider.overrideWith((ref) async {}),
        projectsRootProvider.overrideWithValue(root),
      ],
      child: const FuzzmarkApp(),
    ),
  ));
  await tester.pump();
}

/// Types [url] into Start and waits for the scan it starts to finish.
Future<void> _startAndScan(WidgetTester tester, String url) async {
  await _waitFor(tester, find.byKey(const Key('start-url')));
  await _shot(tester, '0-home');
  await tester.enterText(find.byKey(const Key('start-url')), url);
  await tester.pump();
  await _tap(tester, find.byKey(const Key('start-go')));
  await _waitFor(tester, find.text('Stop'), seconds: 30);
  await _shot(tester, '1-scanning');
  await _waitFor(tester, find.text('Stop'), gone: true, seconds: 300);
  await _settle(tester);
}

/// Waits for the run to finish.
Future<void> _runToEnd(WidgetTester tester, {int seconds = 300}) async {
  await _waitFor(tester, find.text('Run again'), seconds: seconds);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('from a typed URL to a saved and run journey', skip: _site.isNotEmpty,
      timeout: _testLimit, (tester) async {
    keepInFront();
    _phaseClock = Stopwatch()..start();
    _phase('starting the fixture server and engine');
    expect(_bin, isNotEmpty, reason: 'pass --dart-define=FUZZMARK_BIN=<path to fuzzmark>');
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final root = (await tester.runAsync(() => Directory.systemTemp.createTemp('fuzzmark-it-')))!;
    final (fixtures, base) = (await tester.runAsync(_startFixtures))!;
    final (proc, api) = (await tester.runAsync(_startEngine))!;
    addTearDown(() {
      api.close();
      proc.kill();
      fixtures.kill();
    });
    await _pumpApp(tester, api, root.path);
    final started = DateTime.now();

    // Start: the project is made in the root, named after the host, and
    // its scan fills the page tree.
    _phase('Start and scan');
    await _startAndScan(tester, '$base/journey/');
    final projectDir = Directory(root.path).listSync().whereType<Directory>().single;
    final projectPath = '${projectDir.path}/project.json';
    final project = jsonDecode(File(projectPath).readAsStringSync()) as Map<String, dynamic>;
    expect(project['base_url'], '$base/journey/');
    expect(project['baselines'], 'baselines');
    await openSection(tester, 'pages');
    await _waitFor(tester, find.text('/journey/posts'));

    // Add a page: the contact page, which no page links to, joins the tree
    // tagged "added" and the project's start pages, and a journey can
    // start on it.
    final contact = '$base/journey/contact';
    _phase('Add a page');
    expect(find.text('/journey/contact'), findsNothing);
    await _tap(tester, find.byKey(const Key('add-page')));
    await _waitFor(tester, find.byKey(const Key('add-page-url')));
    await tester.enterText(find.byKey(const Key('add-page-url')), '/journey/contact');
    await tester.pump();
    await _tap(tester, find.byKey(const Key('add-page-go')));
    await _waitFor(tester, find.byKey(Key('source-added-$contact')), seconds: 60);
    await _waitFor(tester, find.byKey(const Key('scan-status')), gone: true);
    final withContact = jsonDecode(File(projectPath).readAsStringSync()) as Map<String, dynamic>;
    expect(withContact['start_pages'], [contact]);
    await _shot(tester, '1b-added-page');
    _phase('a journey from the added page');
    await _tap(tester, find.text('/journey/contact'));
    await _waitFor(tester, find.text('Start a journey here'));
    await _tap(tester, find.text('Start a journey here'));
    await _at(tester, '/journey/contact');
    await goBack(tester);
    await _waitFor(tester, find.byKey(const ValueKey('here-/journey/contact')), gone: true);
    await _settle(tester);
    await goBack(tester);
    await _waitFor(tester, find.text('Start a journey here'), gone: true);
    await _settle(tester);

    // The builder: home, the posts link, the whole list, the first post
    // as this item, and its comment form with a starter test. Each new
    // page gets its capture; one more keeps the list once it is all shown.
    _phase('the journey builder');
    await openSection(tester, 'overview');
    await _tap(tester, find.text('New journey'));
    await _at(tester, '/journey/');
    await tester.enterText(find.widgetWithText(TextField, 'Journey name'), _name);
    await tester.pump();
    await _tap(tester, find.byKey(const ValueKey('outline-#read-posts')));
    await _at(tester, '/journey/posts');
    await _tap(tester, find.byKey(const Key('add-Scroll')));
    await _at(tester, '/journey/posts');
    expect(find.text('LINKS AND BUTTONS (0)'), findsNothing);
    await _tap(tester, find.byKey(const Key('add-Capture')));
    await _tap(tester, find.byKey(const ValueKey('outline-$_alpha')));
    await _waitFor(tester, find.text('This item, every run'));
    await _tap(tester, find.widgetWithText(FilledButton, 'Click'));
    await _at(tester, '/journey/posts/alpha');
    _phase('Test this form');
    await _tap(tester, find.byKey(const Key('add-Test this form')));
    await _waitFor(tester, find.byKey(const Key('test-form-go')));
    await _shot(tester, '2-test-this-form');
    await _tap(tester, find.byKey(const Key('test-form-go')));
    await _at(tester, '/journey/posts/alpha/comment');
    await _shot(tester, '3-journey');

    // A recording replays the journey so far in a browser window and
    // records from where it ends; stopping it at once adds nothing.
    // The four pages are in the filmstrip, and an earlier one shows with
    // the link the journey leaves it by.
    _phase('the filmstrip');
    expect(find.byKey(const ValueKey('journey-page-4')), findsOneWidget);
    expect(find.byKey(const ValueKey('journey-page-5')), findsNothing);
    await _tap(tester, find.byKey(const ValueKey('journey-page-2')));
    await _waitFor(tester, find.byKey(const Key('show-last-page')));
    await _settle(tester);
    await _shot(tester, '3a-earlier-page');
    await _tap(tester, find.byKey(const Key('show-last-page')));
    await _tap(tester, find.byKey(const Key('steps-toggle')));
    await _settle(tester);
    _phase('record in a browser');
    String here() =>
        tester.widget<Text>(find.textContaining('> you are here (/journey/posts/alpha/comment)')).data!;
    final before = here();
    await _tap(tester, find.byKey(const Key('record')));
    await _waitFor(tester, find.text('Recording in the browser window'), seconds: 90);
    expect(find.textContaining('> recording (/journey/posts/alpha/comment)'), findsOneWidget);
    await _shot(tester, '3b-recording');
    await _tap(tester, find.byKey(const Key('stop-recording')));
    await _waitFor(tester, find.byKey(const Key('recording-panel')), gone: true, seconds: 30);
    await _at(tester, '/journey/posts/alpha/comment');
    expect(here(), before, reason: 'a recording stopped at once adds no steps');
    expect(find.byKey(const Key('record-note')), findsNothing);

    // Go to an address twice, each a group of its own; the last group moves
    // before the one before it, the journey replays in the new order, and
    // the captures keep their names.
    _phase('go to and move a group');
    Future<void> goTo(String path) async {
      await _tap(tester, find.byKey(const Key('add-Go to an address')));
      await _waitFor(tester, find.byKey(const Key('add-page-url')));
      await tester.enterText(find.byKey(const Key('add-page-url')), path);
      await tester.pump();
      await _tap(tester, find.byKey(const Key('add-page-go')));
      await _at(tester, path);
    }

    await goTo('/journey/contact');
    await goTo('/journey/posts/bravo');
    expect(find.byKey(const ValueKey('journey-page-6')), findsOneWidget);
    expect(find.byKey(const ValueKey('lock-2')), findsOneWidget, reason: 'a page reached by a click');
    await _tap(tester, find.byKey(const ValueKey('move-earlier-6')));
    await _at(tester, '/journey/contact');
    expect(
        find.descendant(of: find.byKey(const ValueKey('journey-page-5')), matching: find.text('/journey/posts/bravo')),
        findsOneWidget);
    expect(find.byKey(const Key('steps-list')), findsOneWidget);
    expect(find.text('A step no longer works. Edit or remove it, or undo, to go on.'), findsNothing);
    await _shot(tester, '3c-moved');

    _phase('save');
    await _tap(tester, find.widgetWithText(FilledButton, 'Save'));
    await _waitFor(tester, find.text('Run now'));
    final test = jsonDecode(File('${projectDir.path}/tests/$_name.json').readAsStringSync())
        as Map<String, dynamic>;
    final flow = (test['flow'] as List).cast<Map<String, dynamic>>();
    final captures = [for (final s in flow) if (s['kind'] == 'capture') s['name'] as String];
    expect(captures, [
      '$_name-1-journey',
      '$_name-2-posts',
      '$_name-3-posts',
      '$_name-4-alpha',
      '$_name-5-comment',
      '$_name-7-bravo',
      '$_name-6-contact',
    ]);
    expect([for (final s in flow) if (s['kind'] == 'visit') s['url']],
        ['$base/journey/', '$base/journey/posts/bravo', '$base/journey/contact']);
    expect(flow.where((s) => s['kind'] == 'scroll'), hasLength(1));
    expect(flow.firstWhere((s) => s['selector'] == _alpha)['action'], 'click');
    final variants = (test['variants'] as List?) ?? const [];
    expect(variants, isNotEmpty, reason: 'the starter test brings its variants');

    // Run now, then the results with the journey's pages.
    _phase('run');
    await _tap(tester, find.text('Run now'));
    await _runToEnd(tester);
    final firstRun = DateTime.now().difference(started);
    debugPrint('journey-flow: Start to a finished first run took ${firstRun.inSeconds}s');
    await _shot(tester, '4-run');
    _phase('results');
    await _waitFor(tester, find.byKey(const Key('review-changes')));
    await _waitFor(tester, find.text('Pages'));
    for (final name in captures) {
      expect(find.text(name), findsWidgets);
    }
    expect(find.textContaining('Stopped:'), findsNothing);
    await _shot(tester, '5-results');
    _phase('done');

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
  });

  testWidgets('Start on FUZZMARK_SITE reaches a first run within two minutes',
      skip: _site.isEmpty, timeout: _testLimit, (tester) async {
    keepInFront();
    _phaseClock = Stopwatch()..start();
    _phase('starting the engine');
    expect(_bin, isNotEmpty, reason: 'pass --dart-define=FUZZMARK_BIN=<path to fuzzmark>');
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final root = (await tester.runAsync(() => Directory.systemTemp.createTemp('fuzzmark-it-')))!;
    final (proc, api) = (await tester.runAsync(_startEngine))!;
    addTearDown(() {
      api.close();
      proc.kill();
    });
    await _pumpApp(tester, api, root.path);
    final started = DateTime.now();

    _phase('Start and scan');
    await _startAndScan(tester, _site);
    final scanned = DateTime.now().difference(started);
    _phase('Next up');
    await _waitFor(tester, find.byKey(const Key('next-up')));
    final form = find.ancestor(
      of: find.textContaining('has no test'),
      matching: find.byWidgetPredicate(
          (w) => w.key is Key && w.key.toString().contains('next-item-')),
    );
    final end = DateTime.now().add(const Duration(seconds: 10));
    while (form.evaluate().isEmpty && DateTime.now().isBefore(end)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
    }
    if (form.evaluate().isNotEmpty) {
      // A form no test submits: its starter test.
      final item = tester.widget(form.first).key.toString();
      final index = RegExp(r'next-item-(\d+)').firstMatch(item)!.group(1);
      debugPrint('journey-flow: Next up offers '
          '${tester.widget<Text>(find.descendant(of: form.first, matching: find.textContaining('has no test')).first).data}');
      await _tap(tester, find.byKey(Key('next-action-$index')));
      await _waitFor(tester, find.text('Save test'), seconds: 60);
      await _waitFor(tester, find.byType(LinearProgressIndicator), gone: true, seconds: 60);
      await _waitFor(tester, find.byType(CircularProgressIndicator), gone: true, seconds: 90);
      await _shot(tester, '2-starter');
      await _tap(tester, find.text('Save test'));
      await _settle(tester);
      await _tap(tester, find.widgetWithText(FilledButton, 'Save'));
    } else {
      // No form to test without a login: a journey of the home page.
      debugPrint('journey-flow: Next up offers no form; saving a journey of the home page');
      await _tap(tester, find.text('New journey'));
      await _waitFor(tester, find.byType(LinearProgressIndicator), gone: true, seconds: 60);
      await _waitFor(tester, find.text('You are here'));
      await _shot(tester, '2-journey');
      await _tap(tester, find.widgetWithText(FilledButton, 'Save'));
    }
    await _waitFor(tester, find.text('Run now'));
    _phase('run');
    await _tap(tester, find.text('Run now'));
    await _runToEnd(tester, seconds: 240);
    final firstRun = DateTime.now().difference(started);
    await _shot(tester, '3-run');
    debugPrint('journey-flow: $_site scanned in ${scanned.inSeconds}s; '
        'Start to a finished first run took ${firstRun.inSeconds}s');
    expect(firstRun, lessThan(_firstRunLimit));

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
  });
}

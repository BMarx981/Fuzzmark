// Drives the real app against a real engine and a local Drupal contact form:
// a test with a variant built from a suggestion chip, Run now, the live
// grid, and the report's grid with approval narrowed to one row. Run from
// app/ with the Drupal DDEV site up:
//
//   flutter test integration_test/variants_flow_test.dart -d macos \
//     --dart-define=FUZZMARK_BIN=$PWD/../engine/.venv/bin/fuzzmark
//
// FUZZMARK_SITE overrides the contact page URL, and FUZZMARK_SHOTS names a
// folder for screenshots of each screen. The control really sends a
// message, so Drupal's contact flood limit (5 an hour for an anonymous
// visitor) can make later runs rate-limited; the test allows for that.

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
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/recents.dart';

const _bin = String.fromEnvironment('FUZZMARK_BIN');
const _site = String.fromEnvironment(
  'FUZZMARK_SITE',
  defaultValue: 'http://fuzzmark-drupal.ddev.site/contact',
);
const _shots = String.fromEnvironment('FUZZMARK_SHOTS');
const _successText = 'Your message has been sent.';
const _name = 'variants-flow';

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
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
}

Finder _card(String selector) =>
    find.ancestor(of: find.text(selector), matching: find.byType(Column)).first;

Finder _input(String selector) =>
    find.descendant(of: _card(selector), matching: find.byType(TextField)).first;

/// The variant grid's rows, each keyed `grid-<id>`.
Finder _gridRows() => find.byWidgetPredicate((w) =>
    w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('grid-'));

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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a variant from a chip, Run now, the live grid, and the report grid',
      (tester) async {
    keepInFront();
    expect(_bin, isNotEmpty, reason: 'pass --dart-define=FUZZMARK_BIN=<path to fuzzmark>');
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('fuzzmark-it-')))!;
    final projectPath = '${dir.path}/project.json';
    File(projectPath).writeAsStringSync(jsonEncode({
      'name': _name,
      'base_url': _site,
      'scan': 'scan.json',
      'baselines': 'baselines',
      'success_text': _successText,
    }));
    File('${dir.path}/scan.json').writeAsStringSync(jsonEncode({
      'base_url': _site,
      'pages': [
        {
          'url': _site,
          'depth': 0,
          'title': 'Contact',
          'ctas': [
            {'selector': '#edit-submit', 'kind': 'button', 'label': 'Send message'},
          ],
        },
      ],
    }));

    final (proc, api) = (await tester.runAsync(_startEngine))!;
    addTearDown(() {
      api.close();
      proc.kill();
    });
    SharedPreferences.setMockInitialValues({'recent_projects': [projectPath]});
    final recents = (await tester.runAsync(RecentProjects.load))!;

    await tester.pumpWidget(RepaintBoundary(
      key: _root,
      child: ProviderScope(
        overrides: [
          recentsProvider.overrideWithValue(recents),
          apiProvider.overrideWithValue(api),
          engineBootProvider.overrideWith((ref) async {}),
        ],
        child: const FuzzmarkApp(),
      ),
    ));
    await tester.pump();

    await _waitFor(tester, find.text(projectPath));
    await _tap(tester, find.text(projectPath));

    // Test builder: known-good values are the control; a chip adds a variant.
    await _waitFor(tester, find.text('New test'));
    await _tap(tester, find.text('New test').first);
    final page = find.widgetWithText(ListTile, 'Contact');
    await _waitFor(tester, page);
    await _tap(tester, page);
    await _waitFor(tester, find.text('#edit-mail'));
    await _waitFor(tester, find.text('missing @'));
    for (final entry in {
      '#edit-name': 'Ada Lovelace',
      '#edit-mail': 'ada@example.com',
      '#edit-subject-0-value': 'Hello',
      '#edit-message-0-value': 'Just testing.',
    }.entries) {
      await tester.ensureVisible(_input(entry.key));
      await tester.enterText(_input(entry.key), entry.value);
      await tester.pump();
    }
    await _tap(tester, find.descendant(of: _card('#edit-mail'), matching: find.text('missing @')));
    await _settle(tester);
    expect(find.text('VARIANTS (1)'), findsOneWidget);
    expect(tester.widget<TextField>(_input('#edit-mail')).controller!.text, 'ada@example.com');
    await _tap(tester, find.text('Send message'));
    await _shot(tester, '1-builder');

    await _tap(tester, find.text('Save test'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Test name'), _name);
    await tester.enterText(
        find.widgetWithText(TextField, 'Wait after filling, in seconds (optional)'), '6');
    await _tap(tester, find.widgetWithText(FilledButton, 'Save'));
    await _waitFor(tester, find.text('Run now'));

    final test = jsonDecode(File('${dir.path}/tests/$_name.json').readAsStringSync())
        as Map<String, dynamic>;
    final variants = (test['variants'] as List).cast<Map<String, dynamic>>();
    expect(variants, hasLength(1));
    final variantId = variants.single['id'] as String;
    expect((variants.single['fill'] as Map)['#edit-mail'],
        {'value': 'not-an-email', 'expect': 'rejected'});
    final flow = (test['flow'] as List).cast<Map<String, dynamic>>();
    expect(flow.firstWhere((s) => s['selector'] == '#edit-mail'),
        {'kind': 'fill', 'selector': '#edit-mail', 'value': 'ada@example.com'});

    // Run now: the grid fills as the control and then the variant finish.
    await _tap(tester, find.text('Run now'));
    await _waitFor(tester, find.text('Variants'));
    expect(_gridRows(), findsNWidgets(2));
    await _shot(tester, '2-run-live');
    await _waitFor(tester, find.text('View report'), seconds: 180);
    expect(find.byKey(ValueKey('grid-$variantId')), findsOneWidget);
    expect(find.text('2 rows'), findsOneWidget);
    expect(find.textContaining('finding'), findsNothing);
    await _shot(tester, '3-run');

    // Report: the grid above the captures; one row picked narrows approval.
    await _tap(tester, find.text('View report'));
    await _waitFor(tester, find.text('Re-run'), gone: true);
    await _waitFor(tester, find.text('Variants'));
    expect(_gridRows(), findsNWidgets(2));
    expect(find.text('Approve 2'), findsOneWidget);
    await _tap(tester, find.descendant(
        of: find.byKey(ValueKey('grid-$variantId')), matching: find.byType(Checkbox)));
    await _settle(tester);
    expect(find.text('Approve 1'), findsOneWidget);
    await _shot(tester, '4-report');
    await _tap(tester, find.text('Approve 1'));
    await _waitFor(tester, find.text('Approved 1 capture'));

    final variantBaselines = Directory('${dir.path}/baselines/@$_name/$variantId');
    expect(variantBaselines.listSync().whereType<File>().map((f) => f.uri.pathSegments.last),
        ['$_name.png']);
    expect(File('${dir.path}/baselines/$_name.png').existsSync(), isFalse);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
  });
}

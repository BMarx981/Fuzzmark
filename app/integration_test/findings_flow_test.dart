// Drives the real app against a real engine and a local Drupal contact form:
// project settings, an expected outcome set from a suggestion chip, a run,
// and the results. Run from app/ with the Drupal DDEV site up:
//
//   flutter test integration_test/findings_flow_test.dart -d macos \
//     --dart-define=FUZZMARK_BIN=$PWD/../engine/.venv/bin/fuzzmark
//
// FUZZMARK_SITE overrides the contact page URL, and FUZZMARK_SHOTS names a
// folder for screenshots of each screen.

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

import '../test/frame_helpers.dart';

const _bin = String.fromEnvironment('FUZZMARK_BIN');
const _site = String.fromEnvironment(
  'FUZZMARK_SITE',
  defaultValue: 'http://fuzzmark-drupal.ddev.site/contact',
);
const _shots = String.fromEnvironment('FUZZMARK_SHOTS');
const _successText = 'Your message has been sent.';
const _sandbox = '*.hsforms.com/submissions/*/12345678/*';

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

/// Pumps real time until [finder] matches (or, with [gone], stops matching),
/// so engine jobs and route transitions can finish.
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

/// Pumps frames for a moment. A live app never settles while a cursor blinks,
/// so `pumpAndSettle` is not used.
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

/// The card around a field's selector text in the test builder.
Finder _card(String selector) =>
    find.ancestor(of: find.text(selector), matching: find.byType(Column)).first;

Finder _input(String selector) =>
    find.descendant(of: _card(selector), matching: find.byType(TextField)).first;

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

  testWidgets('settings, a chip expectation, a run, and the results', (tester) async {
    keepInFront();
    expect(_bin, isNotEmpty, reason: 'pass --dart-define=FUZZMARK_BIN=<path to fuzzmark>');
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('fuzzmark-it-')))!;
    final projectPath = '${dir.path}/project.json';
    File(projectPath).writeAsStringSync(jsonEncode({
      'name': 'findings-flow',
      'base_url': _site,
      'scan': 'scan.json',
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

    // Projects screen: open the project from recents.
    await _waitFor(tester, find.byKey(ValueKey('recent-$projectPath')));
    await _tap(tester, find.byKey(ValueKey('recent-$projectPath')));
    await _waitFor(tester, find.byKey(const Key('nav-settings')));
    await openSection(tester, 'settings');
    await _waitFor(tester, find.text('Success signal'));
    expect(find.textContaining('local · ${Uri.parse(_site).host} (worked out from its address)'), findsOneWidget);
    expect(find.text('None set: only the usual WordPress and Drupal signs count'), findsOneWidget);

    // Project settings: set the success text.
    await _tap(tester, find.text('Edit'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Text shown after a successful submit (optional)'), _successText);
    await _settle(tester);
    await _shot(tester, '1-settings');
    await _tap(tester, find.widgetWithText(FilledButton, 'Save'));
    await _waitFor(tester, find.text('text "$_successText"'));
    final saved = jsonDecode(File(projectPath).readAsStringSync()) as Map<String, dynamic>;
    expect(saved['success_text'], _successText);
    expect(saved.containsKey('environment'), isFalse);

    // Vendor sandboxes: the engine refuses a pattern that frees every
    // HubSpot account and the dialog shows why, then saves a pinned one.
    expect(find.text('None: requests to form services are blocked'), findsOneWidget);
    await _tap(tester, find.text('Edit sandboxes'));
    await _settle(tester);
    final patterns = find.widgetWithText(TextField, 'Sandbox patterns');
    await tester.enterText(patterns, 'api.hsforms.com');
    await _tap(tester, find.widgetWithText(FilledButton, 'Save'));
    await _waitFor(tester, find.textContaining('every HubSpot account'));
    await _shot(tester, '1b-sandboxes');
    await _tap(tester, patterns);
    await _settle(tester);
    await tester.enterText(patterns, _sandbox);
    await _settle(tester);
    await _tap(tester, find.widgetWithText(FilledButton, 'Save'));
    await _waitFor(tester, find.text('Sandbox patterns'), gone: true);
    expect(find.text(_sandbox), findsOneWidget);
    final withSandbox = jsonDecode(File(projectPath).readAsStringSync()) as Map<String, dynamic>;
    expect(withSandbox['vendor_sandboxes'], [_sandbox]);
    expect(withSandbox['success_text'], _successText);
    await _shot(tester, '2-project');

    // Test builder: known-good values, one fuzzed field, its expectation flipped.
    await openSection(tester, 'tests');
    await _tap(tester, find.text('New test'));
    final page = find.widgetWithText(ListTile, 'Contact');
    await _waitFor(tester, page);
    await _tap(tester, page);
    await _waitFor(tester, find.text('#edit-mail'));
    await _waitFor(tester, find.text('missing @'));
    for (final entry in {
      '#edit-name': 'Ada Lovelace',
      '#edit-subject-0-value': 'Hello',
      '#edit-message-0-value': 'Just testing.',
    }.entries) {
      await tester.ensureVisible(_input(entry.key));
      await tester.enterText(_input(entry.key), entry.value);
      await tester.pump();
    }
    // One value typed in: a chip would add it as a variant instead.
    await tester.ensureVisible(_input('#edit-mail'));
    await tester.enterText(_input('#edit-mail'), 'not-an-email');
    await tester.pump();
    final dropdown = find.descendant(of: _card('#edit-mail'), matching: find.byType(DropdownButton<String?>));
    await _tap(tester, dropdown);
    await _settle(tester);
    await tester.tap(find.text('accepted').last);
    await _settle(tester);
    await tester.ensureVisible(find.byKey(const Key('wait-after-filling')));
    await tester.enterText(find.byKey(const Key('wait-after-filling')), '6');
    await tester.pump();
    await _tap(tester, find.text('Send message'));
    await _tap(tester, find.text('Add check'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Text that should be visible'), _successText);
    await tester.pump();
    await _tap(tester, find.text('Bypass browser validation'));
    await _settle(tester);
    await _shot(tester, '3-builder');

    await _tap(tester, find.text('Save test'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Test name'), 'findings-flow');

    await _tap(tester, find.widgetWithText(FilledButton, 'Save'));
    await _waitFor(tester, find.text('Run now'));

    final test = jsonDecode(File('${dir.path}/tests/findings-flow.json').readAsStringSync())
        as Map<String, dynamic>;
    expect(test['novalidate'], isTrue);
    final flow = (test['flow'] as List).cast<Map<String, dynamic>>();
    expect(flow.firstWhere((s) => s['selector'] == '#edit-mail'),
        {'kind': 'fill', 'selector': '#edit-mail', 'value': 'not-an-email', 'expect': 'accepted'});

    // Run now: the server rejects the address the test says it should accept.
    await _tap(tester, find.text('Run now'));
    await _waitFor(tester, find.byKey(const Key('review-changes')), seconds: 120);

    // The finding, the failed check, and the environment.
    await _waitFor(tester, find.text('Expected outcomes'));
    expect(find.text('1 valid value rejected'), findsOneWidget);
    expect(find.text('rejected valid input'), findsOneWidget);
    expect(find.text('browser validation bypassed'), findsOneWidget);
    expect(find.textContaining(Uri.parse(_site).host), findsWidgets);
    // No baselines folder: approving makes one beside the project, and the
    // captures that did not pass start selected.
    expect(find.text('No baselines yet: approving saves them in baselines/ beside the project.'),
        findsOneWidget);
    expect(find.textContaining(RegExp(r'^Approve (all )?[1-9]')), findsOneWidget);
    final include = find.ancestor(
        of: find.text('Include in approval').first, matching: find.byType(Row)).first;
    expect(
        tester.widget<Checkbox>(find.descendant(of: include, matching: find.byType(Checkbox))).value,
        isTrue);
    await _shot(tester, '4-results');

    // Unmount while the engine is up: the results send their closing review state.
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
  });
}

// Drives the real app against a real engine and a fixture page that writes
// its input into innerHTML: a test with security payloads from the builder's
// chips, Run now with findings arriving live, and the report's security
// panel and grid verdicts. Needs no site. Run from app/:
//
//   flutter test integration_test/security_flow_test.dart -d macos \
//     --dart-define=FUZZMARK_BIN=$PWD/../engine/.venv/bin/fuzzmark
//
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
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/recents.dart';

const _bin = String.fromEnvironment('FUZZMARK_BIN');
const _shots = String.fromEnvironment('FUZZMARK_SHOTS');
const _name = 'security-flow';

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

/// The engine's `innerHTML` breakage fixture, found next to the engine binary.
String _fixtureUrl() {
  final engine = File(_bin).absolute.parent.parent.parent.path;
  return Uri.file('$engine/fixtures/security/inner-html.html').normalizePath().toString();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('security chips, findings live on the run screen, and the report verdicts',
      (tester) async {
    keepInFront();
    expect(_bin, isNotEmpty, reason: 'pass --dart-define=FUZZMARK_BIN=<path to fuzzmark>');
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final site = _fixtureUrl();
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('fuzzmark-it-')))!;
    final projectPath = '${dir.path}/project.json';
    File(projectPath).writeAsStringSync(jsonEncode({
      'name': _name,
      'base_url': site,
      'scan': 'scan.json',
      'baselines': 'baselines',
    }));
    File('${dir.path}/scan.json').writeAsStringSync(jsonEncode({
      'base_url': site,
      'pages': [
        {
          'url': site,
          'depth': 0,
          'title': 'innerHTML sink',
          'ctas': [
            {'selector': '#go', 'kind': 'button', 'label': 'Send'},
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

    // Builder: the security chips show their payload and the token.
    await _waitFor(tester, find.text('New test'));
    await _tap(tester, find.text('New test').first);
    final page = find.widgetWithText(ListTile, 'innerHTML sink');
    await _waitFor(tester, page);
    await _tap(tester, page);
    await _waitFor(tester, find.text('#q'));
    await _waitFor(tester, find.text('image onerror'));
    await tester.ensureVisible(_input('#q'));
    await tester.enterText(_input('#q'), 'Ada');
    await tester.pump();
    final chip = tester.widget<ActionChip>(find.widgetWithText(ActionChip, 'image onerror'));
    expect(chip.tooltip, contains('{fzm}'));
    expect(chip.tooltip, contains('becomes a token'));
    for (final label in ['image onerror', 'SQL quote break']) {
      await _tap(tester, find.descendant(of: _card('#q'), matching: find.text(label)));
      await _settle(tester);
    }
    expect(find.text('VARIANTS (2)'), findsOneWidget);
    expect(find.text('{fzm} becomes a token when the test runs'), findsNWidgets(2));
    await _tap(tester, find.text('Send'));
    await _shot(tester, '1-builder');

    await _tap(tester, find.text('Save test'));
    await _settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Test name'), _name);
    await _tap(tester, find.widgetWithText(FilledButton, 'Save'));
    await _waitFor(tester, find.text('Run now'));

    final test = jsonDecode(File('${dir.path}/tests/$_name.json').readAsStringSync())
        as Map<String, dynamic>;
    final variants = (test['variants'] as List).cast<Map<String, dynamic>>();
    final ids = [for (final v in variants) v['id'] as String];
    expect(ids, hasLength(2));
    final img = ids.firstWhere((id) => id.contains('image'));
    final sql = ids.firstWhere((id) => id.contains('sql'));
    expect(((variants.first['fill'] as Map)['#q'] as Map)['value'], contains('{fzm}'));

    // Run now: the finding arrives live; the payload row that found nothing
    // turns clean once the run is in.
    await _tap(tester, find.text('Run now'));
    await _waitFor(tester, find.text('Security findings'), seconds: 120);
    await _waitFor(tester, find.text('View report'), seconds: 120);
    expect(find.text('2 security findings'), findsOneWidget);
    expect(find.byKey(ValueKey('security-$img')), findsOneWidget);
    expect(find.byKey(ValueKey('security-$sql')), findsOneWidget);
    expect(find.byKey(const ValueKey('security-default')), findsNothing);
    expect(find.text('clean: no oracle fired'), findsOneWidget);
    await _shot(tester, '2-run');

    // Report: the security panel above the grid, the verdicts, the counts.
    await _tap(tester, find.text('View report'));
    await _waitFor(tester, find.text('Re-run'), gone: true);
    await _waitFor(tester, find.text('Variants'));
    expect(_gridRows(), findsNWidgets(3));
    expect(find.text('2 security findings'), findsOneWidget);
    expect(
        tester.getTopLeft(find.text('Security findings')).dy <
            tester.getTopLeft(find.text('Variants')).dy,
        isTrue);
    expect(find.text('script-executed'), findsWidgets);
    expect(find.text('markup-injected'), findsWidgets);
    expect(find.text('clean: no oracle fired 1'), findsOneWidget);
    await _shot(tester, '3-report');

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
  });
}

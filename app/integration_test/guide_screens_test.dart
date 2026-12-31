// Opens Help on every screen and checks it lands on that screen's section
// of the user guide, walking the real app against a real engine on a small
// made-up site the test serves itself (`guide_site.dart`): Start and its
// scan, the scan settings, Add a page, the login and project settings
// dialogs, Jump to, a page, its starter test with a security value added, a run, its
// results, an approval, a second run after the site changes and its capture
// viewer, a journey and a recording, and the projects screen with the
// project in its list. Run from app/:
//
//   flutter test integration_test/guide_screens_test.dart -d macos \
//     --dart-define=FUZZMARK_BIN=$PWD/../engine/.venv/bin/fuzzmark
//
// With --dart-define=FUZZMARK_SHOTS=<dir> it also saves each screen the
// guide shows, and the few it doesn't, at the size the guide uses them; add
// --dart-define=FUZZMARK_THEME=light for the guide's own pictures, which
// live in docs/images/guide/.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/help/help.dart';
import 'package:fuzzmark_app/main.dart';
import 'package:fuzzmark_app/screens/findings_panel.dart';
import 'package:fuzzmark_app/screens/diff_viewer.dart';
import 'package:fuzzmark_app/screens/jump_dialog.dart';
import 'package:fuzzmark_app/screens/page_thumb.dart';
import 'package:fuzzmark_app/screens/projects_screen.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/recents.dart';

import '../test/frame_helpers.dart';
import 'guide_site.dart';
import 'keep_in_front.dart';

const _bin = String.fromEnvironment('FUZZMARK_BIN');
const _shots = String.fromEnvironment('FUZZMARK_SHOTS');
const _window = Size(1280, 820);

var _clock = Stopwatch();

void _phase(String name) {
  debugPrint('guide-screens: ${(_clock.elapsedMilliseconds / 1000).toStringAsFixed(1)}s $name');
}

final _root = GlobalKey();

/// Saves the window, or only the part [crop] covers with a margin, as
/// `<name>.png` in FUZZMARK_SHOTS.
Future<void> _shot(WidgetTester tester, String name,
    {Finder? crop, Rect? rect, double margin = 12}) async {
  if (_shots.isEmpty) return;
  await _settle(tester);
  Rect? area = rect;
  if (crop != null) {
    area = tester.getRect(crop.first).inflate(margin).intersect(Offset.zero & _window);
  }
  await tester.runAsync(() async {
    final boundary = _root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    var image = await boundary.toImage(pixelRatio: 1);
    if (area != null) {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawImageRect(
          image, area, Offset.zero & area.size, Paint()..filterQuality = FilterQuality.none);
      image = await recorder
          .endRecording()
          .toImage(area.width.round(), area.height.round());
    }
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
      if (_shots.isNotEmpty) await _shot(tester, 'timed-out');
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

Future<void> _back(WidgetTester tester) async {
  await goBack(tester);
  await _settle(tester);
}

/// Waits for the journey builder to finish a step and stand on [path].
Future<void> _at(WidgetTester tester, String path) async {
  await _waitFor(tester, find.byType(LinearProgressIndicator), gone: true);
  await _waitFor(tester, find.byKey(ValueKey('here-$path')));
}

/// Scrolls the screen's main list until [finder] is built and in view.
Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isNotEmpty) return;
  final lists = find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down);
  final main = lists.evaluate().toList()
    ..sort((a, b) => (b.size!.height * b.size!.width).compareTo(a.size!.height * a.size!.width));
  await tester.scrollUntilVisible(finder, 400,
      scrollable: find.byElementPredicate((e) => e == main.first));
  await _settle(tester);
}

/// A dialog's card, without the screen around it.
Finder _card(Type dialog) =>
    find.descendant(of: find.byType(dialog), matching: find.byType(Material)).first;

/// Takes a step in the journey builder, answering "this item" when the
/// link is an item in a list.
Future<void> _walk(WidgetTester tester, Finder target) async {
  await _tap(tester, target);
  await _settle(tester);
  if (find.text('This item, every run').evaluate().isNotEmpty) {
    await _tap(tester, find.widgetWithText(FilledButton, 'Click'));
  }
}

Finder get _panel => find.byKey(const ValueKey('help-panel'));

/// Opens Help from the screen on view and checks the panel shows [topic]'s
/// heading at its top; [shot] saves the window with the panel open.
Future<void> _helpAt(WidgetTester tester, HelpTopic topic, {String? shot}) async {
  await _tap(tester, find.byKey(const ValueKey('help-button')).last);
  await _waitFor(tester, _panel);
  final heading = find.descendant(
      of: _panel, matching: find.text(topic.heading, findRichText: true));
  await _waitFor(tester, heading);
  await _settle(tester);
  final top = tester.getRect(_panel).top;
  final at = tester.getRect(heading.first).top;
  expect(at - top, inInclusiveRange(40, 140),
      reason: 'Help opens at "${topic.heading}"');
  if (shot != null) await _shot(tester, shot);
  await _tap(tester, find.byKey(const ValueKey('help-close')));
  await _waitFor(tester, _panel, gone: true);
}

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

  testWidgets('Help opens at each screen\'s section of the guide',
      timeout: const Timeout(Duration(minutes: 15)), (tester) async {
    _clock = Stopwatch()..start();
    expect(_bin, isNotEmpty, reason: 'pass --dart-define=FUZZMARK_BIN=<path to fuzzmark>');
    tester.view.physicalSize = _window;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final root = (await tester.runAsync(() => Directory.systemTemp.createTemp('fuzzmark-guide-')))!;
    final site = (await tester.runAsync(GuideSite.start))!;
    final (proc, api) = (await tester.runAsync(_startEngine))!;
    addTearDown(() {
      api.close();
      proc.kill();
      site.close();
    });
    SharedPreferences.setMockInitialValues({});
    final recents = (await tester.runAsync(RecentProjects.load))!;
    await tester.pumpWidget(RepaintBoundary(
      key: _root,
      child: ProviderScope(
        overrides: [
          recentsProvider.overrideWithValue(recents),
          apiProvider.overrideWithValue(api),
          engineBootProvider.overrideWith((ref) async {}),
          projectsRootProvider.overrideWithValue(root.path),
        ],
        child: const FuzzmarkApp(),
      ),
    ));
    await tester.pump();
    final base = site.base;
    keepInFront();

    _phase('projects');
    await _waitFor(tester, find.byKey(const Key('start-url')));
    await _helpAt(tester, HelpTopic.projects);
    await tester.enterText(find.byKey(const Key('start-url')), '$base/');
    await tester.pump();
    await _shot(tester, 'start');
    await _tap(tester, find.byKey(const Key('start-go')));
    await _waitFor(tester, find.text('Stop'), seconds: 30);
    await _shot(tester, 'scanning');
    await _waitFor(tester, find.text('Stop'), gone: true, seconds: 300);
    await _settle(tester);

    _phase('project');
    await _helpAt(tester, HelpTopic.project);

    await _tap(tester, find.text('Re-scan'));
    await _waitFor(tester, find.text('Scan the site'));
    await _tap(tester, find.text('More settings'));
    await _shot(tester, 'scan-settings', crop: _card(AlertDialog));
    await _tap(tester, find.text('Cancel'));
    await _settle(tester);

    _phase('add a page');
    await openSection(tester, 'pages');
    await _tap(tester, find.byKey(const Key('add-page')));
    await _waitFor(tester, find.byKey(const Key('add-page-url')));
    await tester.enterText(find.byKey(const Key('add-page-url')), '/spring');
    await tester.pump();
    await _shot(tester, 'add-page', crop: _card(AlertDialog));
    await _tap(tester, find.byKey(const Key('add-page-go')));
    await _waitFor(tester, find.byKey(Key('source-added-$base/spring')), seconds: 60);
    await _waitFor(tester, find.byKey(const Key('scan-status')), gone: true);
    await _settle(tester);
    await _shot(tester, 'pages');
    await openSection(tester, 'overview');
    await _helpAt(tester, HelpTopic.project, shot: 'help');

    _phase('login and settings');
    await openSection(tester, 'settings');
    await _tap(tester, find.text('Log in…'));
    await _waitFor(tester, find.text('Log in to the site'));
    await _shot(tester, 'login', crop: _card(AlertDialog));
    await _tap(tester, find.text('Cancel'));
    await _settle(tester);
    await _tap(tester, find.byKey(const Key('settings-edit')));
    await _waitFor(tester, find.text('Project settings'));
    await _shot(tester, 'project-settings', crop: _card(AlertDialog));
    await _tap(tester, find.text('Cancel'));
    await _settle(tester);

    _phase('journey builder');
    await openSection(tester, 'journeys');
    await _tap(tester, find.text('New journey'));
    await _at(tester, '/');
    await tester.enterText(find.widgetWithText(TextField, 'Journey name'), 'order-journey');
    await tester.pump();
    await _walk(tester, find.byKey(const ValueKey('outline-#see-menu')));
    await _at(tester, '/menu');
    await _walk(tester, find.text('Order for collection').last);
    await _at(tester, '/contact');
    await _helpAt(tester, HelpTopic.journeyBuilder);
    await _shot(tester, 'journey-builder');
    await _tap(tester, find.byKey(const Key('record')));
    await _waitFor(tester, find.text('Recording in the browser window'), seconds: 90);
    await _shot(tester, 'recording');
    await _tap(tester, find.byKey(const Key('stop-recording')));
    await _waitFor(tester, find.byKey(const Key('recording-panel')), gone: true, seconds: 30);
    await _at(tester, '/contact');
    // Two pages by their addresses, each a group its arrows move; undone
    // again, so the journey saves as before.
    for (final path in ['/spring', '/wholesale']) {
      await _tap(tester, find.byKey(const Key('add-Go to an address')));
      await _waitFor(tester, find.byKey(const Key('add-page-url')));
      await tester.enterText(find.byKey(const Key('add-page-url')), path);
      await tester.pump();
      await _tap(tester, find.byKey(const Key('add-page-go')));
      await _at(tester, path);
    }
    expect(find.byKey(const ValueKey('move-later-4')), findsOneWidget);
    await _shot(tester, 'journey-groups', crop: find.byKey(const Key('filmstrip')), margin: 8);
    for (final path in ['/spring', '/contact']) {
      await _tap(tester, find.text('Undo'));
      await _at(tester, path);
    }
    await _tap(tester, find.widgetWithText(FilledButton, 'Save'));
    await _waitFor(tester, find.text('Run now'));
    await _tap(tester, find.text('Back to project'));
    await _settle(tester);

    _phase('page');
    await openSection(tester, 'pages');
    await _tap(tester, find.text('/contact').first);
    await _waitFor(tester, find.text('Test this form'));
    await _helpAt(tester, HelpTopic.page);
    await _shot(tester, 'page', rect: const Rect.fromLTWH(0, 0, 1280, 500));
    await _tap(tester, find.byKey(const Key('page-picture-open')));
    await _waitFor(tester, find.byKey(const ValueKey('page-picture-large')));
    await _settle(tester);
    await _shot(tester, 'page-picture');
    await _tap(tester, find.byTooltip('Close'));
    await _settle(tester);

    _phase('test builder');
    await _tap(tester, find.text('Test this form'));
    await _waitFor(tester, find.text('Save test'), seconds: 60);
    await _waitFor(tester, find.textContaining('Save and run: '), seconds: 90);
    await _waitFor(tester, find.byType(CircularProgressIndicator), gone: true, seconds: 90);
    await _settle(tester);
    await _helpAt(tester, HelpTopic.testBuilder);
    await _shot(tester, 'test-builder');
    final script = find.widgetWithText(ActionChip, 'script tag');
    await _waitFor(tester, script);
    await _tap(tester, script.first);
    await _settle(tester);
    final variants = find.textContaining('VARIANTS (');
    await _scrollTo(tester, variants);
    await tester.ensureVisible(variants);
    await _settle(tester);
    await _shot(tester, 'test-builder-variants');

    await _tap(tester, find.text('Save test'));
    await _waitFor(tester, find.text('Test name'));
    await tester.enterText(find.widgetWithText(TextField, 'Test name'), 'contact-form');
    await tester.pump();
    await _shot(tester, 'save-test', crop: _card(AlertDialog));
    await _tap(tester, find.widgetWithText(FilledButton, 'Save'));
    await _waitFor(tester, find.text('Run now'));

    _phase('run');
    final review = find.byKey(const Key('review-changes'));
    await _tap(tester, find.text('Run now'));
    await _waitFor(tester, find.text('Cancel'), seconds: 30);
    await _helpAt(tester, HelpTopic.results);
    await _waitFor(tester, review, seconds: 400);
    await _settle(tester);
    await _shot(tester, 'results-first-run');
    await _tap(tester, find.byKey(const Key('approve-selected')));
    await _waitFor(tester, find.textContaining('Approved '), seconds: 60);
    await _waitFor(tester, review, gone: true, seconds: 60);
    await _settle(tester);

    _phase('second run, after the site changed');
    site.changed = true;
    await _waitFor(tester, find.textContaining('Approved '), gone: true, seconds: 30);
    await _tap(tester, find.widgetWithText(FilledButton, 'Run again'));
    await _waitFor(tester, find.text('Cancel'), seconds: 30);
    await _waitFor(tester, find.textContaining(RegExp(r'variants [3-9]/')), seconds: 120);
    await _shot(tester, 'running');
    await _waitFor(tester, review, seconds: 400);
    await _settle(tester);
    await _shot(tester, 'results');
    final security = find.byType(SecurityFindingsPanel);
    if (security.evaluate().isNotEmpty) {
      await tester.ensureVisible(security.first);
      await _shot(tester, 'security-findings', crop: security, margin: 0);
    }
    final outcomes = find.byType(FindingsPanel);
    await _scrollTo(tester, outcomes);
    if (outcomes.evaluate().isNotEmpty) {
      await tester.ensureVisible(outcomes.first);
      await _shot(tester, 'expected-outcomes', crop: outcomes);
    }

    _phase('jump to');
    await _tap(tester, find.byKey(const Key('jump-open')));
    await _waitFor(tester, find.byKey(const Key('jump-query')));
    await tester.enterText(find.byKey(const Key('jump-query')), 'contact');
    await _settle(tester);
    expect(find.byKey(const Key('jump-runs-tests/contact-form.json')), findsOneWidget);
    await _shot(tester, 'jump-to', crop: _card(JumpDialog));
    await tester.tapAt(const Offset(640, 700));
    await _waitFor(tester, find.byType(JumpDialog), gone: true);

    _phase('capture viewer');
    await _tap(tester, review);
    await _waitFor(tester, find.text('Side-by-side'));
    await _helpAt(tester, HelpTopic.capture);
    await _shot(tester, 'capture-side-by-side', crop: _card(Dialog));
    await _tap(tester, find.descendant(of: find.byType(SegmentedButton<DiffViewerMode>), matching: find.text('Slider')));
    await _shot(tester, 'capture-slider', crop: _card(Dialog));
    await _tap(tester, find.descendant(of: find.byType(SegmentedButton<DiffViewerMode>), matching: find.text('Diff')));
    await _shot(tester, 'capture-diff', crop: _card(Dialog));
    await _tap(tester, find.byTooltip('Close').last);
    await _settle(tester);

    _phase('projects again');
    await openSection(tester, 'overview');
    await _waitFor(tester, find.text('Review'));
    await _settle(tester);
    await _shot(tester, 'project');
    await openSection(tester, 'pages');
    await _tap(tester, find.text('Grid'));
    await _settle(tester);
    await _shot(tester, 'pages-grid');
    await _tap(tester, find.text('Tree'));
    await _settle(tester);
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byType(PagePeek).first));
    await _waitFor(tester, find.byKey(const ValueKey('page-peek')));
    await _settle(tester);
    await _shot(tester, 'pages-hover');
    await mouse.removePointer();
    await _settle(tester);
    for (final section in ['tests', 'journeys', 'runs', 'settings']) {
      await openSection(tester, section);
      await _shot(tester, section);
    }
    await openSection(tester, 'overview');
    await _back(tester);
    await _waitFor(tester, find.text('Recent projects'));
    await _shot(tester, 'projects');
    _phase('done');

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
  });
}

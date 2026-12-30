import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/page_strip.dart';
import 'package:fuzzmark_app/screens/results_screen.dart';
import 'package:fuzzmark_app/screens/variant_grid.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';
import 'package:fuzzmark_app/theme/fuzzmark_verdicts.dart';

const _site = 'http://site.test';

RunCapture _capture(String name, int step, String? url, {String? viewport, String? variant}) =>
    RunCapture(
      name: name,
      stepIndex: step,
      screenshotPath: '/run/$name.png',
      viewport: viewport,
      variant: variant,
      url: url,
    );

final _reportJson = {
  'report_dir': '/work/site/report',
  'baselines_dir': '/work/site/baselines',
  'report': {
    'test_name': 'blog-tour',
    'entries': [
      {'name': 'blog-tour-1-home', 'step_index': 1, 'capture_path': '/r/home.png', 'verdict': 'pass'},
      {'name': 'blog-tour-2-blog', 'step_index': 3, 'capture_path': '/r/blog.png', 'verdict': 'content-change'},
    ],
    'verdict_counts': {'pass': 1, 'content-change': 1},
    'stops': [
      {'step_index': 5, 'reason': 'nothing on the page matches a[href="/blog/a"]',
       'url': '$_site/blog', 'screenshot_path': '/r/stopped-step-5.png'},
    ],
    'strips': [
      {
        'viewport': null,
        'items': [
          {'kind': 'capture', 'name': 'blog-tour-1-home', 'step_index': 1, 'url': '$_site/',
           'verdict': 'pass', 'capture_path': '/r/home.png'},
          {'kind': 'capture', 'name': 'blog-tour-2-blog', 'step_index': 3, 'url': '$_site/blog',
           'verdict': 'content-change', 'capture_path': '/r/blog.png'},
          {'kind': 'stop', 'step_index': 5, 'reason': 'nothing on the page matches a[href="/blog/a"]',
           'url': '$_site/blog', 'screenshot_path': '/r/stopped-step-5.png'},
        ],
      },
    ],
  },
};

void main() {
  test('a run shows a strip only when its control crossed pages or stopped', () {
    expect(
        PageStrip.fromRun([_capture('a', 1, '$_site/x'), _capture('b', 3, '$_site/x#done')], const []),
        isEmpty);
    expect(PageStrip.fromRun([_capture('a', 1, null)], const []), isEmpty);

    final [strip] = PageStrip.fromRun([
      _capture('post', 6, '$_site/blog/a'),
      _capture('home', 1, '$_site/'),
      _capture('elsewhere', 2, '$_site/v', variant: 'v1'),
    ], const []);
    expect(strip.items.map((i) => (i.name, i.stepIndex, i.verdict)), [('home', 1, null), ('post', 6, null)]);

    final strips = PageStrip.fromRun([
      _capture('home', 1, '$_site/', viewport: 'desktop'),
      _capture('home', 1, '$_site/', viewport: 'phone'),
    ], const [
      RunStop(stepIndex: 2, reason: 'r', url: '$_site/', viewport: 'phone'),
      RunStop(stepIndex: 2, reason: 'r', url: '$_site/', viewport: 'desktop', variant: 'v1'),
    ]);
    expect(strips.map((s) => s.viewport), ['phone']);
    expect(strips.single.items.map((i) => i.isStop), [false, true]);
  });

  test('a result and a report parse stops, strips, and stop screenshots', () {
    final result = RunResult.fromJson({
      'run_dir': '/run',
      'result_path': '/run/result.json',
      'result': {
        'test_name': 't',
        'captures': [
          {'name': 'a', 'step_index': 1, 'screenshot_path': '/run/a.png', 'url': '$_site/'},
        ],
        'stops': [
          {'step_index': 2, 'reason': 'r', 'url': '$_site/', 'screenshot_path': '/s.png', 'variant': 'v'},
        ],
        'variants': [
          {'id': 'default', 'fill': {}, 'status': 'ran'},
          {'id': 'v', 'fill': {}, 'status': 'stopped', 'step_index': 2, 'reason': 'r', 'screenshot': '/s.png'},
        ],
      },
    });
    expect(result.captures.single.url, '$_site/');
    expect(result.stops.single.variant, 'v');
    expect(result.controlStopped, isFalse);
    expect(result.variants[1].screenshot, '/s.png');
    expect(result.variants[0].screenshot, isNull);

    final report = RunReport.fromJson(_reportJson);
    expect(report.stops.single.stepIndex, 5);
    expect(report.strips.single.items.map((i) => i.isStop), [false, false, true]);
    expect(report.strips.single.items.last.imagePath, '/r/stopped-step-5.png');
    expect(report.strips.single.items.first.imagePath, '/r/home.png');
    expect(
        VariantGridRow.fromJson({'id': 'v', 'status': 'stopped', 'stop_screenshot': '/s.png'}).stopScreenshot,
        '/s.png');
  });

  testWidgets('the strip names each page and verdict, and opens the page it stopped on', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(body: PageStripsPanel(strips: RunReport.fromJson(_reportJson).strips)),
    ));
    expect(find.text('Pages'), findsOneWidget);
    expect(find.text('step 1  /'), findsOneWidget);
    expect(find.text('step 3  /blog'), findsOneWidget);
    expect(find.text('pass'), findsOneWidget);
    expect(find.text('content changed'), findsOneWidget);
    final verdicts = FuzzVerdicts.light;
    for (final v in ['pass', 'content-change']) {
      final badge = find.ancestor(of: find.text(visualLabel(v)), matching: find.byType(VerdictBadge));
      final icon = tester.widget<Icon>(find.descendant(of: badge, matching: find.byType(Icon)));
      expect(icon.icon, verdicts.visual(v).icon);
      expect(icon.color, verdicts.visual(v).fg);
    }
    expect(find.text('Stopped: nothing on the page matches a[href="/blog/a"]'), findsOneWidget);
    await tester.tap(find.text('See the page it stopped on'));
    await tester.pumpAndSettle();
    expect(find.text('Step 5 stopped on /blog'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Step 5 stopped on /blog'), findsNothing);
  });

  testWidgets('a stopped grid row links to the page it stopped on', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(
        body: VariantGrid(rows: const [
          GridRowView(id: 'default', control: true, status: 'stopped', statusStep: 1,
              statusReason: 'nothing on the page matches #go', stopScreenshot: '/s.png'),
          GridRowView(id: 'v', control: false, status: 'skipped', statusReason: 'control-stopped'),
        ]),
      ),
    ));
    expect(find.text('stopped at step 1: nothing on the page matches #go'), findsOneWidget);
    expect(find.text('skipped: the control could not finish its flow'), findsOneWidget);
    await tester.ensureVisible(find.text('Page it stopped on'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Page it stopped on'));
    await tester.pumpAndSettle();
    expect(find.text('control stopped at step 1'), findsOneWidget);
  });

  testWidgets('the results screen shows the strip above the captures', (tester) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final api = FuzzmarkApi(
      baseUri: Uri.parse('http://engine'),
      client: MockClient((request) async => http.Response(
          jsonEncode(switch (request.url.path) {
            '/api/projects/tests/report' => _reportJson,
            '/api/projects/tests/last-run' => {
                'run_dir': '/run',
                'result_path': '/run/result.json',
                'result': {'test_name': 'blog-tour', 'captures': <Object>[]},
              },
            _ => <String, Object>{},
          }),
          200)),
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [apiProvider.overrideWithValue(api)],
      child: MaterialApp(
        theme: buildLightTheme(),
        home: ResultsScreen(
          project: FuzzmarkProject.fromJson({'path': '/work/site/project.json', 'name': 'site', 'base_url': '$_site/'}),
          testPath: 'tests/blog-tour.json',
          start: ResultsStart.latest,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Pages'), findsOneWidget);
    expect(find.text('Stopped: nothing on the page matches a[href="/blog/a"]'), findsOneWidget);
    expect(
        tester.getTopLeft(find.text('Pages')).dy < tester.getTopLeft(find.text('blog-tour-1-home').last).dy,
        isTrue);
  });
}

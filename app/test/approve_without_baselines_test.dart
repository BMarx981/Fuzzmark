import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/paths.dart';
import 'package:fuzzmark_app/screens/results_screen.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';

const _project = '/work/site/project.json';

/// A project that names no baselines folder until the first approval sets one.
class _Engine {
  String? baselines;
  final approvals = <Map<String, dynamic>>[];

  Map<String, dynamic> _report() => {
        'report_dir': '/work/site/reports/home',
        'index_path': '/work/site/reports/home/index.html',
        'baselines_dir': baselines,
        'report': {
          'test_name': 'home',
          'entries': [
            {
              'name': 'home',
              'step_index': 1,
              'capture_path': '/missing/home.png',
              'verdict': baselines == null ? 'no-baseline' : 'pass',
            },
          ],
          'verdict_counts': {baselines == null ? 'no-baseline' : 'pass': 1},
        },
      };

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, body) async {
          final text = await body.bytesToString();
          final path = request.url.path;
          Object reply = <String, dynamic>{};
          if (path == '/api/projects/tests/last-run') {
            reply = {
              'run_dir': '/work/site/runs/home',
              'result_path': '/work/site/runs/home/result.json',
              'result': {'test_name': 'home', 'captures': <Object>[]},
            };
          } else if (path == '/api/projects/tests/report') {
            reply = _report();
          } else if (path == '/api/projects/baselines/approve') {
            approvals.add(jsonDecode(text) as Map<String, dynamic>);
            final set = baselines == null;
            baselines = '/work/site/baselines';
            reply = {
              'test_name': 'home',
              'baselines_dir': baselines,
              'dry_run': false,
              'written': [
                {'capture_name': 'home', 'source_path': '/s.png', 'target_path': '/t.png', 'action': 'new'},
              ],
              'skipped': [],
              if (set) 'baselines_dir_set': 'baselines',
            };
          }
          return http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(reply))), 200,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }),
      );
}

void main() {
  testWidgets('a project with no baselines folder can approve, which makes one', (tester) async {
    tester.view.physicalSize = const Size(1600, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final engine = _Engine();
    await tester.pumpWidget(ProviderScope(
      overrides: [apiProvider.overrideWithValue(engine.api())],
      child: MaterialApp(
        theme: buildLightTheme(),
        home: ResultsScreen(
          project: FuzzmarkProject.fromJson(
              {'path': _project, 'name': 'site', 'base_url': 'https://site.test/'}),
          testPath: 'tests/home.json',
          start: ResultsStart.latest,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('No baselines yet: approving saves them in baselines/ beside the project.'),
        findsOneWidget);
    expect(find.byKey(const Key('first-run-note')), findsOneWidget,
        reason: 'a capture with no baseline says approving makes it one');
    expect(find.text('Baseline'), findsNothing, reason: 'no empty baseline box beside it');
    expect(find.text('1 capture with no baseline'), findsOneWidget);
    final approve = find.widgetWithText(OutlinedButton, 'Approve 1');
    expect(tester.widget<OutlinedButton>(approve).onPressed, isNotNull);

    await tester.tap(approve);
    await tester.pumpAndSettle();
    expect(engine.approvals.single['captures'], ['home']);
    expect(find.text('Approved 1 capture · saved in baselines/ beside the project'), findsOneWidget);
    final reveal = tester.widget<RevealPath>(find.byKey(const Key('reveal-baselines')));
    expect(reveal.path, '/work/site/baselines');
    expect(find.text('/work/site/baselines'), findsNothing);
  });
}

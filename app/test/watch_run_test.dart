import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/main.dart';
import 'package:fuzzmark_app/screens/project_screen.dart';
import 'package:fuzzmark_app/screens/projects_screen.dart';
import 'package:fuzzmark_app/screens/results_screen.dart';
import 'package:fuzzmark_app/state/agent_jobs.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/recents.dart';

import 'frame_helpers.dart';

const _bakery = '/work/bakery/project.json';
const _florist = '/work/florist/project.json';

Map<String, dynamic> _project(String path) => {
      'path': path,
      'name': path.split('/')[2],
      'base_url': 'http://${path.split('/')[2]}.test/',
      'tests': ['tests/order.json'],
    };

FuzzmarkApi _api() => FuzzmarkApi(
      baseUri: Uri.parse('http://engine'),
      client: MockClient((request) async {
        final body = request.body.isEmpty ? const {} : jsonDecode(request.body) as Map;
        return switch (request.url.path) {
          '/api/projects/load' => http.Response(jsonEncode(_project(body['path'] as String)), 200),
          '/api/projects/next' => http.Response('{"items": [], "more": 0, "marks": {}}', 200),
          '/api/projects/summaries' => http.Response('{"projects": []}', 200),
          final p when p.endsWith('/events') =>
            http.Response('data: ${jsonEncode({'event': 'cancelled'})}\n\n', 200),
          _ => http.Response('{"error": "no route"}', 404),
        };
      }),
    );

Future<void> _pumpFor(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// The app with a run of a [running] test that Claude started.
Future<void> _pump(WidgetTester tester, {required String running}) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({'recent_projects': [_bakery]});
  final recents = await RecentProjects.load();
  final job = JobSnapshot.fromJson({
    'job_id': 'job1',
    'kind': 'run',
    'state': 'running',
    'origin': 'agent',
    'label': 'order',
    'project': running,
    'test': 'tests/order.json',
  });
  await tester.pumpWidget(ProviderScope(
    overrides: [
      recentsProvider.overrideWithValue(recents),
      apiProvider.overrideWithValue(_api()),
      engineBootProvider.overrideWith((ref) async {}),
      agentJobsProvider.overrideWith((ref) => Stream.value([job])),
    ],
    child: const FuzzmarkApp(),
  ));
  await _pumpFor(tester);
}

Future<void> _watch(WidgetTester tester) async {
  await tester.tap(find.text('Watch'));
  await _pumpFor(tester);
  final run = tester.widget<ResultsScreen>(find.byType(ResultsScreen));
  expect((run.testPath, run.attachJobId), ('tests/order.json', 'job1'));
}

Finder get _projects => find.byType(ProjectScreen, skipOffstage: false);

void main() {
  testWidgets('from the projects screen, Watch opens the run in its project', (tester) async {
    await _pump(tester, running: _florist);
    await _watch(tester);
    expect(_projects, findsOneWidget);
    await goBack(tester);
    expect(find.byType(ResultsScreen), findsNothing);
    await goBack(tester);
    await _pumpFor(tester);
    expect(find.byType(ProjectsScreen), findsOneWidget);
  });

  testWidgets('in the run\'s own project, Watch opens it in the same frame', (tester) async {
    await _pump(tester, running: _bakery);
    await tester.tap(find.text(_bakery));
    await _pumpFor(tester);
    await _watch(tester);
    expect(_projects, findsOneWidget);
  });

  testWidgets('in another project, Watch opens on top, and going back finds it as it was',
      (tester) async {
    await _pump(tester, running: _florist);
    await tester.tap(find.text(_bakery));
    await _pumpFor(tester);
    await tester.tap(find.byKey(const Key('nav-journeys')));
    await _pumpFor(tester);
    await _watch(tester);
    expect(_projects, findsNWidgets(2));
    await goBack(tester);
    await _pumpFor(tester);
    await goBack(tester);
    await _pumpFor(tester);
    expect(_projects, findsOneWidget);
    expect(find.text('No journeys yet'), findsOneWidget);

    await _watch(tester);
    await tester.tap(find.byKey(const Key('crumb-projects')));
    await _pumpFor(tester);
    expect(_projects, findsNothing);
    expect(find.byType(ProjectsScreen), findsOneWidget);
  });
}

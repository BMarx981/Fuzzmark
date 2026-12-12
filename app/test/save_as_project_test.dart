import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/main.dart';
import 'package:fuzzmark_app/screens/scan_screen.dart';
import 'package:fuzzmark_app/state/agent_jobs.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/recents.dart';

const _old = {
  'path': '/work/old/project.json',
  'name': 'old shop',
  'base_url': 'http://old.test/',
};

/// Answers like the engine and keeps every call but the job polling.
class _Engine {
  _Engine({this.createFails = false});

  final bool createFails;
  final calls = <(String, Map<String, dynamic>)>[];

  Iterable<Map<String, dynamic>> sentTo(String path) =>
      calls.where((c) => c.$1 == path).map((c) => c.$2);

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient((request) async {
          final path = request.url.path;
          final body = request.body.isEmpty
              ? <String, dynamic>{}
              : jsonDecode(request.body) as Map<String, dynamic>;
          calls.add((path, body));
          switch (path) {
            case '/api/jobs/scan':
              return http.Response('{"job_id": "scan1", "kind": "scan"}', 200);
            case '/api/jobs/scan1/events':
              final event = {
                'event': 'finished',
                'result': {
                  'site_map': {
                    'base_url': 'http://old.test/',
                    'pages': [
                      {'url': 'http://old.test/', 'depth': 0, 'title': 'Old home'},
                    ],
                    'skipped': [],
                  },
                },
              };
              return http.Response('data: ${jsonEncode(event)}\n\n', 200);
            case '/api/projects/init':
              return createFails
                  ? http.Response('{"error": "project already exists"}', 400)
                  : http.Response(jsonEncode(body), 200);
            case '/api/projects/scan/save':
              return http.Response(jsonEncode({..._old, 'scan': 'scan.json'}), 200);
          }
          return http.Response(jsonEncode(_old), 200);
        }),
      );
}

/// Opens the old project's scan screen in the real app.
Future<RecentProjects> _openScan(WidgetTester tester, _Engine engine) async {
  tester.view.physicalSize = const Size(1200, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final recents = await RecentProjects.load();
  await recents.add(_old['path']!);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      recentsProvider.overrideWithValue(recents),
      apiProvider.overrideWithValue(engine.api()),
      engineBootProvider.overrideWith((ref) async {}),
      agentJobsProvider.overrideWith((ref) => const Stream.empty()),
    ],
    child: const FuzzmarkApp(),
  ));
  await tester.pumpAndSettle();
  await tester.tap(find.textContaining('/work/old').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Run scan'));
  await tester.pumpAndSettle();
  return recents;
}

/// Edits the base URL and fills in the save-as dialog.
Future<void> _saveAs(WidgetTester tester) async {
  await tester.enterText(
      find.widgetWithText(TextField, 'Base URL').first, 'http://new.test/');
  await tester.pump();
  await tester.tap(find.text('Save as new project…'));
  await tester.pumpAndSettle();
  await tester.enterText(find.widgetWithText(TextFormField, 'Name'), 'new shop');
  await tester.enterText(find.widgetWithText(TextFormField, 'Parent folder'), '/work');
  await tester.enterText(find.widgetWithText(TextFormField, 'New folder name'), 'new');
  await tester.tap(find.text('Create'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the new project opens, and its scan is its own', (tester) async {
    final engine = _Engine();
    final recents = await _openScan(tester, engine);
    await _saveAs(tester);

    expect(find.byType(ScanScreen), findsNothing);
    expect(find.text('new shop'), findsOneWidget);
    expect(find.text('old shop'), findsNothing);
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('/work/new/project.json'), findsOneWidget);
    expect(find.textContaining('Created "new shop"'), findsOneWidget);
    expect(recents.paths.first, '/work/new/project.json');

    await tester.tap(find.text('Run scan'));
    await tester.pumpAndSettle();
    expect(find.text('http://new.test/'), findsOneWidget);
    await tester.tap(find.text('Start scan').first);
    await tester.pumpAndSettle();
    expect(engine.sentTo('/api/jobs/scan').single['path'], '/work/new/project.json');
    expect(engine.sentTo('/api/projects/base_url'), isEmpty);
  });

  testWidgets('an unsaved scan can be saved to the old project first', (tester) async {
    final engine = _Engine();
    await _openScan(tester, engine);
    await tester.tap(find.text('Start scan').first);
    await tester.pumpAndSettle();
    await _saveAs(tester);
    expect(engine.sentTo('/api/projects/init'), isEmpty);

    await tester.tap(find.text('Save 1 page'));
    await tester.pumpAndSettle();
    expect(engine.sentTo('/api/projects/scan/save').single['path'], _old['path']);
    expect(find.text('new shop'), findsOneWidget);
    expect(find.text('No pages yet'), findsOneWidget);
  });

  testWidgets('staying with an unsaved scan creates nothing', (tester) async {
    final engine = _Engine();
    await _openScan(tester, engine);
    await tester.tap(find.text('Start scan').first);
    await tester.pumpAndSettle();
    await _saveAs(tester);
    await tester.tap(find.text('Stay'));
    await tester.pumpAndSettle();
    expect(engine.sentTo('/api/projects/init'), isEmpty);
    expect(find.byType(ScanScreen), findsOneWidget);
    expect(find.text('Old home'), findsOneWidget);
  });

  testWidgets('a project that cannot be created says why and stays', (tester) async {
    await _openScan(tester, _Engine(createFails: true));
    await _saveAs(tester);
    expect(find.byType(ScanScreen), findsOneWidget);
    expect(find.textContaining('project already exists'), findsOneWidget);
  });
}

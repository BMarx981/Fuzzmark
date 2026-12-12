import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/project_screen.dart';
import 'package:fuzzmark_app/screens/scan_screen.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';

const _project = {
  'path': '/work/shop/project.json',
  'name': 'shop',
  'base_url': 'http://shop.test/',
};

Map<String, dynamic> _page(String path, {String? error}) => {
      'url': 'http://shop.test/$path',
      'depth': 1,
      'title': null,
      'error': error,
      'access': null,
    };

/// Answers like the engine: one scan job that finishes at once.
class _Engine {
  _Engine(this.pages, {this.saveFails = false});

  final List<Map<String, dynamic>> pages;
  final bool saveFails;
  Map<String, dynamic>? saved;

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient((request) async {
          switch (request.url.path) {
            case '/api/jobs/scan':
              return http.Response(jsonEncode({'job_id': 'scan1', 'kind': 'scan'}), 200);
            case '/api/jobs/scan1/events':
              final event = {
                'event': 'finished',
                'result': {
                  'site_map': {'base_url': 'http://shop.test/', 'pages': pages, 'skipped': []},
                },
              };
              return http.Response('data: ${jsonEncode(event)}\n\n', 200);
            case '/api/projects/scan/save':
              if (saveFails) return http.Response('{"error": "disk full"}', 500);
              saved = (jsonDecode(request.body) as Map<String, dynamic>)['site_map']
                  as Map<String, dynamic>;
              return http.Response(jsonEncode({..._project, 'scan': 'scan.json'}), 200);
          }
          return http.Response(jsonEncode(_project), 200);
        }),
      );
}

/// Opens the scan screen from the project screen and finishes a scan.
Future<void> _scan(
  WidgetTester tester,
  _Engine engine, {
  Map<String, dynamic> project = _project,
}) async {
  tester.view.physicalSize = const Size(1200, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [apiProvider.overrideWithValue(engine.api())],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: ProjectScreen(
        project: FuzzmarkProject.fromJson(project),
        onClose: () {},
        onSwitchProject: (_) async {},
      ),
    ),
  ));
  await tester.tap(find.byIcon(Icons.travel_explore));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Start scan').first);
  await tester.pumpAndSettle();
}

Future<void> _back(WidgetTester tester) async {
  await tester.tap(find.descendant(
      of: find.byType(ScanScreen), matching: find.byIcon(Icons.arrow_back)));
  await tester.pumpAndSettle();
}

const _question = 'Leave without saving this scan?';

void main() {
  testWidgets('saving returns to the project with New test enabled', (tester) async {
    final engine = _Engine([_page(''), _page('contact')]);
    await _scan(tester, engine);
    await tester.tap(find.text('Save pages and continue'));
    await tester.pumpAndSettle();

    expect(find.byType(ScanScreen), findsNothing);
    expect(engine.saved?['page_count'], 2);
    expect(find.textContaining('Saved 2 pages'), findsOneWidget);
    expect(find.text('Run a scan first to enable the test builder.'), findsNothing);
    expect(find.text('Re-scan'), findsOneWidget);
  });

  testWidgets('a save that fails stays on the scan and says why', (tester) async {
    await _scan(tester, _Engine([_page('')], saveFails: true));
    await tester.tap(find.text('Save pages and continue'));
    await tester.pumpAndSettle();
    expect(find.byType(ScanScreen), findsOneWidget);
    expect(find.textContaining('disk full'), findsOneWidget);
  });

  testWidgets('leaving an unsaved scan asks, and staying keeps it', (tester) async {
    await _scan(tester, _Engine([_page(''), _page('contact')]));
    await _back(tester);
    expect(find.text(_question), findsOneWidget);
    expect(find.textContaining('found 2 pages'), findsOneWidget);
    expect(find.textContaining('scan again'), findsOneWidget);

    await tester.tap(find.text('Stay'));
    await tester.pumpAndSettle();
    expect(find.byType(ScanScreen), findsOneWidget);
    expect(find.text('2 of 2 pages selected'), findsOneWidget);
  });

  testWidgets('the question can save only the selected pages', (tester) async {
    final engine = _Engine([_page(''), _page('contact')]);
    await _scan(tester, engine);
    await tester.tap(find.byType(CheckboxListTile).last);
    await tester.pump();
    await _back(tester);
    await tester.tap(find.text('Save 1 page'));
    await tester.pumpAndSettle();
    expect(find.byType(ScanScreen), findsNothing);
    expect(engine.saved?['page_count'], 1);
  });

  testWidgets('leaving without saving keeps the last saved scan', (tester) async {
    final engine = _Engine([_page('')]);
    await _scan(tester, engine, project: {..._project, 'scan': 'scan.json'});
    await _back(tester);
    expect(find.textContaining('last saved scan'), findsOneWidget);
    await tester.tap(find.text('Leave without saving'));
    await tester.pumpAndSettle();
    expect(find.byType(ScanScreen), findsNothing);
    expect(engine.saved, isNull);
  });

  testWidgets('the system back gesture asks too', (tester) async {
    await _scan(tester, _Engine([_page('')]));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ScanScreen), findsOneWidget);
    expect(find.text(_question), findsOneWidget);
  });

  testWidgets('a scan with nothing to save closes without asking', (tester) async {
    await _scan(tester, _Engine([_page('', error: 'refused')]));
    await _back(tester);
    expect(find.byType(ScanScreen), findsNothing);
  });
}

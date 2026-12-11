import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/scan_screen.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';

const _project = '/work/shop/project.json';
const _base = 'http://shop.test/';
const _anonymous = {'path': _project, 'name': 'shop', 'base_url': _base};
const _loggedIn = {
  ..._anonymous,
  'session': '.fuzzmark/project-session.json',
  'login_url': 'http://shop.test/login',
};

Map<String, dynamic> _page(String path, {String? access}) =>
    {'url': '$_base$path', 'depth': 1, 'title': null, 'error': null, 'access': access};

/// Answers like the engine; login events are pushed by the test.
class _Engine {
  final calls = <(String, Map<String, dynamic>)>[];
  final login = StreamController<List<int>>();
  Map<String, dynamic> siteMap = const {};

  Iterable<String> get paths => calls.map((c) => c.$1);

  void push(Map<String, dynamic> event) =>
      login.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, body) async {
          final text = await body.bytesToString();
          final path = request.url.path;
          calls.add((path, text.isEmpty ? {} : jsonDecode(text) as Map<String, dynamic>));
          if (path == '/api/jobs/login1/events') {
            return http.StreamedResponse(login.stream, 200);
          }
          if (path == '/api/jobs/scan1/events') {
            final event = {'event': 'finished', 'result': {'site_map': siteMap}};
            return http.StreamedResponse(
                Stream.value(utf8.encode('data: ${jsonEncode(event)}\n\n')), 200);
          }
          final reply = switch (path) {
            '/api/jobs/login' => {'job_id': 'login1', 'kind': 'login'},
            '/api/jobs/scan' => {'job_id': 'scan1', 'kind': 'scan'},
            _ => _anonymous,
          };
          return http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(reply))), 200);
        }),
      );
}

Future<void> _pumpScan(
  WidgetTester tester,
  _Engine engine, {
  Map<String, dynamic> project = _anonymous,
  ValueChanged<FuzzmarkProject>? onUpdated,
}) async {
  tester.view.physicalSize = const Size(1200, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [apiProvider.overrideWithValue(engine.api())],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: ScanScreen(
        project: FuzzmarkProject.fromJson(project),
        onClose: () {},
        onProjectUpdated: onUpdated ?? (_) {},
        onSwitchProject: (_) async {},
      ),
    ),
  ));
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _openBrowser(WidgetTester tester, _Engine engine) async {
  await tester.tap(find.text('Log in…'));
  await _settle(tester);
  await tester.enterText(find.widgetWithText(TextField, 'Login page'), '${_base}login');
  await tester.tap(find.text('Open browser'));
  engine.push({'event': 'login_window_opened', 'url': '${_base}login'});
  await _settle(tester);
}

FilledButton _confirmButton(WidgetTester tester) =>
    tester.widget(find.widgetWithText(FilledButton, 'I\'m logged in'));

void main() {
  testWidgets('logging in waits for the user and updates the project', (tester) async {
    final engine = _Engine();
    FuzzmarkProject? updated;
    await _pumpScan(tester, engine, onUpdated: (p) => updated = p);
    expect(find.text('Not logged in'), findsOneWidget);

    await _openBrowser(tester, engine);
    expect(engine.calls.firstWhere((c) => c.$1 == '/api/jobs/login').$2,
        {'path': _project, 'login_url': '${_base}login'});
    expect(engine.paths, isNot(contains('/api/jobs/login1/done')));

    await tester.tap(find.text('I\'m logged in'));
    await _settle(tester);
    expect(engine.paths, contains('/api/jobs/login1/done'));
    expect(_confirmButton(tester).onPressed, isNull);

    engine.push({'event': 'finished', 'result': {'project': _loggedIn}});
    await _settle(tester);
    expect(updated?.hasLogin, isTrue);
    expect(find.text('Login saved'), findsOneWidget);
    expect(engine.paths, isNot(contains('/api/jobs/login1/cancel')));
  });

  testWidgets('a login that does not work says why and can be retried', (tester) async {
    final engine = _Engine();
    await _pumpScan(tester, engine);
    await _openBrowser(tester, engine);
    engine.push({'event': 'error', 'message': 'the login window was closed'});
    await _settle(tester);
    expect(find.textContaining('the login window was closed'), findsOneWidget);
    expect(find.text('Open browser'), findsOneWidget);
  });

  testWidgets('cancelling closes the browser window', (tester) async {
    final engine = _Engine();
    await _pumpScan(tester, engine);
    await _openBrowser(tester, engine);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await _settle(tester);
    expect(engine.paths, contains('/api/jobs/login1/cancel'));
    expect(find.text('Not logged in'), findsOneWidget);
  });

  testWidgets('removing the login goes back to anonymous', (tester) async {
    final engine = _Engine();
    await _pumpScan(tester, engine, project: _loggedIn);
    expect(find.text('Login saved'), findsOneWidget);
    await tester.tap(find.text('Remove'));
    await _settle(tester);
    expect(engine.paths, ['/api/projects/login/clear']);
    expect(find.text('Not logged in'), findsOneWidget);
  });

  testWidgets('pages behind a login are marked and left unselected', (tester) async {
    final engine = _Engine()
      ..siteMap = {
        'base_url': _base,
        'pages': [_page('about'), _page('account', access: 'login-required')],
        'skipped': [],
      };
    await _pumpScan(tester, engine);
    await tester.tap(find.text('Start scan').first);
    await _settle(tester);
    expect(find.text('1 of 2 pages selected'), findsOneWidget);
    expect(find.text('needs a login: ${_base}account'), findsOneWidget);
    expect(find.textContaining('1 page asked for a login.'), findsOneWidget);
  });

  testWidgets('an expired login is called out', (tester) async {
    final engine = _Engine()
      ..siteMap = {
        'base_url': _base,
        'pages': [_page('account', access: 'login-required')],
        'skipped': [],
        'logged_in': true,
        'login_expired': true,
      };
    await _pumpScan(tester, engine, project: _loggedIn);
    await tester.tap(find.text('Start scan').first);
    await _settle(tester);
    expect(find.textContaining('The saved login no longer works'), findsOneWidget);
  });
}

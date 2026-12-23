// Drives the real app, a real engine, and a real browser window through a
// login and a scan of what is behind it, from the project screen. The site is served by this test and
// its login form submits itself, so nobody has to type. Run from app/:
//
//   flutter test integration_test/login_flow_test.dart -d macos \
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

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/project_screen.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';

import '../test/frame_helpers.dart';

const _bin = String.fromEnvironment('FUZZMARK_BIN');
const _shots = String.fromEnvironment('FUZZMARK_SHOTS');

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

Future<void> _waitFor(WidgetTester tester, Finder finder, {int seconds = 60}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (finder.evaluate().isEmpty) {
    if (DateTime.now().isAfter(end)) fail('timed out after ${seconds}s waiting for $finder');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 300));
}

Future<HttpServer> _serveSite() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    final res = request.response..headers.contentType = ContentType.html;
    final loggedIn = request.cookies.any((c) => c.name == 'sid' && c.value == 'ok');
    switch (request.uri.path) {
      case '/':
        res.write('<title>Home</title><a href="/members">Members</a>');
      case '/login' when request.method == 'POST':
        res.headers.add('set-cookie', 'sid=ok; Path=/');
        await res.redirect(Uri.parse('/account'), status: 302);
        return;
      case '/login':
        res.write('<title>Log in</title><form method=post><input type=password name=p></form>'
            '${request.uri.hasQuery ? '' : '<script>document.forms[0].submit()</script>'}');
      case _ when !loggedIn:
        await res.redirect(Uri.parse('/login?next=1'), status: 302);
        return;
      case '/account':
        res.write('<title>Account</title><a href="/account/orders">Orders</a>'
            '<a href="/logout">Log out</a>');
      case '/account/orders':
        res.write('<title>Orders</title>');
      case '/members':
        res.write('<title>Members</title>');
      default:
        res.statusCode = 404;
    }
    await res.close();
  });
  return server;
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

/// Opens the scan settings on the project screen and starts the scan.
Future<void> _scan(WidgetTester tester) async {
  await _waitFor(tester, find.byKey(const Key('scan-open')));
  await tester.tap(find.byKey(const Key('scan-open')));
  await _waitFor(tester, find.byKey(const Key('scan-go')));
  await _shot(tester, '0-scan-settings');
  await tester.tap(find.byKey(const Key('scan-more')));
  await tester.pump();
  await _shot(tester, '0b-scan-more-settings');
  await tester.tap(find.byKey(const Key('scan-go')));
  await tester.pump();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('log in, then scan the pages behind the login', (tester) async {
    keepInFront();
    expect(_bin, isNotEmpty, reason: 'pass --dart-define=FUZZMARK_BIN=<path to fuzzmark>');
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final site = (await tester.runAsync(_serveSite))!;
    addTearDown(() => site.close(force: true));
    final base = 'http://127.0.0.1:${site.port}/';
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('fuzzmark-it-')))!;
    addTearDown(() => dir.deleteSync(recursive: true));
    final projectFile = File('${dir.path}/project.json')
      ..writeAsStringSync(jsonEncode({'name': 'shop', 'base_url': base}));

    final (proc, api) = (await tester.runAsync(_startEngine))!;
    addTearDown(() {
      api.close();
      proc.kill();
    });
    final project = (await tester.runAsync(() => api.loadProject(projectFile.path)))!;

    await tester.pumpWidget(RepaintBoundary(
      key: _root,
      child: ProviderScope(
        overrides: [apiProvider.overrideWithValue(api)],
        child: MaterialApp(
          theme: buildLightTheme(),
          darkTheme: buildDarkTheme(),
          themeMode: themeModeFromEnvironment(),
          home: ProjectScreen(project: project, onClose: () {}),
        ),
      ),
    ));
    await tester.pump();

    await _scan(tester);
    await openSection(tester, 'pages');
    await _waitFor(tester, find.textContaining('1 page asked for a login'));
    await _waitFor(tester, find.byKey(const Key('scan-open')));
    await _shot(tester, '1-anonymous');

    await tester.tap(find.byKey(const Key('note-log-in')));
    await _waitFor(tester, find.text('Open browser'));
    await tester.enterText(find.widgetWithText(TextField, 'Login page'), '${base}login');
    await tester.pump();
    await _shot(tester, '2-address');
    await tester.tap(find.text('Open browser'));
    await _waitFor(tester, find.textContaining('Log in in the browser window'));
    await _shot(tester, '3-waiting');
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
    await tester.tap(find.text('I\'m logged in'));
    await _waitFor(tester, find.textContaining('Login saved'));

    final saved = jsonDecode(projectFile.readAsStringSync()) as Map<String, dynamic>;
    expect(saved['login_landing'], '${base}account');
    expect(File('${dir.path}/${saved['session']}').existsSync(), isTrue);

    await _scan(tester);
    await _waitFor(tester, find.text('Orders'));
    await _waitFor(tester, find.byKey(const Key('scan-open')));
    await _waitFor(tester, find.textContaining('4 pages'));
    expect(find.textContaining('asked for a login'), findsNothing);
    await _shot(tester, '4-logged-in');
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/journey_builder_screen.dart';
import 'package:fuzzmark_app/screens/page_screen.dart';
import 'package:fuzzmark_app/screens/page_thumb.dart';
import 'package:fuzzmark_app/screens/pages_section.dart';
import 'package:fuzzmark_app/state/drafts.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';

import 'frame_helpers.dart';

const _projectPath = '/work/site/project.json';
const _site = 'http://site.test';
const _position = 'ul.post-list > li.post-teaser > h2 > a >> nth=0';

final _projectJson = {
  'path': _projectPath,
  'name': 'site',
  'base_url': '$_site/',
  'session': '.fuzzmark/session.json',
};

Map<String, dynamic> _box(int x, int y, [int w = 200, int h = 40]) =>
    {'x': x, 'y': y, 'width': w, 'height': h};

/// The fake site: a home page linking to a list of posts, and a post with a
/// form.
final _pages = <String, Map<String, dynamic>>{
  '/': {
    'title': 'Home',
    'ctas': [
      {'selector': '#read-posts', 'kind': 'link', 'label': 'Read the posts', 'href': '/posts', 'box': _box(40, 100)},
      {'selector': '#hidden', 'kind': 'link', 'label': 'Hidden', 'href': '/x', 'box': null},
    ],
    'fields': <Map<String, dynamic>>[],
  },
  '/posts': {
    'title': 'Posts',
    'ctas': [
      for (final (i, slug) in ['alpha', 'bravo', 'charlie'].indexed)
        {
          'selector': '.post-${i + 1} a',
          'kind': 'link',
          'label': slug[0].toUpperCase() + slug.substring(1),
          'href': '/posts/$slug',
          'list': {'selector': 'ul.post-list > li.post-teaser > h2 > a >> nth=$i', 'index': i + 1, 'count': 3},
          'box': _box(40, 100 + i * 60),
        },
    ],
    'fields': <Map<String, dynamic>>[],
  },
  '/posts/alpha': {
    'title': 'Alpha',
    'ctas': [
      {'selector': '#comment-submit', 'kind': 'button', 'label': 'Post comment', 'box': _box(40, 600)},
    ],
    'fields': [
      {'selector': '#comment-name', 'kind': 'input', 'type': 'text', 'label': 'Your name', 'validation': {}, 'box': _box(40, 300)},
      {'selector': '#comment-pass', 'kind': 'input', 'type': 'password', 'label': 'Password', 'validation': {}, 'box': _box(40, 360)},
      {
        'selector': '#topic',
        'kind': 'select',
        'label': 'Topic',
        'validation': {},
        'options': [
          {'value': '', 'label': 'Choose'},
          {'value': 'praise', 'label': 'Praise'},
          {'value': 'bug', 'label': 'Bug'},
        ],
        'box': _box(40, 420),
      },
      {'selector': '#agree', 'kind': 'input', 'type': 'checkbox', 'label': 'I agree', 'validation': {}, 'box': _box(40, 480)},
    ],
  },
};

/// Types [address] in Go to an address and presses Go.
Future<void> _goTo(WidgetTester tester, String address) async {
  await _tapAndSettle(tester, _goToButton);
  await tester.enterText(find.byKey(const Key('add-page-url')), address);
  await _tapAndSettle(tester, find.byKey(const Key('add-page-go')));
}

final _goToButton = find.byKey(const Key('add-Go to an address'));

const _links = {
  '#comment-submit': '/posts/alpha',
  '#read-posts': '/posts',
  '.post-1 a': '/posts/alpha',
  'ul.post-list > li.post-teaser > h2 > a >> nth=0': '/posts/alpha',
};

/// Answers the walk routes as the engine does, keeping one page per walk.
class _Engine {
  final requests = <(String, Map<String, dynamic>)>[];
  final closed = <String>[];
  final ran = <String>[];
  Map<String, dynamic>? saved;
  (bool, bool)? edited;
  String? saveRefusal;
  var walks = 0;
  var path = '/';

  /// Whether the comment form was sent: the page then shows its thanks, and
  /// its fields are gone.
  var sent = false;

  /// Selectors that no longer work on a rebuild.
  final broken = <String>{};

  /// Walk ids the engine has closed on its own.
  final gone = <String>{};

  /// A refusal for the next step: (status, message).
  (int, String)? refuseNext;

  /// A refusal for the next rebuild: (status, message).
  (int, String)? refuseRebuild;

  /// Whether the starter test fills the password field too.
  var starterFillsPassword = false;

  /// Whether the starter test makes the name new each run.
  var starterUnique = false;

  /// The open recording's event stream, and what each start sent.
  StreamController<List<int>>? recordEvents;
  final recordStarts = <Map<String, dynamic>>[];

  /// A refusal for the next recording, as the engine words a 409.
  String? recordRefusal;

  /// Sends [event] down the recording's event stream, as the engine's SSE does.
  void emit(Map<String, dynamic> event) =>
      recordEvents!.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));

  void _endRecording(Map<String, dynamic> event) {
    emit(event);
    recordEvents!.close();
  }

  /// The window closed by hand: the job finishes with what it recorded.
  void closeWindow() => _endRecording({'event': 'finished', 'result': {'stopped': 'closed'}});

  Map<String, dynamic> _starter() => {
        'form': '#comment-form',
        'name': 'alpha-form',
        'capture': 'alpha-form-after-submit',
        'test': {
          'name': 'alpha-form',
          'flow': [
            {'kind': 'visit', 'url': '$_site$path'},
            {'kind': 'fill', 'selector': '#comment-name', 'value': 'Ada Lovelace', if (starterUnique) 'unique': true},
            if (starterFillsPassword) {'kind': 'fill', 'selector': '#comment-pass', 'value': 'Fuzzmark-Test-2026!'},
            {'kind': 'interact', 'selector': '#topic', 'action': 'select_option', 'value': 'praise'},
            {'kind': 'interact', 'selector': '#comment-submit', 'action': 'click'},
            {'kind': 'capture', 'name': 'alpha-form-after-submit'},
          ],
          'variants': [
            {'id': 'name-blank', 'fill': {'#comment-name': {'value': '', 'expect': 'rejected'}}},
            {'id': 'topic-option-bug', 'interact': {'#topic': {'value': 'bug', 'expect': 'accepted'}}},
          ],
        },
        'submit': {'selector': '#comment-submit', 'label': 'Post comment'},
        'submits': 3,
        'fields': [],
        'left_out': {'needs_novalidate': 1},
      };

  List<String> paths(String route) => [
        for (final (p, _) in requests)
          if (p.endsWith(route)) p,
      ];

  List<Map<String, dynamic>> stepsSent() => [
        for (final (p, body) in requests)
          if (p.endsWith('/steps')) body['step'] as Map<String, dynamic>,
      ];

  Map<String, dynamic> _page() => {
        'url': '$_site$path',
        'title': _pages[path]!['title'],
        'screenshot': '/nowhere/walk-$path.png',
        'size': {'width': 1280, 'height': 1600},
        'ctas': _pages[path]!['ctas'],
        'fields': _pages[path]!['fields'],
      };

  /// Why [step] can't run on the page the fake walk is on, in a rebuild:
  /// a click on something the page doesn't have, or a field of a form that
  /// was sent.
  String? _missing(Map<String, dynamic> step) {
    final selector = step['selector'];
    if (step['kind'] == 'interact' && step['action'] == 'click') {
      final ctas = (_pages[path]!['ctas'] as List).cast<Map<String, dynamic>>();
      final here = ctas.any((c) => c['selector'] == selector || (c['list'] as Map?)?['selector'] == selector);
      return here ? null : 'no $selector here';
    }
    if (sent && (step['kind'] == 'fill' || step['kind'] == 'interact')) return 'no $selector: the form was sent';
    return null;
  }

  String? _move(Map<String, dynamic> step) {
    if (step['kind'] == 'visit') sent = false;
    if (step['selector'] == '#comment-submit') sent = true;
    if (step['kind'] == 'visit') {
      final to = Uri.parse(step['url'] as String).path;
      path = to.isEmpty ? '/' : to;
      return null;
    }
    if (step['kind'] == 'interact' && step['action'] == 'click') {
      final to = _links[step['selector']];
      if (to == null) return 'no link ${step['selector']}';
      path = to;
    }
    return null;
  }

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, bytes) async {
          final text = await bytes.bytesToString();
          final body = text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
          final route = request.url.path;
          requests.add((route, body));
          if (route.endsWith('/events')) {
            return http.StreamedResponse(recordEvents!.stream, 200,
                headers: {'content-type': 'text/event-stream'});
          }
          final res = _answer(route, body);
          return http.StreamedResponse(Stream.value(res.bodyBytes), res.statusCode);
        }),
      );

  http.Response _answer(String route, Map<String, dynamic> body) {
    http.Response reply(Object json, [int status = 200]) => http.Response(jsonEncode(json), status);
    final id = route.split('/').length > 3 ? route.split('/')[3] : null;
    if (route == '/api/jobs/record') {
      if (recordRefusal case final refusal?) return reply({'error': refusal}, 409);
      recordStarts.add(body);
      recordEvents = StreamController<List<int>>();
      return reply({'job_id': 'rec1', 'kind': 'record'});
    }
    if (route == '/api/jobs/rec1/done') {
      _endRecording({'event': 'finished', 'result': {'stopped': 'done'}});
      return reply({'ok': true, 'job_id': 'rec1'});
    }
    if (route == '/api/jobs/rec1/cancel') {
      if (!recordEvents!.isClosed) _endRecording({'event': 'cancelled'});
      return reply({'ok': true, 'job_id': 'rec1'});
    }
    if (route == '/api/walks') {
      walks++;
      path = Uri.parse(body['url'] as String).path;
      if (path.isEmpty) path = '/';
      return reply({
        'walk_id': 'w$walks',
        'steps': [
          {'kind': 'visit', 'url': body['url']},
        ],
        'page': _page(),
      });
    }
    if (route == '/api/starter-test') {
      if (gone.contains(body['walk_id'])) {
        return reply({'error': 'no open walk ${body['walk_id']}; it was closed'}, 404);
      }
      return reply(_starter());
    }
    if (id != null && gone.contains(id)) {
      return reply({'error': 'no open walk $id; it was closed'}, 404);
    }
    if (route.endsWith('/steps')) {
      if (refuseNext case (final status, final message)) {
        refuseNext = null;
        return reply({'error': message}, status);
      }
      final step = body['step'] as Map<String, dynamic>;
      final problem = _move(step);
      if (problem != null) return reply({'error': 'step 1 could not run: $problem'}, 422);
      return reply({'index': 1, 'step': step, 'page': _page()});
    }
    if (route.endsWith('/rebuild')) {
      if (refuseRebuild case (final status, final message)) {
        refuseRebuild = null;
        return reply({'error': message}, status);
      }
      final steps = (body['steps'] as List).cast<Map<String, dynamic>>();
      path = Uri.parse(steps.first['url'] as String).path;
      if (path.isEmpty) path = '/';
      sent = false;
      int? failedAt;
      final results = <Map<String, dynamic>>[];
      for (final (i, step) in steps.indexed) {
        final left = _page();
        if (failedAt != null) {
          results.add({'step': step, 'status': 'not-run'});
        } else if (step['kind'] == 'capture' || step['kind'] == 'expect') {
          results.add({'step': step, 'status': 'skipped'});
        } else if (broken.contains(step['selector'])) {
          failedAt = i;
          results.add({'step': step, 'status': 'failed', 'error': 'step $i could not run: no ${step['selector']}'});
        } else if (_missing(step) case final why?) {
          failedAt = i;
          results.add({'step': step, 'status': 'failed', 'error': 'step $i could not run: $why'});
        } else {
          _move(step);
          if (i > 0 && (step['kind'] == 'visit' || left['url'] != '$_site$path')) {
            results.last['page'] = left;
          }
          results.add({'step': step, 'status': 'ok', 'url': '$_site$path'});
        }
      }
      return reply({'walk_id': id, 'steps': results, 'failed_at': failedAt, 'page': _page()});
    }
    if (route.endsWith('/close')) {
      closed.add(id!);
      return reply({'ok': true, 'closed': true});
    }
    if (route == '/api/projects/tests/save') {
      if (saveRefusal != null) return reply({'error': saveRefusal}, 409);
      saved = body['test'] as Map<String, dynamic>;
      return reply({..._projectJson, 'test': 'tests/${saved!['name']}.json'});
    }
    return reply({'error': 'no route $route'}, 404);
  }
}

/// Lets a due replay start, the fake engine's answers arrive, and the screen
/// rebuild.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 650));
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump();
  }
}

Future<_Engine> _open(
  WidgetTester tester, {
  String start = '$_site/',
  _Engine? engine,
  JourneyIdea? idea,
  PagesByUrl pages = const {},
  bool steps = true,
  Draft? draft,
  SavedTestFile? edit,
  List<String> tests = const [],
}) async {
  tester.view.physicalSize = const Size(1600, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final e = engine ?? _Engine();
  await tester.pumpWidget(ProviderScope(
    overrides: [apiProvider.overrideWithValue(e.api())],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => JourneyBuilderScreen(
                  project: FuzzmarkProject.fromJson(
                      {..._projectJson, 'tests': tests}),
                  startUrl: edit?.start ?? draft?.page ?? idea?.steps.first.url ?? start,
                  edit: edit,
                  onEdited: ({required bool saved, required bool run}) => e.edited = (saved, run),
                  idea: idea,
                  draft: draft,
                  pages: pages,
                  onClose: () => Navigator.of(context).pop(),
                  onProjectUpdated: (_) {},
                  onRunTest: e.ran.add,
                ),
              )),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pump();
  await _settle(tester);
  await tester.pumpAndSettle();
  if (steps && find.text('Show steps').evaluate().isNotEmpty) {
    await tester.tap(find.text('Show steps'));
    await tester.pumpAndSettle();
  }
  return e;
}

Future<void> _tapAndSettle(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pump();
  await _settle(tester);
  await tester.pumpAndSettle();
}

/// Presses ⌘Z, or with [redo] ⇧⌘Z.
Future<void> _undoKeys(WidgetTester tester, {bool redo = false}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  if (redo) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
  if (redo) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await tester.pump();
  await _settle(tester);
  await tester.pumpAndSettle();
}

/// Leaves the builder the way the sidebar or the breadcrumb does.
Future<void> _leave(WidgetTester tester) async {
  Navigator.of(tester.element(find.byType(JourneyBuilderScreen))).pop();
  await tester.pump();
  await _settle(tester);
  await tester.pumpAndSettle();
}

List<Draft> _draftsLeft(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.text('open', skipOffstage: false))).read(draftsProvider).of(_projectPath);

/// [text] in the list of steps.
Finder _step(String text) =>
    find.descendant(of: find.byKey(const Key('steps-list')), matching: find.text(text));

/// [text] among the page's links, buttons, and fields.
Finder _listed(String text) =>
    find.descendant(of: find.byKey(const Key('page-elements')), matching: find.text(text));

/// The filmstrip's card of the journey's [n]th page, and [text] on it.
Finder _card(int n) => find.byKey(ValueKey('journey-page-$n'));
Finder _onCard(int n, String text) =>
    find.descendant(of: _card(n), matching: find.text(text));

Finder _add(String what) => find.byKey(Key('add-$what'));

Finder _outline(String selector) => find.byKey(ValueKey('outline-$selector'));

/// Sends [events] down the recording's stream and lets the screen catch up.
Future<void> _emit(WidgetTester tester, _Engine engine, List<Map<String, dynamic>> events) async {
  events.forEach(engine.emit);
  await _settle(tester);
  await tester.pumpAndSettle();
}

/// Opens the builder on the home page and starts recording there.
Future<_Engine> _recording(WidgetTester tester) async {
  final engine = await _open(tester);
  await _tapAndSettle(tester, find.text('Record in a browser'));
  await _emit(tester, engine, [
    {'event': 'recording_started', 'url': '$_site/', 'replayed': [], 'failed_at': null},
  ]);
  return engine;
}

/// Walks from the home page to the posts list.
Future<void> _toPosts(WidgetTester tester) => _tapAndSettle(tester, _outline('#read-posts'));

JourneyIdea _idea({String kind = 'list'}) => JourneyIdea.fromJson({
      'kind': kind,
      'title': kind == 'list' ? 'Home › Read the posts › Alpha' : 'Home › Read the posts › Alpha › test the form',
      'name': kind == 'list' ? 'posts-journey' : 'alpha-form-journey',
      'page': kind == 'list' ? '$_site/posts' : '$_site/posts/alpha',
      'steps': [
        {'step': {'kind': 'visit', 'url': '$_site/'}, 'target': null, 'url': '$_site/'},
        {
          'step': {'kind': 'interact', 'selector': '#read-posts', 'action': 'click'},
          'target': 'Read the posts',
          'url': '$_site/posts',
        },
        {
          'step': {'kind': 'interact', 'selector': '.post-1 a', 'action': 'click'},
          'target': 'Alpha',
          'url': '$_site/posts/alpha',
          'list': {'selector': _position, 'index': 1, 'count': 3},
          'item_selector': '.post-1 a',
        },
      ],
      if (kind == 'form') 'then': 'test-form',
    });

/// Drags with the mouse from [from] to where [to] says once the drag has
/// begun, a few pixels at a time, and drops there.
Future<void> _mouseDrag(WidgetTester tester, Offset from, Offset Function() to) async {
  final gesture = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
  await tester.pump();
  await gesture.moveBy(const Offset(0, -2));
  await tester.pump();
  await gesture.moveBy(const Offset(-2, 0));
  await tester.pump(const Duration(milliseconds: 50));
  final start = from + const Offset(-2, -2);
  final end = to();
  const steps = 16;
  for (var i = 1; i <= steps; i++) {
    await gesture.moveTo(Offset.lerp(start, end, i / steps)!);
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  // A dropped step lands before it has moved.
  await tester.pumpAndSettle();
  await _settle(tester);
  await tester.pumpAndSettle();
}

/// The path on each card of the filmstrip, in order.
List<String> _cardPaths(WidgetTester tester) => [
      for (var n = 1; _card(n).evaluate().isNotEmpty; n++)
        tester
            .widget<Text>(find.descendant(
                of: _card(n),
                matching: find.byWidgetPredicate((w) => w is Text && (w.data ?? '').startsWith('/'))))
            .data!,
    ];

/// The capture names and step kinds the last rebuild sent.
List<String> _lastRebuild(_Engine engine) => [
      for (final s in (engine.requests.lastWhere((r) => r.$1.endsWith('/rebuild')).$2['steps'] as List)
          .cast<Map<String, dynamic>>())
        s['kind'] == 'capture' ? s['name'] as String : s['kind'] as String,
    ];

/// Home, a click to the posts, Go to a post, then Go to home and click to
/// the posts again: three groups of pages.
Future<_Engine> _threeGroups(WidgetTester tester, {bool steps = false}) async {
  final engine = await _open(tester, steps: steps);
  await _toPosts(tester);
  await _goTo(tester, '/posts/alpha');
  await _goTo(tester, '/');
  await _toPosts(tester);
  expect(_cardPaths(tester), ['/', '/posts', '/posts/alpha', '/', '/posts']);
  return engine;
}

IconButton _arrow(WidgetTester tester, String key) => tester.widget<IconButton>(find.byKey(ValueKey(key)));

/// The handle that drags a step in the steps panel: a step's by its text,
/// a capture's by its name.
Finder _stepHandle(String text) => find.descendant(
    of: find.ancestor(of: _step(text), matching: find.byType(InkWell)).first,
    matching: find.byKey(const Key('step-drag')));
Finder _captureHandle(String name) => find.descendant(
    of: find.ancestor(of: _step('capture: $name'), matching: find.byType(Row)).first,
    matching: find.byKey(const Key('step-drag')));

/// The journey the builder makes of the home page, the posts, and the first
/// post, with a capture named by hand.
final _savedJourney = SavedTestFile(
  path: 'tests/tour.json',
  version: 'v1',
  journey: true,
  test: {
    'name': 'tour',
    'flow': [
      {'kind': 'visit', 'url': '$_site/'},
      {'kind': 'capture', 'name': 'tour-1-home', 'mask_selectors': ['.time']},
      {'kind': 'interact', 'selector': '#read-posts', 'action': 'click'},
      {'kind': 'capture', 'name': 'the-posts'},
      {'kind': 'interact', 'selector': '.post-1 a', 'action': 'click'},
      {'kind': 'capture', 'name': 'tour-3-alpha'},
      {'kind': 'fill', 'selector': '#comment-name', 'value': 'Ada'},
    ],
    'viewports': [
      {'name': 'phone', 'width': 390, 'height': 844},
    ],
  },
);

void main() {
  testWidgets('a page reached by a click shows a lock, and dragging it or the start says why', (tester) async {
    await _open(tester, steps: false);
    await _toPosts(tester);
    await _goTo(tester, '/posts/alpha');
    expect(find.byKey(const ValueKey('lock-2')), findsNothing, reason: 'no page here can change places');
    expect(find.byKey(const ValueKey('move-later-3')), findsNothing);
    await _goTo(tester, '/');
    expect(find.byKey(const ValueKey('lock-2')), findsOneWidget);
    expect(find.byKey(const ValueKey('lock-1')), findsNothing);
    expect(find.byKey(const ValueKey('lock-3')), findsNothing);
    const why = 'Reached from page 1 by clicking "Read the posts", so it stays right after that page.';
    expect(
        tester
            .widget<Tooltip>(
                find.ancestor(of: find.byKey(const ValueKey('lock-2')), matching: find.byType(Tooltip)).first)
            .message,
        why);
    expect(find.byKey(const ValueKey('move-earlier-2')), findsNothing, reason: 'no arrows on a locked page');
    expect(_arrow(tester, 'move-earlier-3').onPressed, isNull, reason: 'nothing goes before the start');
    expect(_arrow(tester, 'move-earlier-3').tooltip, 'Can\'t go earlier: the start stays first');
    expect(_arrow(tester, 'move-later-4').onPressed, isNull, reason: 'it is already last');
    expect(_arrow(tester, 'move-later-4').tooltip, 'Already at the end');
    for (var n = 1; n <= 4; n++) {
      expect(_onCard(n, '$n'), findsOneWidget, reason: 'the number the locks and steps say');
    }

    await _mouseDrag(tester, tester.getCenter(_card(2)), () => tester.getCenter(_card(2)) + const Offset(200, 0));
    expect(find.text(why), findsOneWidget);
    await _mouseDrag(tester, tester.getCenter(_card(1)), () => tester.getCenter(_card(1)) + const Offset(200, 0));
    expect(find.text('The journey starts here, so this page stays first.'), findsOneWidget);
    expect(_cardPaths(tester), ['/', '/posts', '/posts/alpha', '/']);
  });

  testWidgets('quick moves and undos replay the journey once, and one that ends where it began not at all',
      (tester) async {
    final engine = await _threeGroups(tester);
    Future<void> quick(Finder f) async {
      await tester.tap(f);
      await tester.pump(const Duration(milliseconds: 200));
    }

    await quick(find.byKey(const ValueKey('move-later-3')));
    expect(_cardPaths(tester), ['/', '/posts', '/', '/posts', '/posts/alpha'], reason: 'it moves at once');
    expect(find.text('Replaying once you pause'), findsOneWidget);
    expect(tester.widget<ButtonStyleButton>(_add('Capture')).enabled, isFalse);
    expect(find.byTooltip('The journey is about to replay.'), findsWidgets);
    await quick(find.byKey(const ValueKey('move-earlier-5')));
    await quick(find.byKey(const ValueKey('move-later-3')));
    expect(engine.paths('/rebuild'), isEmpty);
    await _settle(tester);
    expect(engine.paths('/rebuild'), hasLength(1));
    expect(_cardPaths(tester), ['/', '/posts', '/', '/posts', '/posts/alpha']);
    expect(tester.widget<ButtonStyleButton>(_add('Capture')).enabled, isTrue);

    await quick(find.text('Undo'));
    await quick(find.byKey(const Key('redo')));
    await _settle(tester);
    expect(_cardPaths(tester), ['/', '/posts', '/', '/posts', '/posts/alpha']);
    expect(engine.paths('/rebuild'), hasLength(1), reason: 'the browser is where it was');

    await quick(find.text('Undo'));
    await quick(find.text('Undo'));
    await quick(find.text('Undo'));
    await _settle(tester);
    expect(_cardPaths(tester), ['/', '/posts', '/posts/alpha', '/', '/posts']);
    expect(engine.paths('/rebuild'), hasLength(2), reason: 'three undos, one replay');
  });

  testWidgets('leaving before a due replay keeps the move and replays nothing', (tester) async {
    final engine = await _threeGroups(tester);
    await tester.tap(find.byKey(const ValueKey('move-later-3')));
    await tester.pump();
    Navigator.of(tester.element(find.byType(JourneyBuilderScreen))).pop();
    await tester.pumpAndSettle();
    await _settle(tester);
    expect(engine.paths('/rebuild'), isEmpty);
    final steps = (_draftsLeft(tester).single.data['steps'] as List).cast<Map<String, dynamic>>();
    expect([for (final s in steps) if ((s['step'] as Map)['kind'] == 'visit') (s['step'] as Map)['url']],
        ['$_site/', '$_site/', '$_site/posts/alpha']);
  });

  testWidgets('a new journey says how to begin, until it has', (tester) async {
    await _open(tester);
    expect(find.byKey(const Key('how-to-begin')), findsOneWidget);
    await _toPosts(tester);
    expect(find.byKey(const Key('how-to-begin')), findsNothing);
  });

  testWidgets('switched-off buttons say why', (tester) async {
    await _open(tester);
    String? why(Finder f) => tester
        .widgetList<Tooltip>(find.ancestor(of: f, matching: find.byType(Tooltip)))
        .firstOrNull
        ?.message;
    expect(why(_add('Capture')), '', reason: 'it is on');
    expect(why(_add('Test this form')), 'This page has no form fields.');
    await _toPosts(tester);
    await tester.tap(_card(1));
    await tester.pumpAndSettle();
    const goesOn = 'The journey already goes on from this page. This works on its last page.';
    expect(why(find.byKey(const Key('record'))), goesOn);
    expect(why(_add('Test this form')), goesOn);
    expect(why(_add('Capture')), '', reason: 'a capture can be added to an earlier page');
  });

  testWidgets('a new journey takes a free name, and one another test has is caught as it is typed',
      (tester) async {
    final engine = await _open(tester, tests: ['tests/home-journey.json', 'tests/Tour.json']);
    Finder name = find.widgetWithText(TextField, 'Journey name');
    expect(tester.widget<TextField>(name).controller!.text, 'home-journey-2');
    await tester.enterText(name, 'tour');
    await tester.pump();
    expect(find.text('Another test has this name'), findsOneWidget);
    await _tapAndSettle(tester, find.text('Save'));
    expect(find.text('The project already has a test with this name. Give the journey another.'),
        findsOneWidget);
    expect(engine.saved, isNull);
    await tester.enterText(name, 'tour 2');
    await tester.pumpAndSettle();
    expect(find.text('Another test has this name'), findsNothing);
    await _tapAndSettle(tester, find.text('Save'));
    expect(engine.saved!['name'], 'tour 2');
  });

  testWidgets('a step moves from the keyboard on its handle', (tester) async {
    await _open(tester);
    await _tapAndSettle(tester, _add('Scroll'));
    double y(String text) => tester.getTopLeft(_step(text)).dy;
    expect(y('Scroll to the bottom'), greaterThan(y('capture: home-journey-1-home')));
    Focus.of(tester.element(_stepHandle('Scroll to the bottom'))).requestFocus();
    await tester.pump();
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.arrowUp);
    expect(y('Scroll to the bottom'), lessThan(y('capture: home-journey-1-home')));
    await press(LogicalKeyboardKey.arrowUp);
    await press(LogicalKeyboardKey.arrowDown);
    expect(y('Scroll to the bottom'), greaterThan(y('capture: home-journey-1-home')),
        reason: 'the keyboard stays with the step, and the start stays first');
  });

  testWidgets('a group moves with its arrows from the keyboard, keeps its captures\' names, and undo puts it back',
      (tester) async {
    final engine = await _threeGroups(tester);
    expect(engine.paths('/rebuild'), isEmpty, reason: 'the steps ran one by one');
    _arrow(tester, 'move-later-3').focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await _settle(tester);
    await tester.pumpAndSettle();
    expect(_cardPaths(tester), ['/', '/posts', '/', '/posts', '/posts/alpha']);
    expect(_lastRebuild(engine), [
      'visit', 'home-journey-1-home', 'interact', 'home-journey-2-posts',
      'visit', 'home-journey-4-home', 'interact', 'home-journey-5-posts',
      'visit', 'home-journey-3-alpha',
    ], reason: 'a capture keeps its name when it moves, so its baseline stays');
    expect(_onCard(5, 'You are here'), findsOneWidget);
    expect(_arrow(tester, 'move-earlier-5').focusNode!.hasPrimaryFocus, isTrue,
        reason: 'the keyboard stays with the group: at the end, on its other arrow');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await _settle(tester);
    await tester.pumpAndSettle();
    expect(_cardPaths(tester), ['/', '/posts', '/posts/alpha', '/', '/posts']);
    expect(_arrow(tester, 'move-later-3').focusNode!.hasPrimaryFocus, isTrue);

    await _tapAndSettle(tester, find.byKey(const ValueKey('move-later-3')));
    expect(_cardPaths(tester), ['/', '/posts', '/', '/posts', '/posts/alpha']);
    final replays = engine.paths('/rebuild').length;
    await _tapAndSettle(tester, find.text('Undo'));
    expect(_cardPaths(tester), ['/', '/posts', '/posts/alpha', '/', '/posts'], reason: 'undo puts the order back');
    expect(engine.paths('/rebuild'), hasLength(replays + 1));
    expect(_lastRebuild(engine).where((s) => s.startsWith('home-journey')),
        ['home-journey-1-home', 'home-journey-2-posts', 'home-journey-3-alpha', 'home-journey-4-home', 'home-journey-5-posts']);
    await _tapAndSettle(tester, find.text('Undo'));
    expect(_cardPaths(tester), ['/', '/posts', '/', '/posts', '/posts/alpha'], reason: 'each move in turn');
    await _tapAndSettle(tester, find.text('Undo'));
    expect(_cardPaths(tester), ['/', '/posts', '/posts/alpha', '/', '/posts']);
    await _tapAndSettle(tester, find.text('Undo'));
    expect(_cardPaths(tester), ['/', '/posts', '/posts/alpha', '/'], reason: 'then the click before the moves');
  });

  testWidgets('a group dragged to a gap between groups moves there; no gap leaves it where it was', (tester) async {
    await _threeGroups(tester);
    final gesture = await tester.startGesture(tester.getCenter(_card(4)), kind: PointerDeviceKind.mouse);
    await gesture.moveBy(const Offset(-30, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(-10, 0));
    await tester.pump();
    expect(find.byKey(const ValueKey('gap-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('gap-2')), findsNothing, reason: 'just before itself');
    expect(find.byKey(const ValueKey('gap-3')), findsNothing, reason: 'just after itself, at the end');
    await gesture.moveTo(tester.getCenter(find.byKey(const ValueKey('gap-1'))));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await _settle(tester);
    await tester.pumpAndSettle();
    expect(_cardPaths(tester), ['/', '/posts', '/', '/posts', '/posts/alpha']);
    expect(_onCard(3, 'Go to'), findsOneWidget);
    expect(find.byKey(const ValueKey('lock-4')), findsOneWidget, reason: 'its clicked page came with it');
    expect(find.byKey(const ValueKey('gap-1')), findsNothing, reason: 'the gaps go once it is dropped');
  });

  testWidgets('a step moves among its page\'s steps, before the one that leaves, and the journey replays',
      (tester) async {
    final engine = await _open(tester);
    await _tapAndSettle(tester, _add('Scroll'));
    await _tapAndSettle(tester, _add('Capture'));
    await _toPosts(tester);
    expect(find.byKey(const ValueKey('steps-page-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('steps-page-2')), findsOneWidget);
    final replays = engine.paths('/rebuild').length;

    await _mouseDrag(tester, tester.getCenter(_stepHandle('Scroll to the bottom')),
        () => tester.getCenter(_step('capture: home-journey-1-home')));
    double y(String text) => tester.getTopLeft(_step(text)).dy;
    expect(y('Scroll to the bottom'), lessThan(y('capture: home-journey-1-home')));
    expect(engine.paths('/rebuild'), hasLength(replays),
        reason: 'the browser runs the same steps in the same order, so nothing replays');

    await _mouseDrag(tester, tester.getCenter(_captureHandle('home-journey-2-home')),
        () => tester.getCenter(_step('capture: home-journey-1-home')));
    expect(engine.paths('/rebuild'), hasLength(replays));
    final listed = [
      for (final t in tester.widgetList<Text>(find.descendant(
          of: find.byKey(const Key('steps-list')), matching: find.textContaining('capture: '))))
        t.data!,
    ];
    expect(listed, ['capture: home-journey-2-home', 'capture: home-journey-1-home', 'capture: home-journey-3-posts']);

    await _mouseDrag(tester, tester.getCenter(_stepHandle('Scroll to the bottom')),
        () => tester.getCenter(_step('Click "Read the posts"')) + const Offset(0, 8));
    expect(find.text('The step that goes on to the next page stays last, so put this one before it.'),
        findsOneWidget);
    await _mouseDrag(tester, tester.getCenter(_stepHandle('Scroll to the bottom')),
        () => tester.getCenter(_step('capture: home-journey-3-posts')));
    expect(find.text('A step moves within its own page. To have it on another page, add it there.'),
        findsOneWidget);
    expect(engine.paths('/rebuild'), hasLength(replays), reason: 'neither moved');

    await _mouseDrag(tester, tester.getCenter(_step('Click "Read the posts"')),
        () => tester.getCenter(_step('Click "Read the posts"')) + const Offset(0, -60));
    expect(find.text('This step goes on to the next page, so it stays last on its page.'), findsOneWidget);
    final start = find.descendant(of: find.byKey(const Key('steps-list')), matching: find.textContaining('Start at /'));
    await _mouseDrag(tester, tester.getCenter(start),
        () => tester.getCenter(start) + const Offset(0, 60));
    expect(find.text('The journey starts here.'), findsOneWidget);
  });

  testWidgets('a move that breaks a step marks it, and undo puts the order back', (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha');
    await tester.tap(_outline('#comment-name'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Value'), 'Ada');
    await _tapAndSettle(tester, find.text('Fill'));
    await _tapAndSettle(tester, _outline('#comment-submit'));
    expect(_card(2), findsNothing, reason: 'the form answers at its own address');

    await _mouseDrag(tester, tester.getCenter(_stepHandle('Click "Post comment"')),
        () => tester.getCenter(_step('Fill "Your name" with "Ada"')));
    expect(_lastRebuild(engine), ['visit', 'alpha-journey-1-alpha', 'interact', 'fill']);
    expect(find.text('After the change a step no longer works. Undo puts it back.'), findsOneWidget);
    expect(find.textContaining('the form was sent'), findsOneWidget);
    bool enabled(Finder f) => tester.widget<ButtonStyleButton>(f).enabled;
    expect(enabled(_add('Capture')), isFalse);

    await _tapAndSettle(tester, find.byKey(const Key('undo-the-change')));
    expect(_lastRebuild(engine), ['visit', 'alpha-journey-1-alpha', 'fill', 'interact']);
    expect(find.byKey(const Key('undo-the-change')), findsNothing);
    expect(find.textContaining('the form was sent'), findsNothing);
    expect(enabled(_add('Capture')), isTrue);
    expect(_step('Fill "Your name" with "Ada"'), findsOneWidget);
  });

  testWidgets('Test this form fills and submits the form in the walk and keeps its variants', (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha');
    await _tapAndSettle(tester, find.text('Test this form'));
    expect(engine.paths('/api/starter-test'), ['/api/starter-test']);
    expect(engine.requests.last.$2, {'path': _projectPath, 'walk_id': 'w1'});
    expect(find.textContaining('submits it with "Post comment" once now'), findsOneWidget);
    expect(find.textContaining('submits the form 3 times'), findsOneWidget);
    expect(engine.stepsSent(), isEmpty, reason: 'nothing runs before the user says so');

    await _tapAndSettle(tester, find.byKey(const Key('test-form-go')));
    expect(engine.stepsSent(), [
      {'kind': 'fill', 'selector': '#comment-name', 'value': 'Ada Lovelace'},
      {'kind': 'interact', 'selector': '#topic', 'action': 'select_option', 'value': 'praise'},
      {'kind': 'interact', 'selector': '#comment-submit', 'action': 'click'},
    ]);
    expect(_step('Fill "Your name" with "Ada Lovelace"'), findsOneWidget);
    expect(_step('Click "Post comment"'), findsOneWidget);
    expect(_step('capture: alpha-journey-2-alpha'), findsOneWidget);
    expect(find.byKey(const Key('journey-variants')), findsOneWidget);
    expect(find.textContaining('a run submits it 3 times'), findsOneWidget);

    await _tapAndSettle(tester, find.text('Save'));
    expect(engine.saved!['variants'], [
      {'id': 'name-blank', 'fill': {'#comment-name': {'value': '', 'expect': 'rejected'}}},
      {'id': 'topic-option-bug', 'interact': {'#topic': {'value': 'bug', 'expect': 'accepted'}}},
    ]);
    expect((engine.saved!['flow'] as List).length, 6);
  });

  testWidgets('Go to an address adds a visit and a capture by path or full address', (tester) async {
    final engine = await _open(tester);
    await _goTo(tester, '/posts/alpha');
    expect(find.byKey(const Key('add-page-url')), findsNothing, reason: 'the dialog closes');
    expect(_step('Start at /  (logged in)'), findsOneWidget);
    expect(_step('Go to /posts/alpha'), findsOneWidget);
    expect(_step('capture: home-journey-2-alpha'), findsOneWidget);
    expect(_outline('#comment-name'), findsOneWidget, reason: 'the walk is on the page it went to');

    await _goTo(tester, '$_site/posts');
    expect(_step('Go to /posts'), findsOneWidget);
    await _tapAndSettle(tester, _outline('.post-1 a'));
    await _tapAndSettle(tester, find.widgetWithText(FilledButton, 'Click'));

    await _tapAndSettle(tester, find.text('Save'));
    expect(engine.saved!['flow'], [
      {'kind': 'visit', 'url': '$_site/'},
      {'kind': 'capture', 'name': 'home-journey-1-home'},
      {'kind': 'visit', 'url': '$_site/posts/alpha'},
      {'kind': 'capture', 'name': 'home-journey-2-alpha'},
      {'kind': 'visit', 'url': '$_site/posts'},
      {'kind': 'capture', 'name': 'home-journey-3-posts'},
      {'kind': 'interact', 'selector': '.post-1 a', 'action': 'click'},
      {'kind': 'capture', 'name': 'home-journey-4-alpha'},
    ]);
    expect(engine.paths('/pages/add'), isEmpty, reason: 'the project gets no page');
  });

  testWidgets('going to the page the walk is on still captures it, and undo takes both', (tester) async {
    await _open(tester, start: '$_site/posts');
    await _goTo(tester, '/posts');
    expect(_step('Go to /posts'), findsOneWidget);
    expect(_step('capture: posts-journey-2-posts'), findsOneWidget);
    await _tapAndSettle(tester, find.text('Undo'));
    expect(_step('Go to /posts'), findsNothing);
    expect(_step('capture: posts-journey-2-posts'), findsNothing);
    expect(_step('capture: posts-journey-1-posts'), findsOneWidget);
  });

  testWidgets('a refused address shows why in the dialog and adds nothing', (tester) async {
    final engine = await _open(tester);
    engine.refuseNext = (400, 'step 2: That page is on another site. A journey stays on $_site.');
    await _goTo(tester, 'http://other.test/');
    expect(tester.widget<Text>(find.byKey(const Key('add-page-error'))).data,
        'That page is on another site. A journey stays on $_site.');
    expect(find.textContaining('That page is on another site'), findsOneWidget,
        reason: 'the dialog says it, not the screen behind it too');
    final field = tester.widget<TextField>(find.byKey(const Key('add-page-url')));
    expect(field.focusNode!.hasFocus, isTrue, reason: 'the address can be corrected at once');
    await _tapAndSettle(tester, find.text('Cancel'));
    expect(find.textContaining('Go to http'), findsNothing);
    expect(find.textContaining('capture: '), findsOneWidget);
    expect(find.textContaining('another site'), findsNothing);
    await _toPosts(tester);
    expect(_step('Click "Read the posts"'), findsOneWidget, reason: 'the journey goes on');
  });

  testWidgets('a walk that has gone replays before it goes to an address', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    engine.gone.add('w1');
    await _goTo(tester, '/posts/alpha');
    expect(engine.paths('/rebuild'), ['/api/walks/w2/rebuild']);
    expect(engine.paths('/steps').last, '/api/walks/w2/steps');
    expect(_step('Go to /posts/alpha'), findsOneWidget);
    expect(_step('capture: home-journey-3-alpha'), findsOneWidget);
  });

  testWidgets('an address waits for a journey whose replay stops at a step', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    engine
      ..gone.add('w1')
      ..broken.add('#read-posts');
    await _goTo(tester, '/posts/alpha');
    expect(find.byKey(const Key('add-page-url')), findsNothing);
    expect(_step('Go to /posts/alpha'), findsNothing);
    expect(find.textContaining('A step no longer works.'), findsOneWidget);
    expect(tester.widget<ButtonStyleButton>(_goToButton).enabled, isFalse);
  });

  testWidgets('a visit can be removed but its address not edited', (tester) async {
    final engine = await _open(tester);
    await _goTo(tester, '/posts');
    await _tapAndSettle(tester, _step('Go to /posts'));
    expect(find.textContaining('remove this step and go to its address'), findsOneWidget);
    expect(find.text('Apply'), findsNothing);
    await _tapAndSettle(tester, find.text('Remove step'));
    expect(_step('Go to /posts'), findsNothing);
    expect(_step('capture: home-journey-2-posts'), findsNothing);
    expect(engine.path, '/', reason: 'the walk replays without it');
  });

  testWidgets('Go to an address is off while recording, and a recording replays it', (tester) async {
    final engine = await _open(tester);
    await _goTo(tester, '/posts');
    await _tapAndSettle(tester, find.text('Record in a browser'));
    expect((engine.recordStarts.single['steps'] as List)[2], {'kind': 'visit', 'url': '$_site/posts'});
    await _emit(tester, engine, [
      {'event': 'recording_started', 'url': '$_site/posts', 'replayed': [], 'failed_at': null},
    ]);
    expect(tester.widget<ButtonStyleButton>(_goToButton).enabled, isFalse);
  });

  testWidgets('at the smallest window the add buttons keep to one row, and the steps take the links\' place',
      (tester) async {
    // The test font is wider than the app's own.
    await tester.runAsync(() async {
      final loader = FontLoader('Geist');
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        loader.addFont(File('assets/fonts/Geist-$weight.ttf').readAsBytes().then(ByteData.sublistView));
      }
      await loader.load();
    });
    await _open(tester, steps: false);
    // What the frame leaves of the smallest window, 960 by 640.
    tester.view.physicalSize = const Size(900, 588);
    await tester.pumpAndSettle();
    final tops = {
      for (final k in ['Capture', 'Check text', 'Scroll', 'Wait', 'Test this form'])
        tester.getTopLeft(_add(k)).dy,
      tester.getTopLeft(find.byKey(const Key('record'))).dy,
    };
    expect(tops, hasLength(1));
    expect(find.byKey(const Key('page-elements')), findsOneWidget);
    expect(tester.getSize(find.byKey(const Key('page-picture'))).height, greaterThan(150));
    await _tapAndSettle(tester, find.text('Show steps'));
    expect(find.byKey(const Key('steps-list')), findsOneWidget);
    expect(find.byKey(const Key('page-elements')), findsNothing);
    expect(find.byKey(const Key('page-picture')), findsOneWidget);
    await _tapAndSettle(tester, find.text('Hide steps'));
    expect(find.byKey(const Key('page-elements')), findsOneWidget);
    await _toPosts(tester);
    await tester.drag(find.byKey(const Key('page-elements')), const Offset(0, -200));
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, _card(1));
    expect(find.byKey(const Key('show-last-page')).hitTestable(), findsOneWidget,
        reason: 'another page starts at the top of its list');
    expect(tester.takeException(), isNull);
  });

  testWidgets('each page is a card with how it was reached and what the journey does there', (tester) async {
    await _open(tester, steps: false);
    expect(find.byKey(const Key('steps-list')), findsNothing, reason: 'the steps are one click away');
    expect(_onCard(1, 'Home'), findsOneWidget);
    expect(_onCard(1, 'Start'), findsOneWidget);
    expect(_onCard(1, 'You are here'), findsOneWidget);

    await _toPosts(tester);
    await _tapAndSettle(tester, _add('Scroll'));
    await _goTo(tester, '/posts/alpha');
    expect(_card(4), findsNothing);
    expect(_onCard(1, 'Capture'), findsOneWidget);
    expect(_onCard(1, 'Read the posts'), findsOneWidget, reason: 'the click that leaves is on its page');
    expect(_onCard(2, 'Posts'), findsOneWidget);
    expect(_onCard(2, '/posts'), findsOneWidget);
    expect(_onCard(2, 'Read the posts'), findsOneWidget, reason: 'and says how the next was reached');
    expect(_onCard(2, 'Scroll'), findsOneWidget);
    expect(_onCard(3, 'Go to'), findsOneWidget);
    expect(_onCard(2, 'You are here'), findsNothing);
    expect(_onCard(3, 'You are here'), findsOneWidget);
    final strip = find.byKey(const Key('filmstrip'));
    expect(find.descendant(of: strip, matching: find.byIcon(Icons.arrow_forward)), findsNWidgets(3),
        reason: 'an arrow between cards, and one on the step that leaves');
    final thumb = tester.widget<PageThumb>(find.descendant(of: _card(2), matching: find.byType(PageThumb)));
    expect(thumb.picture!.path, '/nowhere/walk-/posts.png', reason: "the walk's own picture");
  });

  testWidgets('a card with many steps names the first and the last', (tester) async {
    await _open(tester, steps: false);
    for (var i = 0; i < 3; i++) {
      await _tapAndSettle(tester, _add('Capture'));
    }
    await _toPosts(tester);
    expect(_onCard(1, 'Capture'), findsOneWidget);
    expect(_onCard(1, '3 more steps'), findsOneWidget);
    expect(_onCard(1, 'Read the posts'), findsOneWidget);
  });

  testWidgets('an earlier page shows large; captures and checks join it before the step that leaves',
      (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    await _tapAndSettle(tester, _card(1));
    expect(_listed('Read the posts'), findsOneWidget);
    expect(find.byKey(const Key('goes-on-here')), findsOneWidget);
    expect(tester.widget<ListTile>(find.widgetWithText(ListTile, 'Read the posts')).enabled, isFalse);
    bool enabled(Finder f) => tester.widget<ButtonStyleButton>(f).enabled;
    expect(enabled(_add('Test this form')), isFalse);
    expect(enabled(find.byKey(const Key('record'))), isFalse);
    expect(enabled(_goToButton), isTrue, reason: 'it adds a page at the end');

    final sent = engine.requests.length;
    await _tapAndSettle(tester, _add('Capture'));
    expect(engine.requests.length, sent, reason: 'a capture changes nothing in the browser');
    expect(_step('capture: home-journey-2-home'), findsOneWidget);
    expect(_step('capture: home-journey-3-posts'), findsOneWidget);

    await _tapAndSettle(tester, _add('Scroll'));
    expect((engine.requests.last.$2['steps'] as List).map((s) => (s as Map)['kind']),
        ['visit', 'capture', 'capture', 'scroll', 'interact', 'capture']);
    expect(_onCard(1, 'Read the posts'), findsOneWidget);
    expect(_listed('Read the posts'), findsOneWidget, reason: 'the page stays selected');

    await _tapAndSettle(tester, find.text('Undo'));
    expect(_step('Scroll to the bottom'), findsNothing);
    expect(_step('capture: home-journey-2-home'), findsOneWidget);

    await _tapAndSettle(tester, find.byKey(const Key('show-last-page')));
    expect(_listed('Alpha'), findsOneWidget);
    expect(find.byKey(const Key('goes-on-here')), findsNothing);
  });

  testWidgets('a field of an earlier page fills there; a value that does not work is taken out',
      (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha');
    await _goTo(tester, '/posts');
    await _tapAndSettle(tester, _card(1));
    Future<void> fill(String value) async {
      await tester.tap(_outline('#comment-name'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Value'), value);
      await _tapAndSettle(tester, find.text('Fill'));
    }

    await fill('Ada');
    expect((engine.requests.last.$2['steps'] as List)[2],
        {'kind': 'fill', 'selector': '#comment-name', 'value': 'Ada'});
    expect(_onCard(1, 'Your name'), findsOneWidget);

    engine.broken.add('#agree');
    await tester.tap(_listed('I agree'));
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.text('Set'));
    expect(find.textContaining('could not run: no #agree'), findsOneWidget);
    expect(_step('Check "I agree"'), findsNothing);
    expect(_step('Fill "Your name" with "Ada"'), findsOneWidget);
    expect(_onCard(2, 'You are here'), findsOneWidget);
  });

  testWidgets('a step the engine refuses on an earlier page adds nothing', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    await _tapAndSettle(tester, _card(1));
    engine.refuseRebuild = (403, 'production: a security value');
    await _tapAndSettle(tester, _add('Scroll'));
    expect(find.text('Production: a security value.'), findsOneWidget);
    expect(_step('Scroll to the bottom'), findsNothing);
    expect(engine.paths('/rebuild'), hasLength(2), reason: 'the walk is put back as the journey has it');
  });

  testWidgets('every card keeps a picture after a replay, and in a walk opened again', (tester) async {
    final engine = await _open(tester, steps: false);
    await _toPosts(tester);
    engine.gone.add('w1');
    await _goTo(tester, '/posts/alpha');
    String? picture(int n) => tester
        .widget<PageThumb>(find.descendant(of: _card(n), matching: find.byType(PageThumb)))
        .picture
        ?.path;
    expect([picture(1), picture(2), picture(3)],
        ['/nowhere/walk-/.png', '/nowhere/walk-/posts.png', '/nowhere/walk-/posts/alpha.png']);
    await _tapAndSettle(tester, _card(1));
    expect(_listed('Read the posts'), findsOneWidget, reason: 'with its links and fields');
  });

  testWidgets('an idea shows all its pages', (tester) async {
    await _open(tester, idea: _idea(), steps: false);
    expect(_onCard(1, 'Home'), findsOneWidget);
    expect(_onCard(2, 'Posts'), findsOneWidget);
    expect(_onCard(3, 'You are here'), findsOneWidget);
    await _tapAndSettle(tester, _card(2));
    expect(find.byKey(const Key('goes-on-here')), findsOneWidget);
  });

  testWidgets('a replay that stops selects the page it stopped on and opens the steps', (tester) async {
    await _open(tester,
        idea: _idea(), engine: _Engine()..broken.add('.post-1 a'), steps: false);
    expect(find.byKey(const Key('steps-list')), findsOneWidget);
    expect(_listed('Bravo'), findsOneWidget, reason: 'the page with the step that failed');
    expect(find.text('You are here'), findsNothing);
    await _tapAndSettle(tester, _card(3));
    expect(find.byKey(const Key('page-not-shown')), findsOneWidget);
    await _tapAndSettle(tester, find.text('Undo'));
    expect(_card(3), findsNothing);
    expect(_onCard(2, 'You are here'), findsOneWidget);
  });

  testWidgets('a link shows the page it leads to where the scan has its picture', (tester) async {
    ScannedPage scanned(String path, {bool picture = true}) => ScannedPage.fromJson({
          'url': '$_site$path',
          'depth': 1,
          'title': path,
          if (picture) 'picture': {'path': '/nowhere/scan$path.png', 'at': 1},
        });
    await _open(tester, start: '$_site/posts', steps: false, pages: {
      '$_site/posts/alpha': scanned('/posts/alpha'),
      '$_site/posts/bravo': scanned('/posts/bravo', picture: false),
    });
    final peeks = find.descendant(
        of: find.byKey(const Key('page-elements')), matching: find.byType(PagePeek));
    expect(tester.widgetList<PagePeek>(peeks).map((p) => p.url), ['$_site/posts/alpha']);
  });

  testWidgets('a recording adds a card as it reaches a page', (tester) async {
    final engine = await _recording(tester);
    expect(_onCard(1, 'Recording'), findsOneWidget);
    await _emit(tester, engine, [
      {
        'event': 'step_recorded',
        'index': 0,
        'step': {'kind': 'interact', 'selector': '#read-posts', 'action': 'click'},
        'target': 'Read the posts',
      },
      {'event': 'page_changed', 'url': '$_site/posts'},
    ]);
    expect(_onCard(2, 'Recording'), findsOneWidget);
    expect(_onCard(2, 'Read the posts'), findsOneWidget);
    await _tapAndSettle(tester, find.text('Stop recording'));
    expect(_onCard(2, 'Posts'), findsOneWidget, reason: 'the replay gives the page its title');
    expect(_onCard(2, 'You are here'), findsOneWidget);
  });

  testWidgets('Test this form keeps a value that is new each run', (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha')..starterUnique = true;
    await _tapAndSettle(tester, find.text('Test this form'));
    await _tapAndSettle(tester, find.byKey(const Key('test-form-go')));
    final name = {'kind': 'fill', 'selector': '#comment-name', 'value': 'Ada Lovelace', 'unique': true};
    expect(engine.stepsSent().first, name);
    expect(_step('Fill "Your name" with "Ada Lovelace", new each run'), findsOneWidget);
    await _tapAndSettle(tester, find.text('Save'));
    expect((engine.saved!['flow'] as List).where((s) => (s as Map)['kind'] == 'fill'), [name]);
  });

  testWidgets('undoing the form takes its variants with it', (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha');
    await _tapAndSettle(tester, find.text('Test this form'));
    await _tapAndSettle(tester, find.byKey(const Key('test-form-go')));
    await _tapAndSettle(tester, find.text('Undo'));
    expect(find.byKey(const Key('journey-variants')), findsNothing);
    expect(_step('Click "Post comment"'), findsNothing);
    await _tapAndSettle(tester, find.text('Save'));
    expect(engine.saved!.containsKey('variants'), isFalse);
    expect(engine.saved!['flow'], hasLength(2));
  });

  testWidgets('a form with a password field is never filled in a journey', (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha')..starterFillsPassword = true;
    await _tapAndSettle(tester, find.text('Test this form'));
    expect(find.textContaining('a journey never fills one'), findsOneWidget);
    expect(engine.stepsSent(), isEmpty);
  });

  testWidgets('a step of the form the walk refuses adds none of it', (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha');
    await _tapAndSettle(tester, find.text('Test this form'));
    engine.refuseNext = (403, 'production: this step submits a form');
    await _tapAndSettle(tester, find.byKey(const Key('test-form-go')));
    expect(find.text('Production: this step submits a form.'), findsOneWidget);
    expect(_step('Click "Post comment"'), findsNothing);
    expect(find.byKey(const Key('journey-variants')), findsNothing);
    expect(engine.paths('/rebuild'), isNotEmpty, reason: 'the walk is put back as the journey has it');
  });

  testWidgets('an idea that ends at a form points to Test this form', (tester) async {
    await _open(tester, idea: _idea(kind: 'form'));
    expect(find.textContaining('use Test this form'), findsOneWidget);
  });

  testWidgets('an idea opens with its steps, replayed in a walk before anything is saved', (tester) async {
    final engine = await _open(tester, idea: _idea());
    expect(engine.paths('/api/walks'), ['/api/walks']);
    expect(engine.paths('/rebuild'), ['/api/walks/w1/rebuild']);
    expect(engine.paths('/steps'), isEmpty);
    expect(engine.requests.last.$2['steps'], [
      {'kind': 'visit', 'url': '$_site/'},
      {'kind': 'capture', 'name': 'posts-journey-1-home'},
      {'kind': 'interact', 'selector': '#read-posts', 'action': 'click'},
      {'kind': 'capture', 'name': 'posts-journey-2-posts'},
      {'kind': 'interact', 'selector': '.post-1 a', 'action': 'click'},
      {'kind': 'capture', 'name': 'posts-journey-3-alpha'},
    ]);
    expect(find.text('Journey idea: Home › Read the posts › Alpha'), findsOneWidget);
    expect(_step('Click "Read the posts"'), findsOneWidget);
    expect(_step('Click "Alpha"'), findsOneWidget);
    expect(_step('capture: posts-journey-3-alpha'), findsOneWidget);
    expect(find.text('4  > you are here (/posts/alpha)'), findsOneWidget);
    expect(find.byKey(const Key('idea-form-note')), findsNothing);

    await _tapAndSettle(tester, find.text('Save'));
    expect(engine.saved!['name'], 'posts-journey');
    expect(engine.saved!['flow'], hasLength(6));
  });

  testWidgets('a form idea ends at the form and says what to do there', (tester) async {
    await _open(tester, idea: _idea(kind: 'form'));
    expect(find.byKey(const Key('idea-form-note')), findsOneWidget);
    expect(find.text('FIELDS (4)'), findsOneWidget);
  });

  testWidgets('an idea whose link no longer works marks that step', (tester) async {
    final engine = _Engine()..broken.add('.post-1 a');
    await _open(tester, idea: _idea(), engine: engine);
    expect(find.text('A step no longer works. Edit or remove it, or undo, to go on.'), findsOneWidget);
    expect(_step('This step could not run: no .post-1 a.'), findsOneWidget);
    await _tapAndSettle(tester, find.text('Undo'));
    expect(_step('Click "Alpha"'), findsNothing);
    expect(find.text('3  > you are here (/posts)'), findsOneWidget);
  });

  testWidgets('the ideas section lists each idea and opens the one tapped', (tester) async {
    final opened = <String>[];
    await tester.pumpWidget(MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(
        body: JourneyIdeasSection(
          ideas: [_idea(), _idea(kind: 'form')],
          onOpenIdea: (idea) => opened.add(idea.name),
        ),
      ),
    ));
    expect(find.text('Journey ideas'), findsOneWidget);
    expect(find.text('Home › Read the posts › Alpha'), findsOneWidget);
    expect(find.text('tests a form'), findsOneWidget);
    await tester.tap(find.text('Home › Read the posts › Alpha › test the form'));
    expect(opened, ['alpha-form-journey']);
  });

  testWidgets('opens a walk on the start page and lists what can be clicked', (tester) async {
    final engine = await _open(tester);
    expect(engine.paths('/api/walks'), ['/api/walks']);
    expect(engine.requests.first.$2, {'path': _projectPath, 'url': '$_site/'});
    expect(find.text('New journey: home-journey'), findsOneWidget);
    expect(_step('Start at /  (logged in)'), findsOneWidget);
    expect(_step('capture: home-journey-1-home'), findsOneWidget);
    expect(find.text('LINKS AND BUTTONS (2)'), findsOneWidget);
    expect(_listed('Read the posts'), findsOneWidget);
    expect(_outline('#read-posts'), findsOneWidget);
    expect(_outline('#hidden'), findsNothing, reason: 'a hidden link has no box to outline');
    expect(find.text('2  > you are here (/)'), findsOneWidget);
  });

  testWidgets('clicking an outline runs the click and captures the new page', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    expect(engine.stepsSent(), [
      {'kind': 'interact', 'selector': '#read-posts', 'action': 'click'},
    ]);
    expect(_step('Click "Read the posts"'), findsOneWidget);
    expect(_step('capture: home-journey-2-posts'), findsOneWidget);
    expect(find.text('3  > you are here (/posts)'), findsOneWidget);
    expect(find.textContaining('item 1 of 3 in a list'), findsOneWidget);
  });

  testWidgets('a list item asks once: this item by default, or this position', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    await tester.tap(_listed('Alpha'));
    await tester.pumpAndSettle();
    expect(find.text('"Alpha" is item 1 of 3 in a list.'), findsOneWidget);
    expect(find.text('This item, every run'), findsOneWidget);
    await _tapAndSettle(tester, find.text('Click'));
    expect(engine.stepsSent().last['selector'], '.post-1 a');
    expect(_step('Click "Alpha"'), findsOneWidget);
    expect(_step('capture: home-journey-3-alpha'), findsOneWidget);

    await _tapAndSettle(tester, find.text('Undo'));
    await tester.tap(_listed('Alpha'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('The 1st item of the list, every run'));
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.text('Click'));
    expect(engine.stepsSent().last['selector'], _position);
    expect(_step('Click the 1st item of the list'), findsOneWidget);
  });

  testWidgets('fields fill, choose, and check; a password is refused here', (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha');
    await tester.tap(_outline('#comment-name'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Value'), 'Ada');
    await _tapAndSettle(tester, find.text('Fill'));
    await tester.tap(_listed('Topic'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Praise').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bug').last);
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.text('Choose'));
    await tester.tap(_listed('I agree'));
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.text('Set'));
    final before = engine.requests.length;
    await tester.tap(_outline('#comment-pass'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Logins come from the project\'s saved login'), findsOneWidget);
    expect(engine.requests.length, before);

    expect(engine.stepsSent(), [
      {'kind': 'fill', 'selector': '#comment-name', 'value': 'Ada'},
      {'kind': 'interact', 'selector': '#topic', 'action': 'select_option', 'value': 'bug'},
      {'kind': 'interact', 'selector': '#agree', 'action': 'check'},
    ]);
    expect(_step('Fill "Your name" with "Ada"'), findsOneWidget);
    expect(_step('Choose "bug" in "Topic"'), findsOneWidget);
    expect(_step('Check "I agree"'), findsOneWidget);
    expect(find.textContaining('capture: '), findsOneWidget, reason: 'no new page, no new capture');
  });

  testWidgets('scroll and wait run in the walk; capture and check text are kept for the save', (tester) async {
    final engine = await _open(tester);
    await _tapAndSettle(tester, _add('Scroll'));
    await tester.tap(_add('Wait'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Seconds'), '5');
    await _tapAndSettle(tester, find.text('Add'));
    final sent = engine.requests.length;
    await tester.tap(_add('Capture'));
    await tester.pumpAndSettle();
    await tester.tap(_add('Check text'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Text the page shows'), 'Welcome');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(engine.requests.length, sent, reason: 'captures and checks change nothing in the browser');
    expect(engine.stepsSent(), [
      {'kind': 'scroll', 'to': 'bottom'},
      {'kind': 'wait', 'seconds': 5},
    ]);
    expect(_step('Scroll to the bottom'), findsOneWidget);
    expect(_step('Wait 5 s'), findsOneWidget);
    expect(_step('capture: home-journey-2-home'), findsOneWidget);
    expect(_step('Check the page shows "Welcome"'), findsOneWidget);
  });

  testWidgets('undo takes a click with its capture and replays the rest', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    await _tapAndSettle(tester, find.text('Undo'));
    expect(_step('Click "Read the posts"'), findsNothing);
    expect(_step('capture: home-journey-2-posts'), findsNothing);
    expect(engine.paths('/rebuild'), hasLength(1));
    expect(engine.requests.last.$2['steps'], [
      {'kind': 'visit', 'url': '$_site/'},
      {'kind': 'capture', 'name': 'home-journey-1-home'},
    ]);
    expect(find.text('2  > you are here (/)'), findsOneWidget);
  });

  testWidgets('editing an earlier step replays the journey and marks one that no longer works', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    await tester.tap(_listed('Alpha'));
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.text('Click'));

    engine.broken.add('.post-1 a');
    await tester.tap(find.byKey(const ValueKey('step-2')));
    await tester.pumpAndSettle();
    expect(find.text('The steps after it are kept and run again.'), findsOneWidget);
    await _tapAndSettle(tester, find.text('Cancel'));
    expect(engine.paths('/rebuild'), isEmpty);

    await tester.tap(_add('Wait'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Seconds'), '1');
    await _tapAndSettle(tester, find.text('Add'));
    await tester.tap(find.byKey(const ValueKey('step-4')));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Seconds'), '2');
    await _tapAndSettle(tester, find.text('Apply'));
    expect(engine.paths('/rebuild'), hasLength(1));
    expect(_step('This step could not run: no .post-1 a.'), findsOneWidget);
    expect(find.text('not run'), findsOneWidget);
    expect(find.text('A step no longer works. Edit or remove it, or undo, to go on.'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Scroll')).onPressed, isNull);

    await _tapAndSettle(tester, find.text('Save'));
    expect(find.text('A step no longer works: edit or remove it before saving.'), findsOneWidget);
    expect(engine.saved, isNull);

    await tester.tap(find.byKey(const ValueKey('step-3')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('The 1st item of the list, every run'));
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.text('Apply'));
    expect(engine.paths('/rebuild'), hasLength(2));
    expect((engine.requests.last.$2['steps'] as List)[4], {
      'kind': 'interact',
      'selector': _position,
      'action': 'click',
    });
    expect(_step('Wait 2 s'), findsOneWidget);
    expect(find.text('not run'), findsNothing);
    expect(find.text('5  > you are here (/posts/alpha)'), findsOneWidget);
  });

  testWidgets('removing a step removes the capture it added', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    await tester.tap(find.byKey(const ValueKey('step-2')));
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.text('Remove step'));
    expect(_step('capture: home-journey-2-posts'), findsNothing);
    expect(engine.paths('/rebuild'), hasLength(1));
  });

  testWidgets('renaming renames the captures; save sends the journey as a test and offers a run', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Journey name'), 'blog-to-post');
    await tester.pump();
    expect(_step('capture: blog-to-post-2-posts'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove capture blog-to-post-1-home'));
    await tester.pump();
    expect(_step('capture: blog-to-post-1-posts'), findsOneWidget);

    await _tapAndSettle(tester, find.text('Save'));
    expect(engine.saved, {
      'name': 'blog-to-post',
      'flow': [
        {'kind': 'visit', 'url': '$_site/'},
        {'kind': 'interact', 'selector': '#read-posts', 'action': 'click'},
        {'kind': 'capture', 'name': 'blog-to-post-1-posts'},
      ],
    });
    expect(find.text('Saved "blog-to-post"'), findsOneWidget);
    await _tapAndSettle(tester, find.text('Run now'));
    expect(engine.ran, ['tests/blog-to-post.json']);
    expect(engine.closed, ['w1'], reason: 'leaving the builder closes its walk');
  });

  testWidgets('⌘S saves a new journey, and Enter runs it', (tester) async {
    final engine = await _open(tester);
    await pressCommand(tester, LogicalKeyboardKey.keyR);
    await tester.pump();
    expect(find.text('Save the journey first (⌘S), then run it.'), findsOneWidget);
    await pressCommand(tester, LogicalKeyboardKey.keyS);
    await _settle(tester);
    await tester.pumpAndSettle();
    expect(engine.saved!['name'], 'home-journey');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);
    await tester.pumpAndSettle();
    expect(engine.ran, ['tests/home-journey.json']);
  });

  testWidgets('a refused save says why and keeps the journey', (tester) async {
    final engine = await _open(tester)
      ..saveRefusal = 'capture home-journey-1-home is used by tests/other.json';
    await _tapAndSettle(tester, find.text('Save'));
    expect(find.text('Capture home-journey-1-home is used by tests/other.json.'), findsOneWidget);
    expect(_step('Start at /  (logged in)'), findsOneWidget);
    expect(engine.closed, isEmpty);
  });

  testWidgets('a refused step says why and adds nothing', (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha')
      ..refuseNext = (403, 'production: this step submits a form');
    await _tapAndSettle(tester, _outline('#comment-submit'));
    expect(find.text('Production: this step submits a form.'), findsOneWidget);
    expect(_step('Click "Post comment"'), findsNothing);
    expect(engine.stepsSent(), hasLength(1));
  });

  testWidgets('a walk the engine closed is opened again and replayed before the step', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    engine.gone.add('w1');
    await tester.tap(_listed('Alpha'));
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.text('Click'));
    expect(engine.paths('/api/walks'), ['/api/walks', '/api/walks']);
    expect(engine.paths('/rebuild'), ['/api/walks/w2/rebuild']);
    expect(engine.paths('/steps').last, '/api/walks/w2/steps');
    expect(_step('Click "Alpha"'), findsOneWidget);
    expect(find.text('4  > you are here (/posts/alpha)'), findsOneWidget);
  });

  testWidgets('Record in a browser replays the journey so far and steps join the list live', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    await _tapAndSettle(tester, find.text('Record in a browser'));
    expect(engine.recordStarts.single['path'], _projectPath);
    expect(engine.recordStarts.single['steps'], [
      {'kind': 'visit', 'url': '$_site/'},
      {'kind': 'capture', 'name': 'home-journey-1-home'},
      {'kind': 'interact', 'selector': '#read-posts', 'action': 'click'},
      {'kind': 'capture', 'name': 'home-journey-2-posts'},
    ]);
    expect(find.text('Opening the browser window…'), findsOneWidget);
    expect(find.textContaining('replays the journey so far (2 steps)'), findsOneWidget);

    await _emit(tester, engine, [
      {'event': 'recording_opening', 'url': '$_site/', 'replaying': 4},
      {'event': 'recording_started', 'url': '$_site/posts', 'replayed': [], 'failed_at': null},
    ]);
    expect(find.text('Recording in the browser window'), findsOneWidget);
    expect(find.text('3  > recording (/posts)'), findsOneWidget);

    await _emit(tester, engine, [
      {
        'event': 'step_recorded',
        'index': 0,
        'step': {'kind': 'interact', 'selector': '.post-1 a', 'action': 'click'},
        'target': 'Alpha',
        'list': {'selector': _position, 'index': 1, 'count': 3},
        'item_selector': '.post-1 a',
      },
      {'event': 'page_changed', 'url': '$_site/posts/alpha'},
      {
        'event': 'step_recorded',
        'index': 1,
        'step': {'kind': 'fill', 'selector': '#comment-name', 'value': 'Ad'},
        'target': 'Your name',
      },
      {
        'event': 'step_recorded',
        'index': 1,
        'replaces': 1,
        'step': {'kind': 'fill', 'selector': '#comment-name', 'value': 'Ada Lovelace'},
        'target': 'Your name',
      },
      {'event': 'recording_note', 'after': 2, 'reason': 'reload', 'message': 'Reloaded /posts/alpha; nothing was recorded.'},
    ]);
    expect(_step('Click "Alpha"'), findsOneWidget);
    expect(_step('capture: home-journey-3-alpha'), findsOneWidget, reason: 'a new page gets a capture');
    expect(_step('Fill "Your name" with "Ada Lovelace"'), findsOneWidget);
    expect(_step('Fill "Your name" with "Ad"'), findsNothing, reason: 'the field filled again replaces its fill');
    expect(_step('Reloaded /posts/alpha; nothing was recorded.'), findsOneWidget);
    expect(find.text('5  > recording (/posts/alpha)'), findsOneWidget);
    expect(engine.paths('/steps'), hasLength(1), reason: 'recorded steps are not run in the walk');

    bool enabled(Finder f) => tester.widget<ButtonStyleButton>(f).enabled;
    expect(enabled(find.ancestor(of: find.text('Save'), matching: find.bySubtype<FilledButton>())), isFalse);
    expect(enabled(find.byKey(const Key('add-Scroll'))), isFalse);
    expect(enabled(find.byKey(const Key('add-Test this form'))), isFalse);
    expect(enabled(find.byKey(const Key('record'))), isFalse);
    expect(enabled(find.ancestor(of: find.text('Undo'), matching: find.bySubtype<TextButton>())), isFalse);

    await _tapAndSettle(tester, find.text('Stop recording'));
    expect(engine.paths('/done'), ['/api/jobs/rec1/done']);
    expect(find.byKey(const Key('recording-panel')), findsNothing);
    expect(engine.paths('/rebuild'), hasLength(1), reason: 'the whole journey replays in the walk');
    expect(engine.requests.last.$2['steps'], [
      {'kind': 'visit', 'url': '$_site/'},
      {'kind': 'capture', 'name': 'home-journey-1-home'},
      {'kind': 'interact', 'selector': '#read-posts', 'action': 'click'},
      {'kind': 'capture', 'name': 'home-journey-2-posts'},
      {'kind': 'interact', 'selector': '.post-1 a', 'action': 'click'},
      {'kind': 'capture', 'name': 'home-journey-3-alpha'},
      {'kind': 'fill', 'selector': '#comment-name', 'value': 'Ada Lovelace'},
    ]);
    expect(find.text('5  > you are here (/posts/alpha)'), findsOneWidget);
    expect(_step('Reloaded /posts/alpha; nothing was recorded.'), findsOneWidget,
        reason: 'notes stay beside their steps until the builder closes');

    await _tapAndSettle(tester, find.byKey(const ValueKey('step-3')));
    expect(find.text('The 1st item of the list, every run'), findsOneWidget,
        reason: 'a recorded list click can follow its position instead');
  });

  testWidgets('Capture, Check text, and Wait add steps at the page the window is on', (tester) async {
    final engine = await _recording(tester);
    await _emit(tester, engine, [{'event': 'page_changed', 'url': '$_site/posts'}]);
    await tester.tap(_add('Capture'));
    await tester.pumpAndSettle();
    await tester.tap(_add('Check text'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Text the page shows'), 'Posts');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.tap(_add('Wait'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Seconds'), '5');
    await _tapAndSettle(tester, find.text('Add'));
    expect(_step('capture: home-journey-2-posts'), findsOneWidget);
    expect(_step('Check the page shows "Posts"'), findsOneWidget);
    expect(_step('Wait 5 s'), findsOneWidget);
    expect(engine.paths('/steps'), isEmpty, reason: 'the walk waits for the recording to end');

    await _tapAndSettle(tester, find.text('Stop recording'));
    expect(engine.requests.last.$2['steps'], [
      {'kind': 'visit', 'url': '$_site/'},
      {'kind': 'capture', 'name': 'home-journey-1-home'},
      {'kind': 'capture', 'name': 'home-journey-2-posts'},
      {'kind': 'expect', 'check': 'text_visible', 'text': 'Posts'},
      {'kind': 'wait', 'seconds': 5},
    ]);
  });

  testWidgets('closing the window keeps the steps and marks one that does not replay', (tester) async {
    final engine = await _recording(tester)
      ..broken.add('#gone');
    await _emit(tester, engine, [
      {
        'event': 'step_recorded',
        'index': 0,
        'step': {'kind': 'interact', 'selector': '#gone', 'action': 'click'},
        'target': 'Gone soon',
      },
    ]);
    engine.closeWindow();
    await _settle(tester);
    await tester.pumpAndSettle();
    expect(engine.paths('/done'), isEmpty);
    expect(find.byKey(const Key('recording-panel')), findsNothing);
    expect(_step('Click "Gone soon"'), findsOneWidget);
    expect(find.text('A step no longer works. Edit or remove it, or undo, to go on.'), findsOneWidget);
  });

  testWidgets('discarding drops every step added since recording began', (tester) async {
    final engine = await _recording(tester);
    await _emit(tester, engine, [
      {
        'event': 'step_recorded',
        'index': 0,
        'step': {'kind': 'interact', 'selector': '#read-posts', 'action': 'click'},
        'target': 'Read the posts',
      },
      {'event': 'page_changed', 'url': '$_site/posts'},
    ]);
    await tester.tap(_add('Capture'));
    await tester.pumpAndSettle();
    expect(_step('Click "Read the posts"'), findsOneWidget);
    await _tapAndSettle(tester, find.text('Discard what it recorded'));
    expect(engine.paths('/cancel'), ['/api/jobs/rec1/cancel']);
    expect(_step('Click "Read the posts"'), findsNothing);
    expect(find.textContaining('capture: home-journey-2'), findsNothing);
    expect(engine.paths('/rebuild'), isEmpty, reason: 'the walk never moved');
    expect(find.text('2  > you are here (/)'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);

    await _tapAndSettle(tester, find.text('Undo'));
    expect(_step('Click "Read the posts"'), findsOneWidget, reason: 'what was discarded comes back');
    expect(engine.paths('/rebuild'), hasLength(1), reason: 'and the walk catches up with it');
  });

  testWidgets('a recording the engine refuses says why', (tester) async {
    final engine = await _open(tester)
      ..recordRefusal = 'this project already has a recording open (job abc); stop it before starting another';
    await _tapAndSettle(tester, find.text('Record in a browser'));
    expect(find.textContaining('already has a recording open'), findsOneWidget);
    expect(find.byKey(const Key('recording-panel')), findsNothing);
    expect(tester.widget<ButtonStyleButton>(find.byKey(const Key('record'))).enabled, isTrue);
    expect(engine.recordStarts, isEmpty);
  });

  testWidgets('a journey that does not replay in the window records nothing', (tester) async {
    final engine = await _open(tester);
    await _tapAndSettle(tester, find.text('Record in a browser'));
    await _emit(tester, engine, [
      {'event': 'recording_started', 'url': '$_site/', 'replayed': [], 'failed_at': 2},
    ]);
    expect(engine.paths('/cancel'), ['/api/jobs/rec1/cancel']);
    expect(find.textContaining('did not replay in the recording window'), findsOneWidget);
    expect(find.byKey(const Key('recording-panel')), findsNothing);
  });

  testWidgets('leaving the builder while recording closes the window', (tester) async {
    final engine = await _recording(tester);
    Navigator.of(tester.element(find.byType(JourneyBuilderScreen))).pop();
    await tester.pumpAndSettle();
    await _settle(tester);
    expect(find.text('open'), findsOneWidget);
    expect(engine.paths('/cancel'), ['/api/jobs/rec1/cancel']);
  });

  testWidgets('leaving asks nothing and keeps the journey, which opens again as it was', (tester) async {
    await _open(tester);
    await _tapAndSettle(tester, _listed('Read the posts'));
    await _tapAndSettle(tester, _add('Capture'));
    await _leave(tester);
    expect(find.text('open'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    final draft = _draftsLeft(tester).single;
    expect(draft.kind, DraftKind.journey);
    expect(draft.title, 'home-journey');

    final engine = await _open(tester, draft: draft);
    expect(engine.paths('/rebuild'), hasLength(1));
    expect(_step('Click "Read the posts"'), findsOneWidget);
    expect(_onCard(2, 'Posts'), findsOneWidget);
    await _tapAndSettle(tester, _add('Scroll'));
    await _tapAndSettle(tester, find.text('Save'));
    expect((engine.saved!['flow'] as List).map((s) => (s as Map)['kind']),
        ['visit', 'capture', 'interact', 'capture', 'capture', 'scroll']);
    await _tapAndSettle(tester, find.text('Back to project'));
    expect(_draftsLeft(tester), isEmpty, reason: 'a saved journey is no draft');
  });

  testWidgets('a journey not changed, or put back as it was, leaves no draft', (tester) async {
    await _open(tester);
    await _leave(tester);
    expect(_draftsLeft(tester), isEmpty);

    await _open(tester);
    await _tapAndSettle(tester, _listed('Read the posts'));
    await _tapAndSettle(tester, find.text('Undo'));
    await _leave(tester);
    expect(_draftsLeft(tester), isEmpty);
  });

  testWidgets('leaving while recording keeps what it recorded', (tester) async {
    final engine = await _recording(tester);
    await _emit(tester, engine, [
      {
        'event': 'step_recorded',
        'index': 0,
        'step': {'kind': 'interact', 'selector': '#read-posts', 'action': 'click'},
        'target': 'Read the posts',
      },
      {'event': 'page_changed', 'url': '$_site/posts'},
    ]);
    await _leave(tester);
    final steps = (_draftsLeft(tester).single.data['steps'] as List).cast<Map>();
    expect(steps.map((s) => (s['step'] as Map)['kind']), ['visit', 'capture', 'interact', 'capture']);
  });

  testWidgets('undo and redo cover an edit and a removal, from the keyboard too', (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha');
    await _tapAndSettle(tester, _listed('Your name'));
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'Ada');
    await _tapAndSettle(tester, find.text('Fill'));
    await _tapAndSettle(tester, _step('Fill "Your name" with "Ada"'));
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'Grace');
    await _tapAndSettle(tester, find.text('Apply'));
    expect(_step('Fill "Your name" with "Grace"'), findsOneWidget);

    await _undoKeys(tester);
    expect(_step('Fill "Your name" with "Ada"'), findsOneWidget, reason: 'the edit, not the step');
    final replayed = engine.requests.lastWhere((r) => r.$1.endsWith('/rebuild')).$2['steps'] as List;
    expect((replayed[2] as Map)['value'], 'Ada', reason: 'the page is walked again');
    await _undoKeys(tester, redo: true);
    expect(_step('Fill "Your name" with "Grace"'), findsOneWidget);

    await _tapAndSettle(tester, _step('Fill "Your name" with "Grace"'));
    await _tapAndSettle(tester, find.text('Remove step'));
    expect(_step('Fill "Your name" with "Grace"'), findsNothing);
    await _undoKeys(tester);
    expect(_step('Fill "Your name" with "Grace"'), findsOneWidget);

    final replays = engine.paths('/rebuild').length;
    await tester.tap(find.widgetWithText(TextField, 'Journey name'));
    await tester.pump();
    await _undoKeys(tester);
    expect(_step('Fill "Your name" with "Grace"'), findsOneWidget, reason: 'in a text field ⌘Z is the field\'s');
    expect(engine.paths('/rebuild'), hasLength(replays));
  });

  testWidgets('a step of a form\'s test says what goes with it, and undo brings it all back', (tester) async {
    await _open(tester, start: '$_site/posts/alpha');
    await _tapAndSettle(tester, _add('Test this form'));
    await _tapAndSettle(tester, find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
    expect(find.byKey(const Key('journey-variants')), findsOneWidget);
    await _tapAndSettle(tester, _step('Fill "Your name" with "Ada Lovelace"'));
    expect(
      tester.widget<Text>(find.byKey(const Key('also-removed'))).data,
      'This step is part of the form\'s test. Removing it removes the whole test: '
      'its 3 steps, its capture and its 2 variants.',
    );
    await _tapAndSettle(tester, find.text('Remove the form\'s test'));
    expect(find.byKey(const Key('journey-variants')), findsNothing);
    await _tapAndSettle(tester, find.text('Undo'));
    expect(find.byKey(const Key('journey-variants')), findsOneWidget);
    expect(_step('Fill "Your name" with "Ada Lovelace"'), findsOneWidget);
  });

  testWidgets('a saved journey opens replayed, with its steps named, and saves over itself',
      (tester) async {
    final engine = await _open(tester, edit: _savedJourney);
    expect(find.text('Edit: tour'), findsOneWidget);
    expect(_step('Click "Read the posts"'), findsOneWidget);
    expect(_step('Click "Alpha"'), findsOneWidget);
    expect(_step('Fill "Your name" with "Ada"'), findsOneWidget);
    expect(tester.widget<TextField>(find.widgetWithText(TextField, 'Journey name')).enabled, isFalse);
    final save = find.ancestor(of: find.text('Save changes'), matching: find.bySubtype<FilledButton>());
    expect(tester.widget<FilledButton>(save).enabled, isFalse);
    expect(find.text('Run'), findsOneWidget);

    await _goTo(tester, '/posts');
    expect(tester.widget<FilledButton>(save).enabled, isTrue);
    await _tapAndSettle(tester, find.text('Save changes'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(engine.edited, (true, false));
    final sent = engine.requests.lastWhere((r) => r.$1 == '/api/projects/tests/save').$2;
    expect((sent['filename'], sent['force'], sent['version']), ('tests/tour.json', true, 'v1'));
    expect(engine.saved!['viewports'], _savedJourney.test['viewports']);
    final flow = (engine.saved!['flow'] as List).cast<Map<String, dynamic>>();
    expect(flow.take(7), _savedJourney.test['flow']);
    expect({for (final s in flow) if (s['kind'] == 'capture') s['name']}, hasLength(4));
    expect(_draftsLeft(tester), isEmpty);
  });

  testWidgets('changes to a saved journey left unsaved come back, and start over drops them',
      (tester) async {
    await _open(tester, edit: _savedJourney);
    await _goTo(tester, '/posts');
    await _leave(tester);
    final draft = _draftsLeft(tester).single;
    expect((draft.test, draft.title), ('tests/tour.json', 'tour'));

    await tester.tap(find.text('open'));
    await tester.pump();
    await _settle(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('resumed-note')), findsOneWidget);
    expect(_card(4), findsOneWidget);
    await _tapAndSettle(tester, find.byKey(const Key('start-over')));
    expect(_card(4), findsNothing);
    expect(find.byKey(const Key('resumed-note')), findsNothing);
    expect(_draftsLeft(tester), isEmpty);
    await _undoKeys(tester);
    expect(_card(4), findsOneWidget);
  });

  testWidgets('a page offers to start a journey there', (tester) async {
    var started = 0;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiProvider.overrideWithValue(FuzzmarkApi(
          baseUri: Uri.parse('http://engine'),
          client: MockClient((_) async => http.Response(jsonEncode({'pages': []}), 200)),
        )),
      ],
      child: MaterialApp(
        theme: buildLightTheme(),
        home: PageScreen(
          projectPath: _projectPath,
          page: ScannedPage.fromJson({'url': '$_site/posts', 'depth': 1, 'title': 'Posts'}),
          onNewTest: () {},
          onRunTest: (_) {},
          onOpenTest: (_) {},
          onStartJourney: () => started++,
        ),
      ),
    ));
    await tester.tap(find.text('Start a journey here'));
    expect(started, 1);
  });
}

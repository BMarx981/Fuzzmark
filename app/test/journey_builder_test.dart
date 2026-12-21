import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/journey_builder_screen.dart';
import 'package:fuzzmark_app/screens/page_screen.dart';
import 'package:fuzzmark_app/screens/pages_section.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';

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
  String? saveRefusal;
  var walks = 0;
  var path = '/';

  /// Selectors that no longer work on a rebuild.
  final broken = <String>{};

  /// Walk ids the engine has closed on its own.
  final gone = <String>{};

  /// A refusal for the next step: (status, message).
  (int, String)? refuseNext;

  /// Whether the starter test fills the password field too.
  var starterFillsPassword = false;

  /// Whether the starter test makes the name new each run.
  var starterUnique = false;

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

  String? _move(Map<String, dynamic> step) {
    if (step['kind'] == 'interact' && step['action'] == 'click') {
      final to = _links[step['selector']];
      if (to == null) return 'no link ${step['selector']}';
      path = to;
    }
    return null;
  }

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient((request) async {
          final body = request.body.isEmpty
              ? <String, dynamic>{}
              : jsonDecode(request.body) as Map<String, dynamic>;
          final route = request.url.path;
          requests.add((route, body));
          http.Response reply(Object json, [int status = 200]) => http.Response(jsonEncode(json), status);
          final id = route.split('/').length > 3 ? route.split('/')[3] : null;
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
            final steps = (body['steps'] as List).cast<Map<String, dynamic>>();
            path = Uri.parse(steps.first['url'] as String).path;
            if (path.isEmpty) path = '/';
            int? failedAt;
            final results = <Map<String, dynamic>>[];
            for (final (i, step) in steps.indexed) {
              if (failedAt != null) {
                results.add({'step': step, 'status': 'not-run'});
              } else if (step['kind'] == 'capture' || step['kind'] == 'expect') {
                results.add({'step': step, 'status': 'skipped'});
              } else if (broken.contains(step['selector'])) {
                failedAt = i;
                results.add({'step': step, 'status': 'failed', 'error': 'step $i could not run: no ${step['selector']}'});
              } else {
                _move(step);
                results.add({'step': step, 'status': 'ok'});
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
        }),
      );
}

/// Lets the fake engine's answers arrive and the screen rebuild.
Future<void> _settle(WidgetTester tester) async {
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
                  project: FuzzmarkProject.fromJson(_projectJson),
                  startUrl: idea?.steps.first.url ?? start,
                  idea: idea,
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
  return e;
}

Future<void> _tapAndSettle(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pump();
  await _settle(tester);
  await tester.pumpAndSettle();
}

Finder _outline(String selector) => find.byKey(ValueKey('outline-$selector'));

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

void main() {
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
    expect(find.text('Fill "Your name" with "Ada Lovelace"'), findsOneWidget);
    expect(find.text('Click "Post comment"'), findsOneWidget);
    expect(find.text('capture: alpha-journey-2-alpha'), findsOneWidget);
    expect(find.byKey(const Key('journey-variants')), findsOneWidget);
    expect(find.textContaining('a run submits it 3 times'), findsOneWidget);

    await _tapAndSettle(tester, find.text('Save'));
    expect(engine.saved!['variants'], [
      {'id': 'name-blank', 'fill': {'#comment-name': {'value': '', 'expect': 'rejected'}}},
      {'id': 'topic-option-bug', 'interact': {'#topic': {'value': 'bug', 'expect': 'accepted'}}},
    ]);
    expect((engine.saved!['flow'] as List).length, 6);
  });

  testWidgets('Test this form keeps a value that is new each run', (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha')..starterUnique = true;
    await _tapAndSettle(tester, find.text('Test this form'));
    await _tapAndSettle(tester, find.byKey(const Key('test-form-go')));
    final name = {'kind': 'fill', 'selector': '#comment-name', 'value': 'Ada Lovelace', 'unique': true};
    expect(engine.stepsSent().first, name);
    expect(find.text('Fill "Your name" with "Ada Lovelace", new each run'), findsOneWidget);
    await _tapAndSettle(tester, find.text('Save'));
    expect((engine.saved!['flow'] as List).where((s) => (s as Map)['kind'] == 'fill'), [name]);
  });

  testWidgets('undoing the form takes its variants with it', (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha');
    await _tapAndSettle(tester, find.text('Test this form'));
    await _tapAndSettle(tester, find.byKey(const Key('test-form-go')));
    await _tapAndSettle(tester, find.text('Undo last step'));
    expect(find.byKey(const Key('journey-variants')), findsNothing);
    expect(find.text('Click "Post comment"'), findsNothing);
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
    expect(find.text('production: this step submits a form'), findsOneWidget);
    expect(find.text('Click "Post comment"'), findsNothing);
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
    expect(find.text('Click "Read the posts"'), findsOneWidget);
    expect(find.text('Click "Alpha"'), findsOneWidget);
    expect(find.text('capture: posts-journey-3-alpha'), findsOneWidget);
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
    expect(find.text('This step could not run: no .post-1 a'), findsOneWidget);
    await _tapAndSettle(tester, find.text('Undo last step'));
    expect(find.text('Click "Alpha"'), findsNothing);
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
    expect(find.text('form'), findsOneWidget);
    await tester.tap(find.text('Home › Read the posts › Alpha › test the form'));
    expect(opened, ['alpha-form-journey']);
  });

  testWidgets('opens a walk on the start page and lists what can be clicked', (tester) async {
    final engine = await _open(tester);
    expect(engine.paths('/api/walks'), ['/api/walks']);
    expect(engine.requests.first.$2, {'path': _projectPath, 'url': '$_site/'});
    expect(find.text('New journey: home-journey'), findsOneWidget);
    expect(find.text('Start at /  (logged in)'), findsOneWidget);
    expect(find.text('capture: home-journey-1-home'), findsOneWidget);
    expect(find.text('LINKS AND BUTTONS (2)'), findsOneWidget);
    expect(find.text('Read the posts'), findsOneWidget);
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
    expect(find.text('Click "Read the posts"'), findsOneWidget);
    expect(find.text('capture: home-journey-2-posts'), findsOneWidget);
    expect(find.text('3  > you are here (/posts)'), findsOneWidget);
    expect(find.textContaining('item 1 of 3 in a list'), findsOneWidget);
  });

  testWidgets('a list item asks once: this item by default, or this position', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    await tester.tap(find.text('Alpha'));
    await tester.pumpAndSettle();
    expect(find.text('"Alpha" is item 1 of 3 in a list.'), findsOneWidget);
    expect(find.text('This item, every run'), findsOneWidget);
    await _tapAndSettle(tester, find.text('Click'));
    expect(engine.stepsSent().last['selector'], '.post-1 a');
    expect(find.text('Click "Alpha"'), findsOneWidget);
    expect(find.text('capture: home-journey-3-alpha'), findsOneWidget);

    await _tapAndSettle(tester, find.text('Undo last step'));
    await tester.tap(find.text('Alpha'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('The 1st item of the list, every run'));
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.text('Click'));
    expect(engine.stepsSent().last['selector'], _position);
    expect(find.text('Click the 1st item of the list'), findsOneWidget);
  });

  testWidgets('fields fill, choose, and check; a password is refused here', (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha');
    await tester.tap(_outline('#comment-name'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Value'), 'Ada');
    await _tapAndSettle(tester, find.text('Fill'));
    await tester.tap(find.text('Topic'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Praise').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bug').last);
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.text('Choose'));
    await tester.tap(find.text('I agree'));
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
    expect(find.text('Fill "Your name" with "Ada"'), findsOneWidget);
    expect(find.text('Choose "bug" in "Topic"'), findsOneWidget);
    expect(find.text('Check "I agree"'), findsOneWidget);
    expect(find.textContaining('capture: '), findsOneWidget, reason: 'no new page, no new capture');
  });

  testWidgets('the add buttons sit two to a row, with Test this form across the pane', (tester) async {
    await _open(tester);
    final widths = [
      for (final k in ['Scroll', 'Wait', 'Capture', 'Check text'])
        tester.getSize(find.byKey(Key('add-$k'))).width,
    ];
    expect(widths.toSet().length, 1, reason: 'the four small buttons are one width');
    expect(tester.getTopLeft(find.byKey(const Key('add-Scroll'))).dy,
        tester.getTopLeft(find.byKey(const Key('add-Capture'))).dy);
    expect(tester.getTopLeft(find.byKey(const Key('add-Wait'))).dy,
        greaterThan(tester.getTopLeft(find.byKey(const Key('add-Scroll'))).dy));
    expect(tester.getSize(find.byKey(const Key('add-Test this form'))).width,
        greaterThan(widths.first * 2));
  });

  testWidgets('scroll and wait run in the walk; capture and check text are kept for the save', (tester) async {
    final engine = await _open(tester);
    await _tapAndSettle(tester, find.text('Scroll'));
    await tester.tap(find.text('Wait'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Seconds'), '5');
    await _tapAndSettle(tester, find.text('Add'));
    final sent = engine.requests.length;
    await tester.tap(find.text('Capture'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Check text'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Text the page shows'), 'Welcome');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(engine.requests.length, sent, reason: 'captures and checks change nothing in the browser');
    expect(engine.stepsSent(), [
      {'kind': 'scroll', 'to': 'bottom'},
      {'kind': 'wait', 'seconds': 5},
    ]);
    expect(find.text('Scroll to the bottom'), findsOneWidget);
    expect(find.text('Wait 5 s'), findsOneWidget);
    expect(find.text('capture: home-journey-2-home'), findsOneWidget);
    expect(find.text('Check the page shows "Welcome"'), findsOneWidget);
  });

  testWidgets('undo takes a click with its capture and replays the rest', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    await _tapAndSettle(tester, find.text('Undo last step'));
    expect(find.text('Click "Read the posts"'), findsNothing);
    expect(find.text('capture: home-journey-2-posts'), findsNothing);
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
    await tester.tap(find.text('Alpha'));
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.text('Click'));

    engine.broken.add('.post-1 a');
    await tester.tap(find.byKey(const ValueKey('step-2')));
    await tester.pumpAndSettle();
    expect(find.text('The steps after it are kept and run again.'), findsOneWidget);
    await _tapAndSettle(tester, find.text('Cancel'));
    expect(engine.paths('/rebuild'), isEmpty);

    await tester.tap(find.text('Wait'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Seconds'), '1');
    await _tapAndSettle(tester, find.text('Add'));
    await tester.tap(find.byKey(const ValueKey('step-4')));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Seconds'), '2');
    await _tapAndSettle(tester, find.text('Apply'));
    expect(engine.paths('/rebuild'), hasLength(1));
    expect(find.text('This step could not run: no .post-1 a'), findsOneWidget);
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
    expect(find.text('Wait 2 s'), findsOneWidget);
    expect(find.text('not run'), findsNothing);
    expect(find.text('5  > you are here (/posts/alpha)'), findsOneWidget);
  });

  testWidgets('removing a step removes the capture it added', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    await tester.tap(find.byKey(const ValueKey('step-2')));
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.text('Remove step'));
    expect(find.text('capture: home-journey-2-posts'), findsNothing);
    expect(engine.paths('/rebuild'), hasLength(1));
  });

  testWidgets('renaming renames the captures; save sends the journey as a test and offers a run', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Journey name'), 'blog-to-post');
    await tester.pump();
    expect(find.text('capture: blog-to-post-2-posts'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove capture blog-to-post-1-home'));
    await tester.pump();
    expect(find.text('capture: blog-to-post-1-posts'), findsOneWidget);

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

  testWidgets('a refused save says why and keeps the journey', (tester) async {
    final engine = await _open(tester)
      ..saveRefusal = 'capture home-journey-1-home is used by tests/other.json';
    await _tapAndSettle(tester, find.text('Save'));
    expect(find.text('capture home-journey-1-home is used by tests/other.json'), findsOneWidget);
    expect(find.text('Start at /  (logged in)'), findsOneWidget);
    expect(engine.closed, isEmpty);
  });

  testWidgets('a refused step says why and adds nothing', (tester) async {
    final engine = await _open(tester, start: '$_site/posts/alpha')
      ..refuseNext = (403, 'production: this step submits a form');
    await _tapAndSettle(tester, _outline('#comment-submit'));
    expect(find.text('production: this step submits a form'), findsOneWidget);
    expect(find.text('Click "Post comment"'), findsNothing);
    expect(engine.stepsSent(), hasLength(1));
  });

  testWidgets('a walk the engine closed is opened again and replayed before the step', (tester) async {
    final engine = await _open(tester);
    await _toPosts(tester);
    engine.gone.add('w1');
    await tester.tap(find.text('Alpha'));
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.text('Click'));
    expect(engine.paths('/api/walks'), ['/api/walks', '/api/walks']);
    expect(engine.paths('/rebuild'), ['/api/walks/w2/rebuild']);
    expect(engine.paths('/steps').last, '/api/walks/w2/steps');
    expect(find.text('Click "Alpha"'), findsOneWidget);
    expect(find.text('4  > you are here (/posts/alpha)'), findsOneWidget);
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
          onClose: () {},
          onNewTest: () {},
          onRunTest: (_) {},
          onStartJourney: () => started++,
        ),
      ),
    ));
    await tester.tap(find.text('Start a journey here'));
    expect(started, 1);
  });
}

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/help/help.dart';
import 'package:fuzzmark_app/help/help_panel.dart';
import 'package:fuzzmark_app/screens/journey_builder_screen.dart';
import 'package:fuzzmark_app/screens/jump_dialog.dart';
import 'package:fuzzmark_app/screens/page_screen.dart';
import 'package:fuzzmark_app/screens/pages_section.dart';
import 'package:fuzzmark_app/screens/project_frame.dart';
import 'package:fuzzmark_app/screens/project_screen.dart';
import 'package:fuzzmark_app/screens/project_sidebar.dart';
import 'package:fuzzmark_app/screens/results_screen.dart';
import 'package:fuzzmark_app/screens/test_builder_screen.dart';
import 'package:fuzzmark_app/screens/test_table.dart';
import 'package:fuzzmark_app/state/drafts.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/sidebar.dart';
import 'package:fuzzmark_app/theme.dart';
import 'package:fuzzmark_app/theme/fuzzmark_tokens.dart';
import 'package:fuzzmark_app/theme/fuzzmark_widgets.dart';

import 'frame_helpers.dart';

const _path = '/work/bakery/project.json';
const _base = 'http://bakery.test/';
const _form = 'tests/contact-form.json';
const _journey = 'tests/order-journey.json';
const _new = 'tests/search.json';

double _ago(Duration d) => DateTime.now().subtract(d).millisecondsSinceEpoch / 1000;

class _Engine {
  bool scanned = true;
  bool attention = true;
  Map<String, int> result = {'security': 2, 'findings': 1, 'review': 3};

  /// A test of the project whose file the engine can't read.
  String? unreadable;
  final jobEvents = StreamController<List<int>>();
  final calls = <String>[];

  void push(Map<String, dynamic> event) =>
      jobEvents.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));

  Map<String, dynamic> get project => {
        'path': _path,
        'name': 'Bakery',
        'base_url': _base,
        if (scanned) 'scan': 'scan.json',
        'tests': [_form, _journey, _new, ?unreadable],
      };

  Map<String, dynamic> _page(String path, String title, int fields) => {
        'url': '$_base$path',
        'depth': 0,
        'title': title,
        'field_count': fields,
        'ctas': <Object>[],
        'tests': <Object>[],
      };

  Map<String, dynamic> get _next => {
        'items': [
          {
            'kind': 'findings',
            'title': '2 findings in contact-form',
            'test': _form,
            'count': 2,
            'action': 'open-report',
          },
        ],
        'more': 0,
        'marks': <String, Object>{},
        'tests': [
          {
            'path': _form,
            'name': 'contact-form',
            'kind': 'form',
            'journey': false,
            'variants': 15,
            'captures': 1,
            'ran_at': _ago(const Duration(minutes: 14)),
            'attention': attention,
            'result': result,
          },
          {
            'path': _journey,
            'name': 'order-journey',
            'kind': 'journey',
            'journey': true,
            'captures': 7,
            'ran_at': _ago(const Duration(days: 1, minutes: 1)),
            'attention': false,
            'result': <String, Object>{},
          },
          {'path': _new, 'name': 'search', 'journey': false, 'ran_at': null, 'attention': false},
        ],
        'scanned_at': scanned ? _ago(const Duration(hours: 2, minutes: 1)) : null,
      };

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, bytes) async {
          await bytes.drain<void>();
          final path = request.url.path;
          calls.add(path);
          if (path.endsWith('/events')) return http.StreamedResponse(jobEvents.stream, 200);
          final (int status, Object reply) = switch (path) {
            '/api/projects/next' => (200, _next),
            '/api/projects/load' => (200, project),
            '/api/projects/pages' => (
                200,
                {
                  'base_url': _base,
                  'pages': [_page('', 'Home', 0), _page('contact', 'Contact', 4)],
                }
              ),
            '/api/projects/journey-ideas' => (200, {'ideas': <Object>[]}),
            '/api/projects/tests/last-run' => (
                200,
                {
                  'result': {'test_name': 'contact-form', 'captures': <Object>[]},
                  'run_dir': '/work/bakery/runs/contact-form',
                  'result_path': '/work/bakery/runs/contact-form/result.json',
                }
              ),
            '/api/jobs/scan' => (200, {'job_id': 'scan1', 'kind': 'scan'}),
            '/api/jobs/run' => (200, {'job_id': 'run1', 'kind': 'run'}),
            _ => (404, {'error': 'no route $path'}),
          };
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode(reply))),
            status,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
}

Future<void> _pumpFor(WidgetTester tester, [int frames = 10]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// What leaving the project called.
class _Left {
  int projects = 0;
  int back = 0;
}

Future<_Left> _pump(
  WidgetTester tester,
  _Engine engine, {
  Map<String, Object> prefs = const {},
  bool ownBack = false,
  WatchedRun? watch,
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  tester.view.physicalSize = const Size(1280, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final left = _Left();
  await tester.pumpWidget(ProviderScope(
    key: UniqueKey(),
    overrides: [apiProvider.overrideWithValue(engine.api())],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: ProjectScreen(
        project: FuzzmarkProject.fromJson(engine.project),
        onClose: () => left.projects++,
        onBack: ownBack ? () => left.back++ : null,
        watch: watch,
      ),
    ),
  ));
  await _pumpFor(tester);
  return left;
}

/// The breadcrumb's parts, in order.
List<String> _crumbs(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(
        of: find.byKey(const Key('breadcrumb')), matching: find.byType(Text)))
    .map((t) => t.data!)
    .where((t) => t != '/')
    .toList();

Future<void> _tapKey(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await _pumpFor(tester);
}

Future<void> _goTo(WidgetTester tester, FrameSection section) =>
    _tapKey(tester, 'nav-${section.name}');

double _width(WidgetTester tester) => tester.getSize(find.byKey(const Key('sidebar'))).width;

String _count(WidgetTester tester, FrameSection s) =>
    tester.widget<Text>(find.byKey(Key('count-${s.name}'))).data!;

/// Presses ⌘K, and types [query] when there is one.
Future<void> _jumpTo(WidgetTester tester, [String query = '']) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await _pumpFor(tester);
  if (query.isEmpty) return;
  await tester.enterText(find.byKey(const Key('jump-query')), query);
  await _pumpFor(tester, 2);
}

Future<void> _enter(WidgetTester tester) async {
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await _pumpFor(tester);
}

/// What the search lists, as `kind label`, in order.
List<String> _listed(WidgetTester tester) => [
      for (final row in tester.widgetList<InkWell>(
          find.descendant(of: find.byType(JumpDialog), matching: find.byType(InkWell))))
        if (row.key case final key?)
          () {
            final texts = tester
                .widgetList<Text>(find.descendant(of: find.byKey(key), matching: find.byType(Text)))
                .map((t) => t.data!)
                .toList();
            return '${texts.last} ${texts.first}';
          }(),
    ];

void main() {
  test('agoLabel says how long ago in words', () {
    final now = DateTime(2026, 12, 23, 12);
    String ago(Duration d) => agoLabel(now.subtract(d), now);
    expect(ago(const Duration(seconds: 20)), 'just now');
    expect(ago(const Duration(seconds: -5)), 'just now');
    expect(ago(const Duration(minutes: 1)), '1 minute ago');
    expect(ago(const Duration(minutes: 59)), '59 minutes ago');
    expect(ago(const Duration(hours: 1)), '1 hour ago');
    expect(ago(const Duration(hours: 23)), '23 hours ago');
    expect(ago(const Duration(days: 1)), '1 day ago');
    expect(ago(const Duration(days: 40)), '40 days ago');
  });

  testWidgets('drafts are listed where they belong; one opens in its builder, and a thrown one comes back',
      (tester) async {
    Map<String, Object> draft(String kind, String title) => {
          'id': title,
          'kind': kind,
          'project': '/work/bakery/project.json',
          'title': title,
          'page': '${_base}contact',
          'at': DateTime.now().subtract(const Duration(minutes: 5, seconds: 5)).toIso8601String(),
          'data': <String, Object>{},
        };
    final engine = _Engine();
    await _pump(tester, engine, prefs: {
      Drafts.prefsKey: jsonEncode([
        for (final d in [draft('test', 'order-form'), draft('journey', 'menu-journey')])
          {...d, 'project': engine.project['path']},
      ]),
    });
    final list = find.byKey(const Key('drafts'));
    Finder row(String text) => find.descendant(of: list, matching: find.textContaining(text));
    expect(row('order-form   not saved yet · 5 minutes ago'), findsOneWidget);
    expect(row('menu-journey'), findsOneWidget);
    await _goTo(tester, FrameSection.journeys);
    expect(row('order-form'), findsNothing);
    expect(row('menu-journey'), findsOneWidget);

    await _goTo(tester, FrameSection.tests);
    expect(row('menu-journey'), findsNothing);
    await tester.tap(find.byTooltip('Throw away this draft'));
    await _pumpFor(tester);
    expect(list, findsNothing);
    await tester.tap(find.text('Undo'));
    await _pumpFor(tester);
    await tester.tap(row('order-form'));
    await _pumpFor(tester);
    expect(find.byType(TestBuilderScreen), findsOneWidget);
  });

  group('breadcrumb', () {
    testWidgets('names the way to a page, and each part goes back to its screen', (tester) async {
      final left = await _pump(tester, _Engine());
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Overview']);
      expect(find.byIcon(Icons.arrow_back), findsNothing);

      Future<void> openTest() async {
        await _goTo(tester, FrameSection.pages);
        await tester.tap(onScreen(find.text('Contact')));
        await _pumpFor(tester);
        await tester.tap(find.text('New test'));
        await _pumpFor(tester);
        expect(_crumbs(tester), ['Projects', 'Bakery', 'Pages', 'Contact', 'New test']);
      }

      await openTest();
      await _tapKey(tester, 'crumb-item-0');
      expect(find.byType(PageScreen), findsOneWidget);
      expect(find.byType(TestBuilderScreen, skipOffstage: false), findsNothing);

      await tester.tap(find.text('New test'));
      await _pumpFor(tester);
      await _tapKey(tester, 'crumb-section');
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Pages']);
      expect(find.byType(PageScreen, skipOffstage: false), findsNothing);

      await openTest();
      await _tapKey(tester, 'crumb-project');
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Overview']);

      expect(left.projects, 0);
      await _tapKey(tester, 'crumb-projects');
      expect(left.projects, 1);
    });

    testWidgets('a journey\'s run is under Journeys, and any run opened from Runs under Runs',
        (tester) async {
      await _pump(tester, _Engine());
      await _goTo(tester, FrameSection.journeys);
      await _tapKey(tester, 'run-$_journey');
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Journeys', 'order-journey']);

      await _goTo(tester, FrameSection.runs);
      await _tapKey(tester, 'test-$_journey');
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Runs', 'order-journey']);
    });

    testWidgets('Help opens at the section for the screen on view', (tester) async {
      await _pump(tester, _Engine());
      final container = ProviderScope.containerOf(tester.element(find.byType(ProjectScreen)));
      Future<String?> help() async {
        await tester.tap(find.byKey(const ValueKey('help-button')));
        await _pumpFor(tester, 2);
        return container.read(helpProvider).anchor;
      }

      expect(await help(), HelpTopic.project.slug);
      await _goTo(tester, FrameSection.pages);
      await tester.tap(onScreen(find.text('Contact')));
      await _pumpFor(tester);
      expect(await help(), HelpTopic.page.slug);
      await _tapKey(tester, 'nav-overview');
      await _tapKey(tester, 'next-action-0');
      expect(await help(), HelpTopic.results.slug);
      expect(find.byKey(const Key('appearance')), findsOneWidget);
    });
  });

  group('⌘[', () {
    testWidgets('goes back a screen at a time, then out of the project', (tester) async {
      final left = await _pump(tester, _Engine());
      await _goTo(tester, FrameSection.pages);
      await tester.tap(onScreen(find.text('Contact')));
      await _pumpFor(tester);
      await goBack(tester);
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Pages']);
      await goBack(tester);
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Overview']);
      expect(left.projects, 0);
      await goBack(tester);
      expect(left.projects, 1);
    });

    testWidgets('sections already passed through are returned to, not stacked', (tester) async {
      final left = await _pump(tester, _Engine());
      for (final s in [FrameSection.tests, FrameSection.runs, FrameSection.tests]) {
        await _goTo(tester, s);
      }
      await goBack(tester);
      expect(_crumbs(tester).last, 'Overview');
      await goBack(tester);
      expect(left.projects, 1);
    });

    testWidgets('does nothing behind a dialog', (tester) async {
      final left = await _pump(tester, _Engine());
      await _tapKey(tester, 'scan-open');
      await goBack(tester);
      expect(left.projects, 0);
      expect(find.text('Scan the site'), findsOneWidget);
    });

    testWidgets('from a project opened over another, goes back to that one', (tester) async {
      final left = await _pump(tester, _Engine(), ownBack: true);
      await goBack(tester);
      expect((left.projects, left.back), (0, 1));
      await _tapKey(tester, 'crumb-projects');
      expect((left.projects, left.back), (1, 1));
    });
  });

  testWidgets('a run that is going keeps its screen, and says why', (tester) async {
    final engine = _Engine();
    final left = await _pump(tester, engine, watch: (testPath: _form, jobId: 'run1'));
    expect(_crumbs(tester), ['Projects', 'Bakery', 'Tests', 'contact-form']);
    engine.push({'event': 'started'});
    await _pumpFor(tester);

    Future<void> refused(Future<void> Function() leave) async {
      await leave();
      await _pumpFor(tester);
      expect(find.byType(ResultsScreen), findsOneWidget);
      final message = find.byType(SnackBar);
      expect(find.descendant(of: message, matching: find.textContaining('This run is still going')),
          findsOneWidget);
      expect(tester.getRect(message).left, greaterThanOrEqualTo(_width(tester)),
          reason: 'a message never covers the scan box');
      ScaffoldMessenger.of(tester.element(find.byType(ResultsScreen))).removeCurrentSnackBar();
      await _pumpFor(tester);
    }

    await refused(() => goBack(tester));
    await refused(() => _goTo(tester, FrameSection.pages));
    await refused(() => _tapKey(tester, 'crumb-projects'));
    await refused(() async {
      await _jumpTo(tester, 'contact');
      await _enter(tester);
    });
    expect(find.byType(PageScreen, skipOffstage: false), findsNothing);
    expect(left.projects, 0);

    final reads = engine.calls.where((c) => c == '/api/projects/next').length;
    engine.push({'event': 'cancelled'});
    await _pumpFor(tester);
    expect(engine.calls.where((c) => c == '/api/projects/next'), hasLength(reads + 1),
        reason: 'the badge is read again as the run ends');
    await _goTo(tester, FrameSection.pages);
    expect(find.byType(ResultsScreen, skipOffstage: false), findsNothing);
  });

  group('matchTargets', () {
    JumpTarget target(String label, {String kind = 'Page', List<String> addresses = const []}) =>
        JumpTarget(
          id: label,
          kind: kind,
          icon: Icons.search,
          label: label,
          addresses: addresses,
          open: () {},
        );
    final targets = [
      target('Order for collection', addresses: ['/order/contact']),
      target('Our contact details'),
      target('contact-form', kind: 'Test'),
      target('Contact', addresses: ['/contact']),
    ];
    List<String> match(String query) =>
        [for (final t in matchTargets(targets, query)) t.label];

    test('puts the names most like the query first', () {
      expect(match('CONTACT '),
          ['Contact', 'contact-form', 'Order for collection', 'Our contact details']);
      expect(match('/contact').first, 'Contact');
    });

    test('takes words in any order, and what a thing is', () {
      expect(match('details our'), ['Our contact details']);
      expect(match('test contact'), ['contact-form']);
      expect(match('nothing'), isEmpty);
      expect(match('  '), [for (final t in targets) t.label]);
    });
  });

  group('⌘K', () {
    testWidgets('lists the screens, pages, tests, journeys, and runs, newest run first',
        (tester) async {
      await _pump(tester, _Engine());
      await _jumpTo(tester);
      final listed = _listed(tester);
      expect(listed.take(8), [
        for (final s in FrameSection.values) 'Screen ${s.label}',
        'Page Home',
        'Page Contact',
      ]);
      await _jumpTo(tester, 'contact');
      expect(find.byType(JumpDialog), findsOneWidget, reason: '⌘K does nothing behind a dialog');
      expect(_listed(tester), ['Page Contact', 'Test contact-form', 'Run contact-form']);
      expect(find.text('/contact'), findsOneWidget);
      expect(find.text('14 minutes ago'), findsWidgets);
      await _jumpTo(tester, 'run');
      expect(_listed(tester), ['Screen Runs', 'Run contact-form', 'Run order-journey']);
      await _jumpTo(tester, 'search');
      expect(_listed(tester), ['Test search'], reason: 'it has never run');
    });

    testWidgets('Enter opens the first match, in the section that lists it', (tester) async {
      final engine = _Engine();
      await _pump(tester, engine);
      ResultsStart start() => tester.widget<ResultsScreen>(find.byType(ResultsScreen)).start;

      await _jumpTo(tester, 'contact');
      await _enter(tester);
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Pages', 'Contact']);
      expect(find.byType(PageScreen), findsOneWidget);

      await _jumpTo(tester, 'settings');
      await _enter(tester);
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Settings']);

      await _jumpTo(tester, 'journey order');
      await _enter(tester);
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Journeys', 'order-journey']);
      expect(start(), ResultsStart.latest);

      await _jumpTo(tester, 'run order');
      await _enter(tester);
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Runs', 'order-journey']);
      expect(start(), ResultsStart.latest);

      await _jumpTo(tester, 'search');
      await _enter(tester);
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Tests', 'search']);
      expect(start(), ResultsStart.ready);
      expect(engine.calls, isNot(contains('/api/jobs/run')));
    });

    testWidgets('the arrow keys choose another, and scroll to it', (tester) async {
      await _pump(tester, _Engine());
      await _jumpTo(tester, 'contact');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await _enter(tester);
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Tests', 'contact-form']);

      tester.view.physicalSize = const Size(1280, 640);
      await _jumpTo(tester);
      const last = Key('jump-runs-$_journey');
      expect(find.byKey(last).hitTestable(), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await _pumpFor(tester, 2);
      expect(find.byKey(last).hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await _pumpFor(tester, 2);
      expect(find.byKey(const Key('jump-overview')).hitTestable(), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('with no match says so, and Enter keeps the search open', (tester) async {
      await _pump(tester, _Engine());
      await _jumpTo(tester, 'croissant');
      expect(find.byKey(const Key('jump-none')), findsOneWidget);
      await _enter(tester);
      expect(find.byType(JumpDialog), findsOneWidget);
      await tester.enterText(find.byKey(const Key('jump-query')), 'pages');
      await _pumpFor(tester, 2);
      await _enter(tester);
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Pages']);
    });

    testWidgets('Escape closes it and stays; a click opens a row', (tester) async {
      await _pump(tester, _Engine());
      await _goTo(tester, FrameSection.tests);
      await _tapKey(tester, 'jump-open');
      expect(find.byType(JumpDialog), findsOneWidget);
      // macOS answers Escape in a text field with this selector.
      tester
          .state<EditableTextState>(
              find.descendant(of: find.byType(JumpDialog), matching: find.byType(EditableText)))
          .performSelector('cancelOperation:');
      await _pumpFor(tester);
      expect(find.byType(JumpDialog), findsNothing);
      expect(_crumbs(tester).last, 'Tests');
      await _tapKey(tester, 'jump-open');
      await _tapKey(tester, 'jump-pages');
      expect(_crumbs(tester).last, 'Pages');
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('works while typing in a builder, and leaves it', (tester) async {
      await _pump(tester, _Engine());
      await _tapKey(tester, 'nav-journeys');
      await tester.tap(onScreen(find.text('New journey')));
      await _pumpFor(tester);
      await tester.showKeyboard(onScreen(find.byType(TextField)).first);
      await _jumpTo(tester, 'contact');
      await _enter(tester);
      expect(_crumbs(tester), ['Projects', 'Bakery', 'Pages', 'Contact']);
      expect(find.byType(JourneyBuilderScreen, skipOffstage: false), findsNothing);
    });

    testWidgets('a project never scanned lists no pages', (tester) async {
      final engine = _Engine()..scanned = false;
      await _pump(tester, engine);
      await _jumpTo(tester, 'page');
      expect(_listed(tester), ['Screen Pages', 'Test search']);
      expect(engine.calls, isNot(contains('/api/projects/pages')));
    });

    testWidgets('the box is only its icon in a narrow window', (tester) async {
      await _pump(tester, _Engine());
      expect(find.text('Jump to a page, test, or run'), findsOneWidget);
      tester.view.physicalSize = const Size(760, 640);
      await _pumpFor(tester);
      expect(find.text('Jump to a page, test, or run'), findsNothing);
      expect(find.byTooltip('Jump to (⌘K)'), findsOneWidget);
      await _tapKey(tester, 'jump-open');
      expect(find.byType(JumpDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('sidebar', () {
    testWidgets('counts each section and marks runs to look at', (tester) async {
      await _pump(tester, _Engine());
      expect(_count(tester, FrameSection.pages), '2');
      expect(_count(tester, FrameSection.tests), '2');
      expect(_count(tester, FrameSection.journeys), '1');
      expect(_count(tester, FrameSection.runs), '2');
      expect(find.byKey(const Key('count-overview')), findsNothing);
      expect(
          find.descendant(of: find.byKey(const Key('runs-badge')), matching: find.text('1 to check')),
          findsOneWidget);

      double right(FrameSection s) =>
          tester.getTopRight(find.byKey(Key('count-${s.name}'))).dx;
      expect(right(FrameSection.runs), right(FrameSection.tests), reason: 'the counts line up');
      Color? ink() => tester
          .widget<Text>(
              find.descendant(of: find.byKey(const Key('runs-badge')), matching: find.byType(Text)))
          .style
          ?.color;
      final colors = buildLightTheme().extension<FuzzColors>()!;
      expect(ink(), colors.dangerText);
      await _pump(tester, _Engine()..result = {'review': 3});
      expect(ink(), colors.warningText, reason: 'red means a bug, never a visual change');

      await _pump(tester, _Engine()..attention = false);
      expect(find.byKey(const Key('runs-badge')), findsNothing);
    });

    testWidgets('each section shows its own part of the project', (tester) async {
      await _pump(tester, _Engine());
      await _goTo(tester, FrameSection.pages);
      expect(find.byType(PagesSection), findsOneWidget);
      expect(find.byKey(const Key('add-page')), findsOneWidget);
      Finder row(String test) => find.byKey(Key('test-$test'));
      await _goTo(tester, FrameSection.tests);
      expect(row(_form), findsOneWidget);
      expect(row(_new), findsOneWidget);
      expect(row(_journey), findsNothing);
      await _goTo(tester, FrameSection.journeys);
      expect(row(_journey), findsOneWidget);
      expect(row(_form), findsNothing);
      await _goTo(tester, FrameSection.runs);
      expect(find.text('14 minutes ago'), findsOneWidget);
      expect(find.text('1 day ago'), findsOneWidget);
      expect(tester.getTopLeft(row(_form)).dy, lessThan(tester.getTopLeft(row(_journey)).dy),
          reason: 'the newest run comes first');
      expect(row(_new), findsNothing, reason: 'it has never run');
      expect(find.text('Run…'), findsNothing);
      await _goTo(tester, FrameSection.settings);
      expect(find.text('Form service sandboxes'), findsOneWidget);
    });

    testWidgets('shrinks on the builders and results, with names in tooltips', (tester) async {
      await _pump(tester, _Engine());
      expect(_width(tester), ProjectSidebar.wideWidth);
      await tester.tap(find.text('New journey'));
      await _pumpFor(tester);
      expect(find.byType(JourneyBuilderScreen), findsOneWidget);
      expect(_width(tester), ProjectSidebar.shrunkWidth);
      expect(find.byTooltip('Pages (2)'), findsOneWidget);
      expect(find.byTooltip('Settings'), findsOneWidget);
      expect(find.byTooltip('Runs (2), 1 to check'), findsOneWidget);
      expect(find.byTooltip('Re-scan. Scanned 2 hours ago · 2 pages'), findsOneWidget);
      expect(find.byKey(const Key('runs-badge')), findsOneWidget);

      await _goTo(tester, FrameSection.tests);
      expect(_width(tester), ProjectSidebar.wideWidth);
      await tester.tap(find.text('New test'));
      await _pumpFor(tester);
      expect(_width(tester), ProjectSidebar.shrunkWidth);
      await _goTo(tester, FrameSection.runs);
      await _tapKey(tester, 'test-$_form');
      expect(find.byType(ResultsScreen), findsOneWidget);
      expect(_width(tester), ProjectSidebar.shrunkWidth);
    });

    testWidgets('the user can shrink or widen it anywhere, and it is remembered', (tester) async {
      await _pump(tester, _Engine());
      await _tapKey(tester, 'sidebar-toggle');
      expect(_width(tester), ProjectSidebar.shrunkWidth);
      await tester.tap(find.text('New journey'));
      await _pumpFor(tester);
      await _tapKey(tester, 'sidebar-toggle');
      expect(_width(tester), ProjectSidebar.wideWidth);
      final prefs = await SharedPreferences.getInstance();
      final saved = {for (final k in prefs.getKeys()) k: prefs.get(k)!};
      expect(saved, {
        SidebarController.readingKey: true,
        SidebarController.workingKey: false,
      });

      await _pump(tester, _Engine(), prefs: saved);
      expect(_width(tester), ProjectSidebar.shrunkWidth);
      await tester.tap(find.text('New journey'));
      await _pumpFor(tester);
      expect(_width(tester), ProjectSidebar.wideWidth);
    });
  });

  group('the project\'s screens', () {
    Finder inRow(String test, String text) =>
        find.descendant(of: find.byKey(Key('test-$test')), matching: find.text(text));

    testWidgets('Overview lists every test with its kind, latest result, and when it ran',
        (tester) async {
      await _pump(tester, _Engine());
      for (final (test, texts) in [
        (_form, ['contact-form', 'Form · 15 variants', '2 security findings', '1 value mishandled', '3 to review', '14 minutes ago']),
        (_journey, ['order-journey', 'Journey · 7 captures', 'All pass', '1 day ago']),
        (_new, ['search', 'Page', 'Never run']),
      ]) {
        for (final text in texts) {
          expect(inRow(test, text), findsOneWidget, reason: '$test: $text');
        }
        expect(inRow(test, 'Run…'), findsOneWidget);
      }
    });

    testWidgets('a row opens the latest results, or a test never run ready to run; Run… never starts one',
        (tester) async {
      final engine = _Engine();
      await _pump(tester, engine);
      (String, ResultsStart) shown() {
        final screen = tester.widget<ResultsScreen>(find.byType(ResultsScreen));
        return (screen.testPath, screen.start);
      }

      await _tapKey(tester, 'test-$_form');
      expect(shown(), (_form, ResultsStart.latest));
      await goBack(tester);
      await _pumpFor(tester);
      await _tapKey(tester, 'test-$_new');
      expect(shown(), (_new, ResultsStart.ready));
      await goBack(tester);
      await _pumpFor(tester);
      await _tapKey(tester, 'run-$_form');
      expect(shown(), (_form, ResultsStart.ready));
      expect(engine.calls, isNot(contains('/api/jobs/run')));
    });

    testWidgets('a test the engine leaves out says its file can\'t be read', (tester) async {
      final engine = _Engine()..unreadable = 'tests/broken.json';
      await _pump(tester, engine);
      expect(inRow('tests/broken.json', 'broken'), findsOneWidget);
      expect(inRow('tests/broken.json', 'Its file can\'t be read'), findsOneWidget);
    });

    testWidgets('each has one filled button at most, for what it is for', (tester) async {
      await _pump(tester, _Engine());
      for (final (section, label) in [
        (FrameSection.overview, 'New test'),
        (FrameSection.pages, 'Add a page'),
        (FrameSection.tests, 'New test'),
        (FrameSection.journeys, 'New journey'),
        (FrameSection.runs, null),
        (FrameSection.settings, null),
      ]) {
        await _goTo(tester, section);
        final filled = onScreen(find.byWidgetPredicate((w) => w is FilledButton));
        expect(filled, label == null ? findsNothing : findsOneWidget, reason: section.name);
        if (label != null) {
          expect(find.descendant(of: filled, matching: find.text(label)), findsOneWidget);
        }
      }
    });

    testWidgets('before the first scan, Overview\'s one filled button is Scan', (tester) async {
      await _pump(tester, _Engine()..scanned = false);
      expect(onScreen(find.byWidgetPredicate((w) => w is FilledButton)), findsNothing);
      expect(onScreen(find.text('Scan')), findsOneWidget);
      expect(find.text('Not logged in'), findsOneWidget);
    });

    testWidgets('screens to read are 1120 wide, and results take the whole window', (tester) async {
      await _pump(tester, _Engine());
      tester.view.physicalSize = const Size(1800, 1000);
      await _pumpFor(tester);
      double width(Finder f) => tester.getSize(f).width;
      for (final s in [FrameSection.overview, FrameSection.tests, FrameSection.runs]) {
        await _goTo(tester, s);
        expect(width(onScreen(find.byType(TestTable))), readingWidth, reason: s.name);
      }
      await _goTo(tester, FrameSection.pages);
      expect(width(find.byType(PagesSection)), readingWidth);
      await _goTo(tester, FrameSection.tests);
      await _tapKey(tester, 'test-$_form');
      expect(width(onScreen(find.byType(ScreenHeader))), 1800 - ProjectSidebar.shrunkWidth - 48);
    });

    testWidgets('in a narrow window the time joins the kind', (tester) async {
      await _pump(tester, _Engine());
      tester.view.physicalSize = const Size(760, 1000);
      await _pumpFor(tester);
      expect(inRow(_form, 'Form · 15 variants · 14 minutes ago'), findsOneWidget);
      expect(find.text('Last run'), findsNothing);
    });

    testWidgets('every screen fits the smallest window with Help open', (tester) async {
      await _pump(tester, _Engine());
      tester.view.physicalSize = const Size(960 - helpPanelWidth, 640);
      await _pumpFor(tester);
      for (final section in FrameSection.values) {
        await _goTo(tester, section);
        expect(tester.takeException(), isNull, reason: section.name);
      }
      await _goTo(tester, FrameSection.pages);
      await tester.tap(onScreen(find.text('Contact')));
      await _pumpFor(tester);
      expect(tester.takeException(), isNull);
    });
  });

  group('scan box', () {
    String line(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(Key(key))).data!;

    testWidgets('says when the last scan ran, then follows a new one and stops it', (tester) async {
      final engine = _Engine();
      await _pump(tester, engine);
      expect(line(tester, 'scan-last'), 'Scanned 2 hours ago · 2 pages');
      expect(find.text('Re-scan'), findsOneWidget);

      await _goTo(tester, FrameSection.tests);
      await _tapKey(tester, 'scan-open');
      await _tapKey(tester, 'scan-go');
      engine.push({'event': 'page_found', 'url': _base, 'depth': 0});
      await _pumpFor(tester);
      expect(line(tester, 'scan-status'), 'Scanning… 1 page found');
      engine.push({'event': 'started', 'base_url': _base, 'max_depth': 3, 'max_pages': 50});
      await _pumpFor(tester);
      expect(line(tester, 'scan-status'), 'Scanning… 1 page found, 50 at most');
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      await _tapKey(tester, 'sidebar-toggle');
      expect(find.byTooltip('Scanning… 1 page found, 50 at most. Stop'), findsOneWidget);
      await _tapKey(tester, 'scan-stop');
      expect(engine.calls, contains('/api/jobs/scan1/cancel'));
    });

    testWidgets('a project never scanned offers its first scan', (tester) async {
      await _pump(tester, _Engine()..scanned = false);
      expect(line(tester, 'scan-last'), 'Not scanned yet');
      expect(
          find.descendant(of: find.byKey(const Key('sidebar')), matching: find.text('Scan')),
          findsOneWidget);
      expect(find.byKey(const Key('count-pages')), findsNothing);
    });
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/capture_card.dart';
import 'package:fuzzmark_app/screens/diff_viewer.dart';
import 'package:fuzzmark_app/screens/findings_panel.dart';
import 'package:fuzzmark_app/screens/results_data.dart';
import 'package:fuzzmark_app/screens/results_screen.dart';
import 'package:fuzzmark_app/screens/results_summary.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/watch_run.dart';
import 'package:fuzzmark_app/theme.dart';

import 'frame_helpers.dart';

const _project = '/work/site/project.json';
const _test = 'tests/contact.json';
const _why = 'the page moved on: https://site.test/contact/thanks '
    'after a redirect whose address is far too long to fit on a line of the grid';

const _verdicts = {
  'default': 'layout-break',
  'email-no-at': 'content-change',
  'email-plus': 'no-baseline',
  'name-script': 'pass',
};

final _runVariants = [
  for (final id in _verdicts.keys)
    {'id': id, 'fill': <String, Object>{}, 'status': 'ran'},
];

Map<String, Object?> _outcome(String verdict, String? variant) => {
      'step_index': 2,
      'selector': '#email',
      'expected': verdict == 'accepted-invalid' ? 'rejected' : 'accepted',
      'outcome': 'accepted',
      'verdict': verdict,
      'rule': 'url-changed',
      'evidence': _why,
      'variant': ?variant,
    };

const _finding = {
  'kind': 'script-executed',
  'step_index': 3,
  'url': 'https://site.test/contact/thanks',
  'evidence': '__fzm called',
  'token': 'fzm0badc0de',
  'selector': '#name',
  'fill_step_index': 1,
  'payload_variant': 'name-script',
  'label': 'script tag',
  'value': '<script>',
  'variant': 'name-script',
};

final _result = {
  'test_name': 'contact',
  'captures': [
    for (final id in _verdicts.keys)
      {
        'name': 'contact',
        'step_index': 4,
        'screenshot_path': '/missing/$id.png',
        if (id != 'default') 'variant': id,
      },
  ],
  'variants': _runVariants,
  'outcomes': [
    _outcome('pass', null),
    _outcome('accepted-invalid', 'email-no-at'),
    _outcome('undetermined', 'email-plus'),
  ],
  'security_findings': [_finding],
};

final _finished = {
  'run_dir': '/work/site/runs/contact',
  'result_path': '/work/site/runs/contact/result.json',
  'result': _result,
};

class _Engine {
  final calls = <String>[];
  final approvals = <Map<String, dynamic>>[];

  /// The target paths each undo asked for, and any that changed since.
  final undos = <List<String>>[];
  final changedSince = <String>{};

  /// The variants whose approval fails.
  final failsFor = <String>{};
  final reviews = <Map<String, dynamic>>[];
  var events = StreamController<List<int>>();

  /// The visual verdict of each variant's capture.
  Map<String, String> verdicts = {..._verdicts};
  bool clean = false;
  String? approveFails;
  Completer<void>? holdReport;

  /// Whether the test has run before.
  bool ran = false;
  bool cancelFails = false;
  double? jobStartedAt;
  final headed = <bool>[];

  /// Sends an event of the run going; the one that ends it ends the stream.
  void push(Map<String, Object?> event) {
    events.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));
    if (event['event'] case 'finished' || 'cancelled') unawaited(events.close());
  }

  Map<String, Object?> get _report => {
        'report_dir': '/work/site/reports/contact',
        'baselines_dir': '/work/site/baselines',
        'report': {
          ..._result,
          if (clean) ...{
            'outcomes': [_outcome('pass', null)],
            'security_findings': <Object>[],
          },
          'entries': [
            for (final MapEntry(key: id, value: verdict) in verdicts.entries)
              {
                'name': 'contact',
                'step_index': 4,
                'capture_path': '/missing/$id.png',
                if (verdict != 'no-baseline') 'baseline_path': '/missing/base-$id.png',
                'verdict': verdict,
                if (id != 'default') 'variant': id,
              },
          ],
          'variants': [
            for (final MapEntry(key: id, value: visual) in verdicts.entries)
              {
                'id': id,
                'control': id == 'default',
                'status': 'ran',
                'visual': visual,
                'outcome': 'accepted',
                'rule': 'url-changed',
                'verdict': clean
                    ? 'pass'
                    : switch (id) {
                        'default' => 'pass',
                        'email-no-at' => 'accepted-invalid',
                        'email-plus' => 'undetermined',
                        _ => null,
                      },
                if (id == 'name-script' && !clean) 'security': 'script-executed',
              },
          ],
        },
      };

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, bytes) async {
          final text = await bytes.bytesToString();
          final path = request.url.path;
          calls.add(path);
          if (path.endsWith('/events')) return http.StreamedResponse(events.stream, 200);
          var status = 200;
          final body = text.isEmpty ? const <String, dynamic>{} : jsonDecode(text);
          Object reply = <String, Object>{};
          switch (path) {
            case '/api/projects/tests/last-run':
              reply = _finished;
            case '/api/projects/tests/report':
              await holdReport?.future;
              reply = _report;
            case '/api/projects/next' when ran:
              reply = {
                'tests': [
                  {'path': _test, 'name': 'contact', 'ran_at': 1766000000.0},
                ],
              };
            case '/api/jobs/job1/cancel' when cancelFails:
              status = 500;
              reply = {'error': 'the job is stuck'};
            case '/api/jobs/job1':
              reply = {
                'job_id': 'job1',
                'kind': 'run',
                'state': 'running',
                'started_at': jobStartedAt,
              };
            case '/api/jobs/run':
              headed.add((body as Map)['headed'] == true);
              events = StreamController<List<int>>();
              reply = {'job_id': 'job1', 'kind': 'run'};
            case '/api/review/state':
              reviews.add((body as Map).cast<String, dynamic>());
            case '/api/projects/baselines/approve':
              final why = approveFails ??
                  (((body as Map)['variants'] as List).any(failsFor.contains) ? 'disk full' : null);
              if (why != null) {
                status = 409;
                reply = {'error': why};
                break;
              }
              final ask = (body as Map).cast<String, dynamic>();
              approvals.add(ask);
              for (final id in ask['variants'] as List) {
                verdicts[id as String] = 'pass';
              }
              reply = {
                'test_name': 'contact',
                'baselines_dir': '/work/site/baselines',
                'written': [
                  for (final name in ask['captures'] as List)
                    for (final id in ask['variants'] as List)
                      {
                        'capture_name': name,
                        'source_path': '/s',
                        'target_path': '/t/$id',
                        'action': 'new',
                        if (id != 'default') 'variant': id,
                      },
                ],
                'skipped': <Object>[],
              };
            case '/api/projects/baselines/undo':
              final targets = [
                for (final a in ((body as Map)['approvals'] as List).cast<Map>()) a['target_path'] as String,
              ];
              undos.add(targets);
              final undone = targets.where((t) => !changedSince.contains(t)).toList();
              for (final t in undone) {
                final id = t.split('/').last;
                verdicts[id] = _verdicts[id]!;
              }
              reply = {
                'undone': [for (final t in undone) {'target_path': t, 'action': 'restored'}],
                'skipped': <Object>[],
              };
          }
          return http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(reply))), status);
        }),
      );
}

Future<void> _pumpFor(WidgetTester tester, [int times = 10]) async {
  for (var i = 0; i < times; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _open(WidgetTester tester, _Engine engine,
    {ResultsStart start = ResultsStart.latest,
    String? attach,
    Size size = const Size(1500, 2600)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [apiProvider.overrideWithValue(engine.api())],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: Consumer(builder: (_, ref, _) {
        final next = ref.watch(nextUpProvider(_project));
        return next.isLoading && !next.hasValue
            ? const SizedBox()
            : ResultsScreen(
                project: FuzzmarkProject.fromJson(
                    {'path': _project, 'name': 'site', 'base_url': 'https://site.test/'}),
                testPath: _test,
                start: start,
                attachJobId: attach,
              );
      }),
    ),
  ));
  await _pumpFor(tester);
}

Finder _in(Key key, String text) =>
    find.descendant(of: find.byKey(key), matching: find.text(text));

Finder _onTop(String text) => _in(const Key('results-summary'), text);

Set<String> _rows(WidgetTester tester) => {
      for (final id in _verdicts.keys)
        if (find.byKey(ValueKey('grid-$id')).evaluate().isNotEmpty) id,
    };

Future<void> _filter(WidgetTester tester, ResultFilter filter) async {
  await tester.tap(find.byKey(Key('filter-${filter.name}')));
  await _pumpFor(tester, 4);
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await _pumpFor(tester, 4);
}

String _shownInViewer(WidgetTester tester) {
  final where = find.descendant(
      of: find.byType(Dialog), matching: find.textContaining(RegExp(r'^step \d')));
  return tester.widget<Text>(where).data!;
}

Finder get _review => find.byKey(const Key('review-changes'));

void main() {
  testWidgets('the top line says what needs attention, the worst first', (tester) async {
    await _open(tester, _Engine());
    for (final text in [
      'Needs attention:',
      '1 security finding',
      '1 invalid value accepted',
      '2 visual changes to review',
      '1 capture with no baseline',
    ]) {
      expect(_onTop(text), findsOneWidget, reason: text);
    }
    expect(_onTop('1 undetermined'), findsOneWidget);
    expect(find.text('3 variants · 4 captures'), findsOneWidget);
  });

  testWidgets('a run with nothing to look at says everything passed', (tester) async {
    final engine = _Engine()
      ..clean = true
      ..verdicts = {for (final id in _verdicts.keys) id: 'pass'};
    await _open(tester, engine);
    expect(_onTop('Everything passed'), findsOneWidget);
    expect(_review, findsNothing);
    expect(find.widgetWithText(FilledButton, 'Run again'), findsOneWidget);
  });

  testWidgets('a chip narrows the grid, the captures, and what Review and Approve act on',
      (tester) async {
    final engine = _Engine();
    await _open(tester, engine);
    expect(find.text('All 4'), findsOneWidget);
    expect(find.text('Visual change 2'), findsOneWidget);
    expect(find.text('Approve all 3'), findsOneWidget);
    expect(find.text('Review 3 captures'), findsOneWidget);

    await _filter(tester, ResultFilter.changed);
    expect(_rows(tester), {'default', 'email-no-at'});
    expect(find.byType(CaptureCard), findsNWidgets(2));
    expect(find.text('2 of 4 rows'), findsOneWidget);
    expect(find.text('Approve all 2'), findsOneWidget);
    expect(find.text('Review 2 changes'), findsOneWidget);
    expect(engine.reviews.last['verdict_filter'], ['content-change', 'layout-break']);

    await _filter(tester, ResultFilter.acceptedInvalid);
    expect(_rows(tester), {'email-no-at'});
    expect(find.text('Approve 1'), findsOneWidget);
    expect(find.text('Review 1 change'), findsOneWidget);
    expect(engine.reviews.last['verdict_filter'], ['accepted-invalid']);

    await _filter(tester, ResultFilter.security);
    expect(_rows(tester), {'name-script'});
    expect(tester.widget<FilledButton>(_review).onPressed, isNull);

    await _filter(tester, ResultFilter.all);
    expect(_rows(tester), _verdicts.keys.toSet());
    expect(engine.reviews.last['verdict_filter'], isEmpty);
  });

  testWidgets('a reason keeps to one line, with all of it in a tooltip', (tester) async {
    await _open(tester, _Engine());
    final reason = find.descendant(
        of: find.byType(FindingsPanel), matching: find.textContaining('the page moved on'));
    for (final e in reason.evaluate()) {
      expect((e.widget as Text).maxLines, 1);
    }
    expect(find.byTooltip('the page moved on: $_why\nSignal: url-changed'), findsNWidgets(2));
  });

  testWidgets('what went as expected and the captures that match stay folded', (tester) async {
    await _open(tester, _Engine());
    final outcomes = find.byType(FindingsPanel);
    Finder row(String text) => find.descendant(of: outcomes, matching: find.textContaining(text));
    expect(row('accepted invalid input'), findsOneWidget);
    expect(row('undetermined'), findsWidgets);
    expect(row('as expected'), findsOneWidget, reason: 'the count alone');
    expect(find.text('1 went as expected.'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('outcomes-as-expected')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('outcomes-as-expected')));
    await tester.pump();
    expect(row('as expected'), findsNWidgets(2));
    expect(find.text('Hide'), findsOneWidget);

    expect(find.byType(CaptureCard), findsNWidgets(3));
    expect(find.text('1 capture matches its baseline'), findsOneWidget);
    expect(find.text('Include in approval'), findsNWidgets(3), reason: 'a pass is never approved');
    await _filter(tester, ResultFilter.changed);
    expect(find.byType(PassedCaptures), findsNothing);
  });

  testWidgets('one filled button at most, before, during, and after a run', (tester) async {
    final engine = _Engine();
    await _open(tester, engine, start: ResultsStart.ready);
    expect(find.text('Ready to run'), findsOneWidget);
    expect(find.byType(FilledButton), findsOneWidget);
    expect(engine.calls, isNot(contains('/api/jobs/run')));
    await tester.tap(find.widgetWithText(FilledButton, 'Run test'));
    await _pumpFor(tester);
    expect(find.byType(FilledButton), findsNothing);
    engine.push({'event': 'finished', 'result': _finished});
    await _pumpFor(tester);
    expect(find.byType(FilledButton), findsOneWidget);
  });

  testWidgets('a run fills the screen live, then is compared without being asked', (tester) async {
    final engine = _Engine()..holdReport = Completer<void>();
    await _open(tester, engine, start: ResultsStart.run);
    engine
      ..push({
        'event': 'started',
        'test_name': 'contact',
        'total_steps': 8,
        'viewports': <String>[],
        'variants': _verdicts.keys.toList(),
      })
      ..push({'event': 'variant_started', 'variant': 'default'})
      ..push({'event': 'outcome', ..._outcome('pass', null)})
      ..push({'event': 'variant_finished', 'variant': 'default', 'status': 'ran'})
      ..push({'event': 'security_finding', ..._finding});
    await _pumpFor(tester);
    expect(_onTop('Running:'), findsOneWidget);
    expect(_onTop('1 security finding'), findsOneWidget);
    expect(find.text('Step 0/8 · variants 1/4'), findsOneWidget);
    expect(find.text('1 of 4 done'), findsOneWidget);
    expect(find.text('Security findings'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(engine.reviews, isEmpty);

    engine.push({'event': 'finished', 'result': _finished});
    await _pumpFor(tester);
    expect(_onTop('Comparing with the baselines:'), findsOneWidget);
    expect(find.byKey(const Key('filter-changed')), findsNothing);
    engine.holdReport!.complete();
    await _pumpFor(tester);
    expect(_onTop('Needs attention:'), findsOneWidget);
    expect(find.text('Visual change 2'), findsOneWidget);
    expect(engine.calls.where((c) => c == '/api/projects/tests/report'), hasLength(1));

    await tester.tap(find.text('Run again'));
    await _pumpFor(tester);
    expect(engine.reviews.last['open'], isFalse, reason: 'the results reviewed are gone');
    expect(find.byType(CaptureCard), findsNothing);
    engine.push({'event': 'cancelled'});
    await _pumpFor(tester);
    expect(_onTop('Run cancelled'), findsOneWidget);
  });

  testWidgets('⌘R runs, ⌘. cancels once, and the screen says so until it has stopped',
      (tester) async {
    final engine = _Engine();
    await _open(tester, engine, start: ResultsStart.ready);
    await pressCommand(tester, LogicalKeyboardKey.period);
    expect(engine.calls, isNot(contains('/api/jobs/run')));
    await pressCommand(tester, LogicalKeyboardKey.keyR);
    await _pumpFor(tester);
    expect(engine.calls.where((c) => c == '/api/jobs/run'), hasLength(1));
    expect(find.byKey(const Key('elapsed')), findsOneWidget);
    await pressCommand(tester, LogicalKeyboardKey.keyR);
    await _pumpFor(tester);
    expect(engine.calls.where((c) => c == '/api/jobs/run'), hasLength(1));
    expect(find.text('This run is still going.'), findsOneWidget);

    await pressCommand(tester, LogicalKeyboardKey.period);
    await pressCommand(tester, LogicalKeyboardKey.period);
    await _pumpFor(tester);
    expect(engine.calls.where((c) => c == '/api/jobs/job1/cancel'), hasLength(1));
    expect(_onTop('Cancelling…'), findsOneWidget);
    expect(_onTop('It stops once the step it is on is done.'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Cancelling…'), findsOneWidget);
    engine.push({'event': 'cancelled'});
    await _pumpFor(tester);
    expect(_onTop('Run cancelled'), findsOneWidget);
    expect(find.byKey(const Key('elapsed')), findsNothing);
  });

  for (final (how, event) in [
    ('cancelled', {'event': 'cancelled'}),
    ('failed', {'event': 'error', 'message': 'the browser stopped'}),
  ]) {
    testWidgets('a $how run offers the last results, which it left as they were', (tester) async {
      final engine = _Engine()..ran = true;
      await _open(tester, engine, start: ResultsStart.run);
      await _pumpFor(tester);
      expect(find.text('Latest results'), findsNothing);
      engine.push(event);
      await _pumpFor(tester);
      await tester.tap(find.text('Latest results'));
      await _pumpFor(tester);
      expect(engine.calls, contains('/api/projects/tests/last-run'));
      expect(_onTop('Needs attention:'), findsOneWidget);
      expect(find.textContaining('the browser stopped'), findsNothing);
      expect(find.text('Latest results'), findsNothing);
    });
  }

  testWidgets('a cancel that does not get through says so and can be pressed again', (tester) async {
    final engine = _Engine()..cancelFails = true;
    await _open(tester, engine, start: ResultsStart.run);
    await tester.tap(find.text('Cancel'));
    await _pumpFor(tester);
    expect(find.text('The job is stuck.'), findsOneWidget);
    engine.cancelFails = false;
    await tester.tap(find.text('Cancel'));
    await _pumpFor(tester);
    expect(find.text('The job is stuck.'), findsNothing);
    expect(_onTop('Cancelling…'), findsOneWidget);
    engine.push({'event': 'cancelled'});
    await _pumpFor(tester);
    expect(find.text('The job is stuck.'), findsNothing);
  });

  testWidgets('a run Claude started counts from when it started', (tester) async {
    final engine = _Engine()
      ..jobStartedAt = DateTime.now().millisecondsSinceEpoch / 1000 - 3725;
    await _open(tester, engine, attach: 'job1');
    expect(tester.widget<Text>(find.descendant(
        of: find.byKey(const Key('elapsed')), matching: find.byType(Text))).data, startsWith('1:02:0'));
    engine.push({'event': 'finished', 'result': _finished});
    await _pumpFor(tester);
    expect(find.textContaining('took 1:02:0'), findsOneWidget);
  });

  test('a time reads as a clock shows it', () {
    expect([for (final s in [0, 42, 75, 3735]) clockLabel(Duration(seconds: s))],
        ['0:00', '0:42', '1:15', '1:02:15']);
  });

  testWidgets('Run… keeps the last results on view, and running comes first', (tester) async {
    final engine = _Engine()
      ..ran = true
      ..holdReport = Completer<void>();
    await _open(tester, engine, start: ResultsStart.ready);
    expect(find.byKey(const ValueKey('grid-email-no-at')), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Run again'), findsOneWidget);
    expect(engine.calls, isNot(contains('/api/jobs/run')));

    await tester.tap(find.text('Run again'));
    await _pumpFor(tester);
    expect(engine.calls, isNot(contains('/api/jobs/run')),
        reason: 'a run would write over the pictures being compared');
    expect(find.byTooltip('It starts once the last results are in.'), findsOneWidget);
    engine.holdReport!.complete();
    await _pumpFor(tester);
    expect(engine.calls.where((c) => c == '/api/jobs/run'), hasLength(1));

    engine.push({'event': 'finished', 'result': _finished});
    await _pumpFor(tester);
    expect(tester.widget(_review), isA<FilledButton>(), reason: 'now there is something to review');
    expect(find.byType(FilledButton), findsOneWidget);
  });

  testWidgets('Watch run is remembered', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final engine = _Engine();
    await _open(tester, engine, start: ResultsStart.ready);
    await tester.tap(find.byKey(const Key('watch-run')));
    await _pumpFor(tester);
    expect((await SharedPreferences.getInstance()).getBool(WatchRun.key), isFalse);
    await tester.pumpWidget(const SizedBox());
    await _open(tester, engine, start: ResultsStart.ready);
    await tester.tap(find.text('Run test'));
    await _pumpFor(tester);
    expect(engine.headed, [false]);
  });

  testWidgets('pictures side by side share a scale and a zoom, and the keys change the view',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('fuzzmark-viewer-')))!;
    addTearDown(() => dir.deleteSync(recursive: true));
    Future<String> png(String name, int height) async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(Colors.teal, BlendMode.src);
      final image = await recorder.endRecording().toImage(400, height);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return (await File('${dir.path}/$name.png').writeAsBytes(data!.buffer.asUint8List())).path;
    }

    final (base, now, diff) = (await tester.runAsync(
        () async => (await png('base', 1600), await png('now', 2000), await png('diff', 1600))))!;
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: buildLightTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showCaptureViewer(context, captures: [
              ResultCapture(
                name: 'page',
                stepIndex: 1,
                path: now,
                baselinePath: base,
                diffPath: diff,
                verdict: 'layout-break',
              ),
            ]),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    final pictures = find.byType(RawImage);
    expect(pictures, findsNWidgets(3));
    Size sizeOf(int i) => tester.getSize(pictures.at(i));
    expect(sizeOf(0).width, closeTo(sizeOf(1).width, 0.1), reason: 'a longer page is not drawn smaller');
    expect(sizeOf(1).height / sizeOf(0).height, closeTo(2000 / 1600, 0.01));

    List<double> scales() => [
          for (final v in tester.widgetList<InteractiveViewer>(find.byType(InteractiveViewer)))
            v.transformationController!.value.getMaxScaleOnAxis(),
        ];
    final panel = tester.getCenter(find.byType(InteractiveViewer).first);
    final pointer = TestPointer(1, ui.PointerDeviceKind.mouse)..hover(panel);
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -200)));
    await tester.pump();
    expect(scales().toSet(), hasLength(1));
    expect(scales().first, greaterThan(1));
    bool canFit() =>
        tester.widget<IconButton>(find.byKey(const Key('viewer-fit'))).onPressed != null;
    expect(canFit(), isTrue);
    await _press(tester, LogicalKeyboardKey.digit0);
    expect(scales(), [1, 1, 1]);
    expect(canFit(), isFalse);
    expect(find.textContaining('Black: unchanged'), findsOneWidget);
    expect(find.text(now), findsNothing, reason: 'a file\'s path is in a tooltip');

    await _press(tester, LogicalKeyboardKey.digit2);
    expect(find.textContaining('Drag the divider'), findsOneWidget);
    double divider() => tester.getCenter(find.byIcon(Icons.swap_horiz)).dx;
    final before = divider();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(divider(), greaterThan(before));
    await _press(tester, LogicalKeyboardKey.digit3);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.digit1);
    expect(find.byType(InteractiveViewer), findsNWidgets(3));
  });

  testWidgets('a run that ends while the screen is covered is compared on coming back',
      (tester) async {
    final engine = _Engine();
    await _open(tester, engine, start: ResultsStart.run);
    final navigator = Navigator.of(tester.element(find.byType(ResultsScreen)));
    unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const Text('over it'))));
    await _pumpFor(tester);
    engine.push({'event': 'finished', 'result': _finished});
    await _pumpFor(tester);
    expect(engine.calls, isNot(contains('/api/projects/tests/report')));
    navigator.pop();
    await _pumpFor(tester, 20);
    expect(engine.calls.where((c) => c == '/api/projects/tests/report'), hasLength(1));
    expect(_onTop('Needs attention:'), findsOneWidget);
  });

  group('reviewing', () {
    testWidgets('the arrow keys step through the changes and A approves the one shown',
        (tester) async {
      final engine = _Engine();
      await _open(tester, engine);
      await tester.tap(_review);
      await _pumpFor(tester);
      expect(find.text('1 of 3'), findsOneWidget);
      expect(_shownInViewer(tester), 'step 4');

      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(_shownInViewer(tester), 'step 4 · email-no-at');
      await _press(tester, LogicalKeyboardKey.arrowRight);
      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(find.text('3 of 3'), findsOneWidget, reason: 'the last stays the last');
      expect(_shownInViewer(tester), 'step 4 · email-plus');
      await _press(tester, LogicalKeyboardKey.arrowLeft);

      await _press(tester, LogicalKeyboardKey.keyA);
      expect(engine.approvals.single, containsPair('variants', ['email-no-at']));
      expect(engine.approvals.single, containsPair('captures', ['contact']));
      expect(_shownInViewer(tester), 'step 4 · email-plus', reason: 'on to the next one');
      expect(find.text('1 approved'), findsOneWidget);
      expect(engine.calls.where((c) => c == '/api/projects/tests/report'), hasLength(1),
          reason: 'the results are compared again once, when the viewer closes');

      await _press(tester, LogicalKeyboardKey.escape);
      await _pumpFor(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Approved 1 capture'), findsOneWidget);
      expect(find.text('Review 2 captures'), findsOneWidget);
    });

    testWidgets('holding A approves only one, and an approved one is not approved again',
        (tester) async {
      final engine = _Engine();
      await _open(tester, engine);
      await _filter(tester, ResultFilter.noBaseline);
      await tester.tap(_review);
      await _pumpFor(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
      await _pumpFor(tester, 4);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
      await _press(tester, LogicalKeyboardKey.keyA);
      expect(engine.approvals, hasLength(1));
      expect(find.widgetWithText(FilledButton, 'Approve'), findsNothing);
    });

    testWidgets('the viewer takes back an approval and shows that capture again', (tester) async {
      final engine = _Engine();
      await _open(tester, engine);
      await tester.tap(_review);
      await _pumpFor(tester);
      expect(find.byKey(const Key('viewer-undo')), findsNothing);
      await _press(tester, LogicalKeyboardKey.keyA);
      await _press(tester, LogicalKeyboardKey.keyA);
      expect(find.text('2 approved'), findsOneWidget);
      expect(find.text('3 of 3'), findsOneWidget);

      await tester.tap(find.byKey(const Key('viewer-undo')));
      await _pumpFor(tester, 4);
      expect(engine.undos, [['/t/email-no-at']], reason: 'the last one only');
      expect(_shownInViewer(tester), 'step 4 · email-no-at');
      expect(find.text('1 approved'), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await _pumpFor(tester, 4);
      expect(engine.undos.last, ['/t/default']);
      expect(_shownInViewer(tester), 'step 4');
      await _press(tester, LogicalKeyboardKey.escape);
      await _pumpFor(tester);
      expect(find.text('Review 3 captures'), findsOneWidget);
      expect(find.byKey(const Key('undo-approval')), findsNothing, reason: 'nothing is left to undo');
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('once everything is approved the viewer says so, and Done closes it', (tester) async {
      await _open(tester, _Engine());
      await tester.tap(_review);
      await _pumpFor(tester);
      for (var i = 0; i < 3; i++) {
        expect(find.text('All approved'), findsNothing);
        await _press(tester, LogicalKeyboardKey.keyA);
      }
      expect(find.text('All approved'), findsOneWidget);
      await tester.tap(find.byKey(const Key('viewer-done')));
      await _pumpFor(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Approved 3 captures'), findsOneWidget);
    });

    testWidgets('Approve all asks nothing, and Undo approval takes all of it back', (tester) async {
      final engine = _Engine();
      await _open(tester, engine);
      await tester.tap(find.text('Approve all 3'));
      await _pumpFor(tester, 20);
      expect(find.byType(Dialog), findsNothing);
      expect(_review, findsNothing);
      await tester.tap(find.byKey(const Key('undo-approval')));
      await _pumpFor(tester, 20);
      expect(engine.undos.single.toSet(), {'/t/default', '/t/email-no-at', '/t/email-plus'});
      expect(find.text('Review 3 captures'), findsOneWidget);
      expect(find.byKey(const Key('undo-approval')), findsNothing);
    });

    testWidgets('what was approved before a failure can still be taken back', (tester) async {
      final engine = _Engine()..failsFor.add('email-plus');
      await _open(tester, engine);
      await tester.tap(find.text('Approve all 3'));
      await _pumpFor(tester, 20);
      expect(find.text('Disk full.'), findsOneWidget);
      expect(engine.approvals, isNotEmpty);
      await tester.tap(find.byKey(const Key('undo-approval')));
      await _pumpFor(tester, 20);
      expect(engine.undos.single, hasLength(engine.approvals.length));
      expect(find.text('Review 3 captures'), findsOneWidget);
    });

    testWidgets('a baseline changed since the approval is left, and it says so', (tester) async {
      final engine = _Engine()..changedSince.add('/t/default');
      await _open(tester, engine);
      await tester.tap(find.text('Approve all 3'));
      await _pumpFor(tester, 20);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await _pumpFor(tester, 20);
      expect(find.text('Review 2 captures'), findsOneWidget);
      expect(find.text('1 baseline has changed since the approval, so it was left as it is.'),
          findsOneWidget);
    });

    testWidgets('a card is included or left out by its box, and a row\'s eye shows only that row',
        (tester) async {
      final engine = _Engine();
      await _open(tester, engine);
      await tester.tap(find.text('Include in approval').first);
      await _pumpFor(tester, 4);
      expect(find.text('Approve 2'), findsOneWidget);
      expect(engine.approvals, isEmpty, reason: 'the box approves nothing itself');
      await tester.tap(find.byKey(const ValueKey('only-email-plus')));
      await _pumpFor(tester, 4);
      expect(find.text('Showing only 1 below; Review and Approve take only that one'), findsOneWidget);
      expect(find.text('Approve 1'), findsOneWidget);
      await tester.tap(find.byTooltip('Stop showing only this row'));
      await _pumpFor(tester, 4);
      expect(find.text('Approve 2'), findsOneWidget);
    });

    testWidgets('a refused approval says why and leaves the capture to review', (tester) async {
      final engine = _Engine()..approveFails = 'two tests share this baseline';
      await _open(tester, engine);
      await tester.tap(_review);
      await _pumpFor(tester);
      await _press(tester, LogicalKeyboardKey.keyA);
      expect(find.text('Two tests share this baseline.'), findsOneWidget);
      expect(find.text('1 of 3'), findsOneWidget);
      expect(
          tester.widget<FilledButton>(find.byKey(const Key('viewer-approve'))).onPressed, isNotNull);
      await _press(tester, LogicalKeyboardKey.escape);
      await _pumpFor(tester);
      expect(find.text('Review 3 captures'), findsOneWidget);
    });

    testWidgets('Compare opens the viewer at that row, and a pass has nothing to approve',
        (tester) async {
      await _open(tester, _Engine());
      expect(find.byKey(const ValueKey('compare-name-script')), findsNothing);
      expect(_in(const ValueKey('compare-email-plus'), 'View'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('compare-email-no-at')));
      await _pumpFor(tester);
      expect(find.text('2 of 3'), findsOneWidget);
      await _press(tester, LogicalKeyboardKey.escape);
      await _pumpFor(tester);
      await tester.tap(find.byKey(const Key('passed-name-script-contact-')));
      await _pumpFor(tester);
      expect(_shownInViewer(tester), 'step 4 · name-script');
      expect(find.byKey(const Key('viewer-approve')), findsNothing);
    });

    testWidgets('a row\'s picture opens the viewer at that row', (tester) async {
      await _open(tester, _Engine());
      await tester.tap(find.byKey(const ValueKey('picture-email-no-at')));
      await _pumpFor(tester);
      expect(find.text('2 of 3'), findsOneWidget);
      expect(_shownInViewer(tester), 'step 4 · email-no-at');
      await _press(tester, LogicalKeyboardKey.escape);
      await _pumpFor(tester);
      await tester.tap(find.byKey(const ValueKey('picture-name-script')));
      await _pumpFor(tester);
      expect(_shownInViewer(tester), 'step 4 · name-script', reason: 'a pass opens alone');
      expect(find.byKey(const Key('viewer-approve')), findsNothing);
    });

    testWidgets('approving says when it takes in another viewport', (tester) async {
      final approved = <CaptureKey>[];
      ResultCapture at(String name, String viewport) => ResultCapture(
          name: name, stepIndex: 1, path: '/a', viewport: viewport, verdict: 'content-change');
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          theme: buildLightTheme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showCaptureViewer(
                context,
                captures: [at('home', 'desktop'), at('home', 'phone'), at('blog', 'desktop')],
                onApprove: (key) async {
                  approved.add(key);
                  return null;
                },
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Approve its 2 viewports'));
      await tester.pumpAndSettle();
      expect(approved, [(variant: controlVariant, name: 'home')]);
      expect(find.text('3 of 3'), findsOneWidget, reason: 'its other viewport is approved too');
      expect(find.widgetWithText(FilledButton, 'Approve'), findsOneWidget);
    });

    testWidgets('Approve all takes every change shown at once', (tester) async {
      final engine = _Engine();
      await _open(tester, engine);
      await tester.tap(find.text('Approve all 3'));
      await _pumpFor(tester, 20);
      expect(engine.approvals.map((a) => (a['variants'] as List).single).toSet(),
          {'default', 'email-no-at', 'email-plus'});
      expect(_review, findsNothing);
    });
  });

  for (final width in [360.0, 832.0]) {
    testWidgets('it fits ${width.round()} px, the smallest window with and without Help',
        (tester) async {
      await _open(tester, _Engine(), size: Size(width, 700));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('approve-selected')), findsOneWidget);
    });
  }

  test('without variants the chips count captures', () {
    final data = ResultsData.fromReport(RunReport.fromJson({
      'report_dir': '/r',
      'report': {
        'entries': [
          {'name': 'a', 'step_index': 1, 'capture_path': '/a', 'verdict': 'pass'},
          {'name': 'b', 'step_index': 2, 'capture_path': '/b', 'verdict': 'size-shift'},
          {'name': 'c', 'step_index': 3, 'capture_path': '/c', 'verdict': 'error'},
        ],
      },
    }));
    expect(data.filters, {
      ResultFilter.all: 3,
      ResultFilter.changed: 1,
      ResultFilter.notCompared: 1,
      ResultFilter.pass: 1,
    });
    expect(data.captures.map((c) => c.name), ['b', 'c', 'a'], reason: 'changes first');
    expect(data.shown(ResultFilter.pass, const {}).captures.map((c) => c.name), ['a']);
    expect(data.attention.map((a) => a.text),
        ['1 visual change to review', '1 capture couldn\'t be compared']);
  });
}

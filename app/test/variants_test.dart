import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/report_screen.dart';
import 'package:fuzzmark_app/screens/variant_grid.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/run_controller.dart';
import 'package:fuzzmark_app/theme.dart';

const _project = '/work/site/project.json';
const _test = 'tests/contact.json';

const _runVariants = [
  {'id': 'default', 'fill': {}, 'status': 'ran'},
  {
    'id': 'email-no-at',
    'fill': {
      '#email': {'value': 'not-an-email', 'expect': 'rejected'},
    },
    'status': 'ran',
    'console_errors': 1,
  },
  {
    'id': 'email-plus',
    'fill': {
      '#email': {'value': 'ada+x@example.com', 'expect': 'accepted'},
    },
    'status': 'skipped',
    'step_index': 3,
    'reason': 'rate-limited',
  },
];

Map<String, dynamic> _outcome(String verdict, {String? variant}) => {
      'step_index': 1,
      'selector': '#email',
      'expected': 'accepted',
      'outcome': verdict == 'pass' ? 'accepted' : 'rejected',
      'verdict': verdict,
      'variant': ?variant,
    };

/// A run of a test with two variants: the control passes, `email-no-at` is
/// rejected as expected after a Honeypot wait, `email-plus` is skipped.
List<Map<String, dynamic>> _events() => [
      {'event': 'job_started'},
      {
        'event': 'started',
        'test_name': 'Contact',
        'total_steps': 9,
        'viewports': <String>[],
        'variants': ['default', 'email-no-at', 'email-plus'],
      },
      {'event': 'variant_started', 'variant': 'default'},
      {'event': 'outcome', ..._outcome('pass')},
      {'event': 'variant_finished', 'variant': 'default', 'status': 'ran'},
      {'event': 'variant_started', 'variant': 'email-no-at'},
      {
        'event': 'console_error',
        'level': 'error',
        'text': 'boom',
        'variant': 'email-no-at',
      },
      {'event': 'outcome', ..._outcome('pass', variant: 'email-no-at')},
      {'event': 'variant_finished', 'variant': 'email-no-at', 'status': 'ran'},
      {
        'event': 'variant_skipped',
        'variant': 'email-plus',
        'index': 3,
        'reason': 'rate-limited',
      },
      {
        'event': 'finished',
        'result': {
          'run_dir': '/work/site/runs/contact',
          'result_path': '/work/site/runs/contact/result.json',
          'result': {
            'test_name': 'Contact',
            'captures': [],
            'outcomes': [_outcome('pass'), _outcome('pass', variant: 'email-no-at')],
            'variants': _runVariants,
          },
        },
      },
    ];

const _shot = 'contact';

Map<String, dynamic> _entry(String verdict, {String? variant}) => {
      'name': _shot,
      'step_index': 4,
      'capture_path': '/missing/${variant ?? 'control'}.png',
      'verdict': verdict,
      'variant': ?variant,
    };

Map<String, dynamic> _gridRow(String id,
        {String? field, String? value, String? expected, String? verdict, String status = 'ran'}) =>
    {
      'id': id,
      'control': id == 'default',
      'field': field,
      'value': value,
      'expected': expected,
      'fill': {},
      'verdict': verdict,
      'outcome': verdict == null ? null : 'rejected',
      'outcome_field': field,
      'rule': verdict == null ? null : 'field-invalid',
      'reason': null,
      'visual': 'no-baseline',
      'viewports': [],
      'status': status,
      'status_step': null,
      'status_reason': status == 'skipped' ? 'rate-limited' : null,
      'console_errors': 0,
      'page_errors': 0,
      'failed_requests': 0,
    };

final _report = {
  'report_dir': '/work/site/reports/contact',
  'index_path': '/work/site/reports/contact/index.html',
  'baselines_dir': '/work/site/baselines',
  'report': {
    'test_name': 'Contact',
    'entries': [_entry('no-baseline'), _entry('no-baseline', variant: 'email-no-at')],
    'verdict_counts': {'no-baseline': 2},
    'outcomes': [
      _outcome('pass'),
      {..._outcome('pass', variant: 'email-no-at'), 'expected': 'rejected'},
    ],
    'console_errors': [
      {'level': 'error', 'text': 'boom', 'variant': 'email-no-at'},
    ],
    'variants': [
      _gridRow('default', expected: 'accepted', verdict: 'pass'),
      _gridRow('email-no-at',
          field: '#email', value: 'not-an-email', expected: 'rejected', verdict: 'pass'),
      _gridRow('email-plus',
          field: '#email', value: 'ada+x@example.com', expected: 'accepted', status: 'skipped'),
    ],
    'variant_counts': {'pass': 2, 'skipped': 1},
  },
};

class _Engine {
  final posts = <String, List<Map<String, dynamic>>>{};

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, body) async {
          final text = await body.bytesToString();
          final path = request.url.path;
          if (text.isNotEmpty) {
            (posts[path] ??= []).add(jsonDecode(text) as Map<String, dynamic>);
          }
          if (path.endsWith('/events')) {
            final sse = _events().map((e) => 'data: ${jsonEncode(e)}\n\n').join();
            return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200,
                headers: {'content-type': 'text/event-stream'});
          }
          final Object reply = switch (path) {
            '/api/projects/tests/report' => _report,
            '/api/projects/baselines/approve' => {
                'test_name': 'Contact',
                'baselines_dir': '/work/site/baselines',
                'written': [
                  {
                    'capture_name': _shot,
                    'source_path': '/s.png',
                    'target_path': '/t.png',
                    'action': 'new',
                  },
                ],
                'skipped': [],
              },
            _ => <String, dynamic>{},
          };
          return http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(reply))), 200);
        }),
      );
}

RunResult _runResult() => RunResult.fromJson({
      'run_dir': '/work/site/runs/contact',
      'result_path': '/work/site/runs/contact/result.json',
      'result': {'test_name': 'Contact', 'captures': [], 'variants': _runVariants},
    });

void main() {
  test('a report parses its grid, counts, and each entry\'s variant', () {
    final report = RunReport.fromJson(_report);
    expect(report.variants.map((r) => r.id), ['default', 'email-no-at', 'email-plus']);
    expect(report.variants[1].worst.rule, 'field-invalid');
    expect(report.variants[2].statusReason, 'rate-limited');
    expect(report.variantCounts, {'pass': 2, 'skipped': 1});
    expect(report.entries.map((e) => e.variant), [null, 'email-no-at']);
    expect(report.consoleErrors.single.variant, 'email-no-at');
  });

  test('the run controller follows each variant and fills the grid', () async {
    final container = ProviderContainer(
      overrides: [apiProvider.overrideWithValue(_Engine().api())],
    );
    addTearDown(container.dispose);
    const key = (projectPath: _project, testRelativePath: _test);
    final done = Completer<RunState>();
    final sub = container.listen<RunState>(runControllerProvider(key), (_, next) {
      if (next.isTerminal && !done.isCompleted) done.complete(next);
    }, fireImmediately: true);
    addTearDown(sub.close);

    await container.read(runControllerProvider(key).notifier).attach('job1');
    final state = await done.future.timeout(const Duration(seconds: 5));
    expect(state.variantIds, ['default', 'email-no-at', 'email-plus']);
    expect(state.variantsDone, 3);
    expect(state.variantProgress['email-plus']?.reason, 'rate-limited');
    expect(state.variantErrors, {'email-no-at': 1});
    expect(state.result?.variants[1].fill['#email']?.expect, 'rejected');

    final rows = gridRowsFromRun(state);
    expect(rows.map((r) => r.id), ['default', 'email-no-at', 'email-plus']);
    expect((rows[0].expected, rows[0].verdict), ('accepted', 'pass'));
    expect((rows[1].field, rows[1].value, rows[1].expected, rows[1].errors),
        ('#email', 'not-an-email', 'rejected', 1));
    expect((rows[2].status, rows[2].statusReason), ('skipped', 'rate-limited'));
  });

  testWidgets('the live grid marks the running row, its wait, and rows to come',
      (tester) async {
    const state = RunState(
      phase: RunPhase.running,
      variantIds: ['default', 'email-no-at', 'email-plus'],
      variantProgress: {
        'default': VariantProgress('ran'),
        'email-no-at': VariantProgress('running'),
      },
      spamChecks: [
        RunSpamCheck(
          stepIndex: 3,
          selector: '#edit-submit',
          waitSeconds: 7,
          outcome: 'waiting_ahead',
          variant: 'email-no-at',
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: VariantGrid(rows: gridRowsFromRun(state), live: true),
        ),
      ),
    ));
    expect(find.text('1 of 3 done'), findsOneWidget);
    expect(find.text('control'), findsOneWidget);
    expect(find.text('running'), findsOneWidget);
    expect(find.text('waiting 7 s for spam protection'), findsOneWidget);
    expect(find.text('waiting'), findsOneWidget);
  });

  group('the report screen', () {
    Future<_Engine> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1600, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final engine = _Engine();
      await tester.pumpWidget(ProviderScope(
        overrides: [apiProvider.overrideWithValue(engine.api())],
        child: MaterialApp(
          theme: buildLightTheme(),
          home: ReportScreen(
            project: FuzzmarkProject.fromJson(
                {'path': _project, 'name': 'site', 'base_url': 'https://site.test/'}),
            runResult: _runResult(),
            testPath: _test,
            onClose: () {},
          ),
        ),
      ));
      await tester.pumpAndSettle();
      return engine;
    }

    Finder row(String id) => find.byKey(ValueKey('grid-$id'));

    testWidgets('shows the grid first and names each capture\'s variant', (tester) async {
      await open(tester);
      expect(find.text('Variants'), findsOneWidget);
      expect(find.text('skipped: the site\'s flood control refused more messages'),
          findsOneWidget);
      expect(find.textContaining('control', findRichText: true), findsWidgets);
      expect(find.textContaining('email-no-at', findRichText: true), findsWidgets);
      expect(find.text('Approve 2'), findsOneWidget);
      expect(
          tester.getTopLeft(find.text('Variants')).dy <
              tester.getTopLeft(find.text('Expected outcomes')).dy,
          isTrue);
    });

    testWidgets('picking rows narrows the captures, outcomes, and errors, and approval',
        (tester) async {
      final engine = await open(tester);
      await tester.tap(find.descendant(of: row('email-no-at'), matching: find.byType(Checkbox)));
      await tester.pumpAndSettle();
      expect(find.text('Approve 1'), findsOneWidget);
      expect(find.text('[error] email-no-at: boom'), findsOneWidget);
      expect(find.byType(FilterChip), findsOneWidget);

      final review = engine.posts['/api/review/state']!.last;
      expect(review['selected_variants'], ['email-no-at']);
      expect(review['selected'], [_shot]);

      await tester.tap(find.text('Approve 1'));
      await tester.pumpAndSettle();
      expect(engine.posts['/api/projects/baselines/approve']!.single,
          containsPair('variants', ['email-no-at']));
      expect(engine.posts['/api/projects/baselines/approve']!.single['captures'], [_shot]);

      await tester.tap(find.text('Show all'));
      await tester.pumpAndSettle();
      expect(find.byType(FilterChip), findsNWidgets(2));
    });

    testWidgets('approving both variants sends one call per variant', (tester) async {
      final engine = await open(tester);
      await tester.tap(find.text('Approve 2'));
      await tester.pumpAndSettle();
      final calls = engine.posts['/api/projects/baselines/approve']!;
      expect(calls.map((c) => c['variants']), [
        ['default'],
        ['email-no-at'],
      ]);
      expect(find.text('Approved 2 captures'), findsOneWidget);
    });
  });
}

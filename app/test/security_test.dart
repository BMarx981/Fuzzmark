import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/findings_panel.dart';
import 'package:fuzzmark_app/screens/results_screen.dart';
import 'package:fuzzmark_app/screens/variant_grid.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/run_controller.dart';
import 'package:fuzzmark_app/theme.dart';

const _project = '/work/site/project.json';
const _test = 'tests/contact.json';
const _script = '<script data-fzm="{fzm}">__fzm(\'{fzm}\')</script>';

Map<String, dynamic> _finding(String kind,
        {String? variant, bool stored = false, int step = 3, String? rule}) =>
    {
      'kind': kind,
      'step_index': step,
      'url': 'https://site.test/contact',
      'evidence': kind == 'sql-error' ? 'You have an error in your SQL syntax' : 'an element: <b data-fzm>',
      'stored': stored,
      'token': 'fzm0badc0de',
      'selector': '#msg',
      'fill_step_index': 1,
      'payload_variant': variant ?? 'default',
      'label': 'script tag',
      'value': _script.replaceAll('{fzm}', 'fzm0badc0de'),
      'rule': ?rule,
      'variant': ?variant,
    };

const _dialog = {
  'step_index': 2,
  'type': 'confirm',
  'message': 'Send this message?',
  'url': 'https://site.test/contact',
};

const _runVariants = [
  {'id': 'default', 'fill': {}, 'status': 'ran'},
  {
    'id': 'msg-script',
    'fill': {
      '#msg': {'value': _script},
    },
    'status': 'ran',
    'security': ['#msg'],
  },
  {
    'id': 'msg-sql',
    'fill': {
      '#msg': {'value': '{fzm}\'"'},
    },
    'status': 'ran',
    'security': ['#msg'],
  },
];

List<Map<String, dynamic>> _events() => [
      {'event': 'job_started'},
      {
        'event': 'started',
        'test_name': 'Contact',
        'total_steps': 9,
        'viewports': <String>[],
        'variants': ['default', 'msg-script', 'msg-sql'],
      },
      {'event': 'variant_started', 'variant': 'default'},
      {'event': 'dialog', 'index': 2, 'type': 'confirm', 'message': 'Send this message?', 'viewport': null},
      {'event': 'variant_finished', 'variant': 'default', 'status': 'ran'},
      {'event': 'variant_started', 'variant': 'msg-script'},
      {
        'event': 'security_finding',
        'index': 3,
        ..._finding('script-executed', variant: 'msg-script')..remove('step_index'),
      },
      {'event': 'variant_finished', 'variant': 'msg-script', 'status': 'ran'},
      {'event': 'variant_started', 'variant': 'msg-sql'},
      {'event': 'variant_finished', 'variant': 'msg-sql', 'status': 'ran'},
      {
        'event': 'finished',
        'result': {
          'run_dir': '/work/site/runs/contact',
          'result_path': '/work/site/runs/contact/result.json',
          'result': {
            'test_name': 'Contact',
            'captures': [],
            'variants': _runVariants,
            'security_findings': [_finding('script-executed', variant: 'msg-script')],
            'dialogs': [_dialog],
          },
        },
      },
    ];

Map<String, dynamic> _gridRow(String id, {String? security, String? cellSecurity}) => {
      'id': id,
      'control': id == 'default',
      'field': id == 'default' ? null : '#msg',
      'value': id == 'default' ? null : _script,
      'expected': null,
      'fill': {},
      'verdict': null,
      'visual': null,
      'viewports': [
        if (cellSecurity != null) {'viewport': 'desktop', 'security': cellSecurity},
      ],
      'status': 'ran',
      'security': ?security,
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
    'entries': [],
    'verdict_counts': {},
    'security_findings': [
      _finding('sql-error', variant: 'msg-sql', rule: 'mariadb-syntax'),
      _finding('script-executed', variant: 'msg-script', stored: true),
    ],
    'dialogs': [_dialog],
    'variants': [
      _gridRow('default'),
      _gridRow('msg-script', security: 'script-executed', cellSecurity: 'script-executed'),
      _gridRow('msg-sql', security: 'sql-error'),
      _gridRow('msg-img', security: 'clean'),
    ],
    'variant_counts': {'not-judged': 1, 'script-executed': 1, 'sql-error': 1, 'clean': 1},
  },
};

FuzzmarkApi _api() => FuzzmarkApi(
      baseUri: Uri.parse('http://engine'),
      client: MockClient.streaming((request, body) async {
        await body.bytesToString();
        final path = request.url.path;
        if (path.endsWith('/events')) {
          final sse = _events().map((e) => 'data: ${jsonEncode(e)}\n\n').join();
          return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200,
              headers: {'content-type': 'text/event-stream'});
        }
        final Object reply = switch (path) {
          '/api/projects/tests/report' => _report,
          '/api/projects/tests/last-run' => {
              'run_dir': '/work/site/runs/contact',
              'result_path': '/work/site/runs/contact/result.json',
              'result': {'test_name': 'Contact', 'captures': [], 'variants': _runVariants},
            },
          _ => <String, dynamic>{},
        };
        return http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(reply))), 200);
      }),
    );

Widget _host(Widget child) => MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );

void main() {
  test('a report parses its security findings, dialogs, and grid verdicts', () {
    final report = RunReport.fromJson(_report);
    final f = report.securityFindings.last;
    expect((f.kind, f.stored, f.selector, f.label, f.variant, f.stepIndex),
        ('script-executed', true, '#msg', 'script tag', 'msg-script', 3));
    expect(report.securityFindings.first.rule, 'mariadb-syntax');
    expect(report.dialogs.single.type, 'confirm');
    expect(report.variants.map((r) => r.security),
        [null, 'script-executed', 'sql-error', 'clean']);
    expect(report.variants[1].viewports.single.security, 'script-executed');
    expect(report.variantCounts['clean'], 1);
  });

  test('a report without them parses as before', () {
    final report = RunReport.fromJson({
      'report_dir': '/r',
      'report': {'test_name': 't', 'entries': [], 'verdict_counts': {}},
    });
    expect(report.securityFindings, isEmpty);
    expect(report.dialogs, isEmpty);
  });

  test('the run controller collects findings and dialogs live and the grid reads them',
      () async {
    final container = ProviderContainer(overrides: [apiProvider.overrideWithValue(_api())]);
    addTearDown(container.dispose);
    const key = (projectPath: _project, testRelativePath: _test);
    final done = Completer<RunState>();
    final sub = container.listen<RunState>(runControllerProvider(key), (_, next) {
      if (next.isTerminal && !done.isCompleted) done.complete(next);
    }, fireImmediately: true);
    addTearDown(sub.close);

    await container.read(runControllerProvider(key).notifier).attach('job1');
    final state = await done.future.timeout(const Duration(seconds: 5));
    final live = state.securityFindings.single;
    expect((live.kind, live.stepIndex, live.selector, live.label, live.variant),
        ('script-executed', 3, '#msg', 'script tag', 'msg-script'));
    expect(state.dialogs.single.message, 'Send this message?');
    expect(state.result?.variants[1].security, ['#msg']);

    final rows = gridRowsFromRun(state);
    expect(rows.map((r) => r.security), [null, 'script-executed', 'clean']);
  });

  test('a live payload row is not clean before its run is in', () {
    const state = RunState(
      phase: RunPhase.running,
      variantIds: ['default', 'msg-script'],
      variantProgress: {'default': VariantProgress('ran'), 'msg-script': VariantProgress('ran')},
    );
    expect(gridRowsFromRun(state).map((r) => r.security), [null, null]);
  });

  testWidgets('the panel puts the worst kind first and marks stored findings', (tester) async {
    final report = RunReport.fromJson(_report);
    await tester.pumpWidget(_host(
      SecurityFindingsPanel(findings: report.securityFindings, dialogs: report.dialogs),
    ));
    expect(find.text('Security findings'), findsOneWidget);
    expect(
        tester.getTopLeft(find.text('script ran')).dy <
            tester.getTopLeft(find.text('database error shown')).dy,
        isTrue);
    expect(find.text('stored'), findsOneWidget);
    expect(find.text('on /contact'), findsNWidgets(2));
    expect(find.byTooltip('https://site.test/contact'), findsWidgets);
    expect(find.text('script tag'), findsNWidgets(2));
    expect(find.text('msg-sql'), findsOneWidget);
    const evidence = '[mariadb-syntax] You have an error in your SQL syntax';
    expect(find.text(evidence), findsNothing, reason: 'raw evidence waits under Details');
    await tester.tap(find.text('Details').last);
    await tester.pump();
    expect(find.text(evidence), findsOneWidget);
    expect(find.textContaining('token fzm0badc0de'), findsOneWidget);
    await tester.tap(find.text('Hide details'));
    await tester.pump();
    expect(find.text(evidence), findsNothing);
    expect(find.textContaining('not proven safe'), findsOneWidget);
    expect(find.text('Dialogs'), findsOneWidget);
    expect(find.text('Send this message?'), findsOneWidget);
  });

  testWidgets('what one payload did on one page is one card, at every viewport', (tester) async {
    final findings = [
      for (final viewport in ['desktop', 'phone'])
        for (final kind in ['markup-injected', 'script-executed'])
          RunSecurityFinding.fromJson(
              {..._finding(kind, variant: 'msg-script'), 'viewport': viewport}),
    ];
    await tester.pumpWidget(_host(SecurityFindingsPanel(findings: findings)));
    expect(find.text('Details'), findsOneWidget);
    expect(find.text('script ran'), findsOneWidget);
    expect(find.text('reached the page as markup'), findsOneWidget);
    expect(find.text('#msg'), findsOneWidget);
    await tester.tap(find.text('Details'));
    await tester.pump();
    expect(find.textContaining('filled at step 1'), findsNWidgets(4));
  });

  testWidgets('a token the run did not fill says so', (tester) async {
    final f = RunSecurityFinding.fromJson({
      'kind': 'markup-injected',
      'step_index': 0,
      'url': 'https://site.test/list',
      'evidence': 'an element',
      'stored': true,
      'token': 'fzm12345678',
    });
    await tester.pumpWidget(_host(SecurityFindingsPanel(findings: [f])));
    expect(find.text('A payload this run did not fill'), findsOneWidget);
  });

  testWidgets('dialogs alone show without a findings heading', (tester) async {
    await tester.pumpWidget(_host(
      SecurityFindingsPanel(findings: const [], dialogs: [RunDialog.fromJson(_dialog)]),
    ));
    expect(find.text('Security findings'), findsNothing);
    expect(find.text('Dialogs'), findsOneWidget);
  });

  testWidgets('the grid shows each row\'s security verdict', (tester) async {
    final report = RunReport.fromJson(_report);
    await tester.pumpWidget(_host(
      VariantGrid(rows: gridRowsFromReport(report)),
    ));
    expect(find.byKey(const ValueKey('security-default')), findsNothing);
    for (final id in ['msg-script', 'msg-sql', 'msg-img']) {
      expect(find.byKey(ValueKey('security-$id')), findsOneWidget);
    }
    expect(find.text('clean: no oracle fired'), findsOneWidget);

    expect(find.text('not judged'), findsOneWidget);
  });

  group('the results screen', () {
    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1600, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [apiProvider.overrideWithValue(_api())],
        child: MaterialApp(
          theme: buildLightTheme(),
          home: ResultsScreen(
            project: FuzzmarkProject.fromJson(
                {'path': _project, 'name': 'site', 'base_url': 'https://site.test/'}),
            testPath: _test,
            start: ResultsStart.latest,
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('puts security findings above the grid with a count at the top', (tester) async {
      await open(tester);
      expect(find.text('2 security findings'), findsOneWidget);
      expect(find.text('Security 2'), findsOneWidget);
      expect(find.text('Clean 1'), findsOneWidget);
      expect(
          tester.getTopLeft(find.text('Security findings')).dy <
              tester.getTopLeft(find.text('Variants')).dy,
          isTrue);
    });

    testWidgets('picking rows narrows the findings', (tester) async {
      await open(tester);
      await tester.tap(find.descendant(
          of: find.byKey(const ValueKey('grid-msg-sql')), matching: find.byType(Checkbox)));
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('security-panel'));
      expect(find.descendant(of: panel, matching: find.text('database error shown')), findsOneWidget);
      expect(find.descendant(of: panel, matching: find.text('script ran')), findsNothing);
      expect(find.descendant(of: panel, matching: find.text('Dialogs')), findsNothing);
    });
  });
}

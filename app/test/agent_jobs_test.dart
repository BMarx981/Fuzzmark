import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/agent_jobs_banner.dart';
import 'package:fuzzmark_app/state/agent_jobs.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/run_controller.dart';
import 'package:fuzzmark_app/theme.dart';

const _project = '/work/site/project.json';
const _test = 'tests/signup.json';

Map<String, dynamic> _agentRun({String id = 'job1', String? test = _test}) => {
      'job_id': id,
      'kind': 'run',
      'state': 'running',
      'origin': 'agent',
      'project': _project,
      'label': 'Signup',
      'test': test,
      'started_at': 1.0,
      'finished_at': null,
    };

String _sse(List<Map<String, dynamic>> events) =>
    events.map((e) => 'data: ${jsonEncode(e)}\n\n').join();

List<Map<String, dynamic>> _runEvents() => [
      {'event': 'job_started', 'job_id': 'job1', 'kind': 'run'},
      {'event': 'started', 'test_name': 'Signup', 'total_steps': 2, 'viewports': []},
      {'event': 'step_started', 'index': 0, 'kind': 'visit', 'viewport': null},
      {'event': 'step_finished', 'index': 0, 'kind': 'visit', 'viewport': null},
      {'event': 'step_started', 'index': 1, 'kind': 'capture', 'viewport': null},
      {
        'event': 'capture',
        'name': 'filled',
        'index': 1,
        'screenshot_path': '/work/site/runs/signup/filled.png',
        'viewport': null,
      },
      {'event': 'step_finished', 'index': 1, 'kind': 'capture', 'viewport': null},
      {
        'event': 'finished',
        'result': {
          'run_dir': '/work/site/runs/signup',
          'result_path': '/work/site/runs/signup/result.json',
          'result': {
            'test_name': 'Signup',
            'captures': [
              {
                'name': 'filled',
                'step_index': 1,
                'screenshot_path': '/work/site/runs/signup/filled.png',
                'viewport': null,
              },
            ],
          },
        },
      },
    ];

class _Engine {
  final requests = <http.BaseRequest>[];
  final bodies = <Map<String, dynamic>>[];
  int eventStreams = 0;

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        token: 't0k',
        client: MockClient.streaming((request, body) async {
          requests.add(request);
          final text = await body.bytesToString();
          if (text.isNotEmpty) bodies.add(jsonDecode(text) as Map<String, dynamic>);
          final path = request.url.path;
          if (path.endsWith('/events')) {
            eventStreams += 1;
            return http.StreamedResponse(
              Stream.value(utf8.encode(_sse(_runEvents()))),
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          }
          final Object reply = switch (path) {
            '/api/jobs' => {'jobs': [_agentRun()]},
            '/api/review/state' => {'project': _project, 'view': {}},
            _ => {'error': 'no route'},
          };
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode(reply))),
            reply is Map && reply.containsKey('error') ? 404 : 200,
          );
        }),
      );
}

Future<RunState> _settled(ProviderContainer container, RunJobKey key) {
  final done = Completer<RunState>();
  final sub = container.listen<RunState>(runControllerProvider(key), (_, next) {
    if (next.isTerminal && !done.isCompleted) done.complete(next);
  }, fireImmediately: true);
  return done.future.timeout(const Duration(seconds: 5)).whenComplete(sub.close);
}

void main() {
  group('FuzzmarkApi', () {
    test('listJobs sends the filters and parses agent metadata', () async {
      final engine = _Engine();
      final jobs = await engine.api().listJobs(origin: 'agent', activeOnly: true);
      final url = engine.requests.single.url;
      expect(url.path, '/api/jobs');
      expect(url.queryParameters, {'origin': 'agent', 'active': 'true'});
      expect(engine.requests.single.headers['Authorization'], 'Bearer t0k');
      final job = jobs.single;
      expect(job.isAgent, isTrue);
      expect(job.project, _project);
      expect(job.label, 'Signup');
      expect(job.test, _test);
    });

    test('JobSnapshot defaults to app origin when the engine omits it', () {
      final job = JobSnapshot.fromJson({'job_id': 'x', 'kind': 'scan', 'state': 'running'});
      expect(job.origin, 'app');
      expect(job.isAgent, isFalse);
      expect(job.test, isNull);
    });

    test('pushReviewState posts the report view', () async {
      final engine = _Engine();
      await engine.api().pushReviewState(
            projectPath: _project,
            open: true,
            testPath: _test,
            testName: 'Signup',
            selected: const ['filled'],
            verdictFilter: const ['layout-break'],
          );
      expect(engine.requests.single.url.path, '/api/review/state');
      expect(engine.bodies.single, {
        'path': _project,
        'open': true,
        'screen': 'report',
        'test': _test,
        'test_name': 'Signup',
        'selected': ['filled'],
        'verdict_filter': ['layout-break'],
      });
    });
  });

  group('RunController.attach', () {
    const key = (projectPath: _project, testRelativePath: _test);

    test('replays a running job and follows it to the end', () async {
      final engine = _Engine();
      final container = ProviderContainer(
        overrides: [apiProvider.overrideWithValue(engine.api())],
      );
      addTearDown(container.dispose);
      final settled = _settled(container, key);

      await container.read(runControllerProvider(key).notifier).attach('job1');
      expect(container.read(runControllerProvider(key)).attached, isTrue);

      final state = await settled;
      expect(state.phase, RunPhase.finished);
      expect(state.attached, isTrue);
      expect(state.handle?.jobId, 'job1');
      expect(state.testName, 'Signup');
      expect(state.stepsDone, 2);
      expect(state.captures.map((c) => c.name), ['filled']);
      expect(state.result?.testName, 'Signup');
      expect(engine.requests.last.url.path, '/api/jobs/job1/events');
    });

    test('attaching to the job already followed does nothing', () async {
      final engine = _Engine();
      final container = ProviderContainer(
        overrides: [apiProvider.overrideWithValue(engine.api())],
      );
      addTearDown(container.dispose);
      final settled = _settled(container, key);
      final controller = container.read(runControllerProvider(key).notifier);
      await controller.attach('job1');
      await settled;
      await controller.attach('job1');
      expect(engine.eventStreams, 1);
    });
  });

  group('describeAgentJob', () {
    test('names the work for each kind', () {
      JobSnapshot job(String kind, {String? label}) => JobSnapshot.fromJson({
            'job_id': 'j',
            'kind': kind,
            'state': 'running',
            'origin': 'agent',
            'label': label,
          });
      expect(describeAgentJob(job('run', label: 'Signup')), 'Claude is running Signup');
      expect(describeAgentJob(job('scan', label: 'http://x/')), 'Claude is scanning http://x/');
      expect(describeAgentJob(job('extract', label: 'http://x/a')),
          'Claude is reading form fields on http://x/a');
      expect(describeAgentJob(job('suggest')), 'Claude is suggesting fuzz values');
    });

    test('only runs with a project and test can be watched', () {
      expect(canWatchAgentJob(JobSnapshot.fromJson(_agentRun())), isTrue);
      expect(canWatchAgentJob(JobSnapshot.fromJson(_agentRun(test: null))), isFalse);
      expect(
        canWatchAgentJob(JobSnapshot.fromJson({..._agentRun(), 'kind': 'scan'})),
        isFalse,
      );
    });
  });

  group('AgentJobsBanner', () {
    Future<void> pump(WidgetTester tester, List<JobSnapshot> jobs,
        void Function(JobSnapshot) onWatch) {
      return tester.pumpWidget(
        ProviderScope(
          overrides: [agentJobsProvider.overrideWith((ref) => Stream.value(jobs))],
          child: MaterialApp(
            theme: buildLightTheme(),
            home: Scaffold(body: AgentJobsBanner(onWatch: onWatch)),
          ),
        ),
      );
    }

    testWidgets('shows what Claude is running and opens it on Watch', (tester) async {
      final watched = <String>[];
      await pump(tester, [JobSnapshot.fromJson(_agentRun())], (j) => watched.add(j.jobId));
      await tester.pump();
      expect(find.text('Claude is running Signup'), findsOneWidget);
      await tester.tap(find.text('Watch'));
      expect(watched, ['job1']);
    });

    testWidgets('has no Watch button for jobs it cannot open', (tester) async {
      await pump(
        tester,
        [JobSnapshot.fromJson({..._agentRun(), 'kind': 'scan', 'label': 'http://x/'})],
        (_) {},
      );
      await tester.pump();
      expect(find.text('Claude is scanning http://x/'), findsOneWidget);
      expect(find.text('Watch'), findsNothing);
    });

    testWidgets('is hidden when Claude has nothing running', (tester) async {
      await pump(tester, const [], (_) {});
      await tester.pump();
      expect(find.textContaining('Claude'), findsNothing);
    });
  });

  test('agentJobsProvider polls the engine for unfinished agent jobs', () async {
    final engine = _Engine();
    final container = ProviderContainer(
      overrides: [
        apiProvider.overrideWithValue(engine.api()),
        agentJobsPollIntervalProvider.overrideWithValue(const Duration(milliseconds: 10)),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(agentJobsProvider, (_, _) {});
    addTearDown(sub.close);
    final jobs = await container.read(agentJobsProvider.future);
    expect(jobs.single.jobId, 'job1');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(engine.requests.length, greaterThan(1));
    expect(engine.requests.first.url.queryParameters, {'origin': 'agent', 'active': 'true'});
  });
}

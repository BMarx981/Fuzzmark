import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/findings_panel.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/run_controller.dart';
import 'package:fuzzmark_app/theme.dart';

const _project = '/work/site/project.json';
const _test = 'tests/contact.json';

const _finding = {
  'step_index': 2,
  'selector': '#email',
  'value': 'not-an-email',
  'expected': 'rejected',
  'outcome': 'accepted',
  'verdict': 'accepted-invalid',
  'rule': 'url-changed',
  'evidence': 'https://site.test/thanks',
};

const _undetermined = {
  'step_index': 5,
  'selector': '#phone',
  'value': '+44 20 7946 0958',
  'expected': 'accepted',
  'outcome': 'undetermined',
  'verdict': 'undetermined',
  'reason': 'no-signal',
};

const _spam = {
  'step_index': 6,
  'selector': '#edit-submit',
  'source': 'honeypot',
  'wait_seconds': 7,
  'outcome': 'passed_on_retry',
};

const _blocked = {
  'step_index': 3,
  'vendor': 'HubSpot',
  'rule': 'hubspot',
  'method': 'POST',
  'url': 'https://forms.hsforms.com/submissions/v3/integration/submit/1/abc',
};

const _sandbox = {
  'step_index': 3,
  'vendor': 'HubSpot',
  'rule': 'hubspot',
  'pattern': '*.hsforms.com/submissions/*/12345678/*',
  'method': 'POST',
  'url': 'https://api.hsforms.com/submissions/v3/integration/submit/12345678/abc',
};

const _vendorBlocked = {
  'step_index': 3,
  'selector': '#email',
  'value': 'a@b',
  'expected': 'rejected',
  'outcome': 'rejected',
  'verdict': 'undetermined',
  'reason': 'vendor-blocked',
};

const _failedCheck = {
  'step_index': 4,
  'check': 'text_visible',
  'verdict': 'assertion-failed',
  'message': 'text not found',
};

List<Map<String, dynamic>> _events() => [
      {'event': 'job_started', 'job_id': 'job1', 'kind': 'run'},
      {'event': 'started', 'test_name': 'Contact', 'total_steps': 3, 'viewports': []},
      {
        'event': 'outcome',
        'index': 2,
        'submit_index': 3,
        'selector': '#email',
        'expected': 'rejected',
        'outcome': 'accepted',
        'verdict': 'accepted-invalid',
        'rule': 'url-changed',
        'reason': null,
        'viewport': null,
      },
      {
        'event': 'spam_check',
        'index': 6,
        'selector': '#edit-submit',
        'source': 'honeypot',
        'wait_seconds': 7,
        'outcome': 'retrying',
        'viewport': null,
      },
      {
        'event': 'spam_check',
        'index': 6,
        'selector': '#edit-submit',
        'source': 'honeypot',
        'wait_seconds': 7,
        'outcome': 'passed_on_retry',
        'viewport': null,
      },
      {
        'event': 'blocked_request',
        'index': 3,
        'vendor': 'HubSpot',
        'method': 'POST',
        'url': 'https://forms.hsforms.com/submissions/v3/integration/submit/1/abc',
        'viewport': null,
      },
      {
        'event': 'sandbox_request',
        'index': 3,
        'vendor': 'HubSpot',
        'pattern': '*.hsforms.com/submissions/*/12345678/*',
        'method': 'POST',
        'url': 'https://api.hsforms.com/submissions/v3/integration/submit/12345678/abc',
        'viewport': null,
      },
      {
        'event': 'assertion',
        'index': 4,
        'check': 'text_visible',
        'verdict': 'assertion-failed',
        'message': 'text not found',
        'viewport': null,
      },
      {
        'event': 'finished',
        'result': {
          'run_dir': '/work/site/runs/contact',
          'result_path': '/work/site/runs/contact/result.json',
          'result': {
            'test_name': 'Contact',
            'captures': [],
            'outcomes': [_finding],
            'assertions': [_failedCheck],
            'blocked_requests': [_blocked],
            'sandbox_requests': [_sandbox],
            'spam_checks': [_spam],
            'novalidate': true,
          },
        },
      },
    ];

class _Engine {
  final bodies = <Map<String, dynamic>>[];

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, body) async {
          final text = await body.bytesToString();
          if (text.isNotEmpty) bodies.add(jsonDecode(text) as Map<String, dynamic>);
          if (request.url.path.endsWith('/events')) {
            final sse = _events().map((e) => 'data: ${jsonEncode(e)}\n\n').join();
            return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200,
                headers: {'content-type': 'text/event-stream'});
          }
          final reply = {
            'path': _project,
            'name': 'site',
            'base_url': 'https://client.example.com/',
            'environment': 'staging',
            'success_selector': '.thanks',
            'resolved': {
              'environment': {
                'environment': 'staging',
                'host': 'client.example.com',
                'source': 'project',
              },
            },
          };
          return http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(reply))), 200);
        }),
      );
}

void main() {
  test('a suggestion carries its expectation', () {
    final s = FieldSuggestion.fromJson(
        {'category': 'format-invalid', 'value': 'x', 'label': 'x', 'expect': 'rejected'});
    expect(s.expect, 'rejected');
    final none = FieldSuggestion.fromJson({'category': 'i18n', 'value': 'x', 'label': 'x'});
    expect(none.expect, isNull);
  });

  test('a report parses outcomes, checks, the bypass, and the environment', () {
    final report = RunReport.fromJson({
      'report_dir': '/r',
      'report': {
        'test_name': 'Contact',
        'outcomes': [_finding, _undetermined],
        'assertions': [_failedCheck],
        'blocked_requests': [_blocked],
        'sandbox_requests': [_sandbox],
        'spam_checks': [_spam],
        'novalidate': true,
        'environment': {'environment': 'local', 'host': 'site.ddev.site', 'source': 'default'},
      },
    });
    expect(report.findings.map((o) => o.verdict), ['accepted-invalid']);
    expect(report.outcomes.last.reason, 'no-signal');
    expect(report.failedAssertions.single.check, 'text_visible');
    expect(report.novalidate, isTrue);
    expect(report.environment?.host, 'site.ddev.site');
    expect(report.blockedRequests.single.vendor, 'HubSpot');
    expect(report.blockedRequests.single.stepIndex, 3);
    expect(report.blockedRequests.single.rule, 'hubspot');
    expect(report.sandboxRequests.single.pattern, '*.hsforms.com/submissions/*/12345678/*');
    expect(report.sandboxRequests.single.stepIndex, 3);
    expect(report.spamChecks.single.waitSeconds, 7);
    expect(report.spamChecks.single.outcome, 'passed_on_retry');
  });

  test('project settings post only the changes and read back the result', () async {
    final engine = _Engine();
    final project = await engine.api().updateProjectSettings(
      projectPath: _project,
      changes: {'environment': 'staging', 'success_text': null},
    );
    expect(engine.bodies.single,
        {'path': _project, 'environment': 'staging', 'success_text': null});
    expect(project.environment, 'staging');
    expect(project.successSelector, '.thanks');
    expect(project.resolvedEnvironment?.source, 'project');
  });

  test('the run controller collects outcomes and checks as they arrive', () async {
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
    expect(state.outcomes.single.rule, 'url-changed');
    expect(state.outcomes.single.isFinding, isTrue);
    expect(state.assertions.single.passed, isFalse);
    expect(state.result?.outcomes.single.value, 'not-an-email');
    expect(state.result?.novalidate, isTrue);
    expect(state.blockedRequests.single.method, 'POST');
    expect(state.blockedRequests.single.stepIndex, 3);
    expect(state.result?.blockedRequests.single.vendor, 'HubSpot');
    expect(state.sandboxRequests.single.pattern, '*.hsforms.com/submissions/*/12345678/*');
    expect(state.result?.sandboxRequests.single.url, endsWith('/12345678/abc'));
    expect(state.failedRequests, isEmpty);
    expect(state.spamChecks.single.outcome, 'passed_on_retry');
    expect(state.result?.spamChecks.single.selector, '#edit-submit');
  });

  testWidgets('the findings panel names each verdict and asks for a success signal',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(
        body: FindingsPanel(
          outcomes: [RunOutcome.fromJson(_finding), RunOutcome.fromJson(_undetermined)],
          assertions: [RunAssertion.fromJson(_failedCheck)],
          novalidate: true,
        ),
      ),
    ));
    expect(find.text('accepted invalid input'), findsOneWidget);
    expect(find.text('undetermined'), findsNWidgets(2));
    expect(find.text('failed'), findsOneWidget);
    expect(find.text('browser validation bypassed'), findsOneWidget);
    expect(find.textContaining('the page gave no sign either way. In Settings'), findsOneWidget);
    expect(find.textContaining('the service never answered'), findsNothing);
  });

  test('a final spam check replaces the wait for its step and viewport', () {
    RunSpamCheck check(int step, String outcome, {String? viewport}) =>
        RunSpamCheck(
          stepIndex: step,
          selector: '#go',
          waitSeconds: 5,
          outcome: outcome,
          viewport: viewport,
        );
    final waiting = mergeSpamChecks(const [], [
      check(2, 'retrying', viewport: 'desktop'),
      check(2, 'retrying', viewport: 'mobile'),
    ]);
    expect(waiting.every((c) => c.isRetrying), isTrue);
    final merged = mergeSpamChecks(waiting, [
      check(2, 'rejected_again', viewport: 'mobile'),
      check(4, 'over_cap', viewport: 'desktop'),
    ]);
    expect(merged.map((c) => '${c.stepIndex} ${c.viewport} ${c.outcome}'), [
      '2 desktop retrying',
      '2 mobile rejected_again',
      '4 desktop over_cap',
    ]);
  });

  testWidgets('the spam panel names each wait and explains an unresolved one',
      (tester) async {
    Future<void> pump(List<Map<String, dynamic>> checks) =>
        tester.pumpWidget(MaterialApp(
          theme: buildLightTheme(),
          home: Scaffold(
            body: SpamChecksPanel(
                checks: checks.map(RunSpamCheck.fromJson).toList()),
          ),
        ));
    await pump([_spam]);
    expect(find.text('Spam protection'), findsOneWidget);
    expect(find.text('asked to wait 7 s'), findsOneWidget);
    expect(find.text('passed on retry'), findsOneWidget);
    expect(find.textContaining('still refused'), findsNothing);
    await pump([
      {..._spam, 'outcome': 'retrying'},
      {..._spam, 'step_index': 9, 'outcome': 'rejected_again'},
    ]);
    expect(find.text('waiting, then retrying'), findsOneWidget);
    expect(find.text('rejected again after waiting'), findsOneWidget);
    expect(find.textContaining('still refused'), findsOneWidget);
    expect(spamLabel(1), '1 spam check');
    expect(spamLabel(3), '3 spam checks');
  });

  testWidgets('the spam panel shows limits carried across runs and runs not started',
      (tester) async {
    final merged = mergeSpamChecks(
      mergeSpamChecks(const [], [
        RunSpamCheck.fromJson(
            {..._spam, 'outcome': 'waiting_ahead', 'viewport': 'mobile'}),
      ]),
      [
        RunSpamCheck.fromJson(
            {..._spam, 'outcome': 'waited_ahead', 'viewport': 'mobile'}),
      ],
    );
    expect(merged.map((c) => c.outcome), ['waited_ahead']);

    await tester.pumpWidget(MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(
        body: SpamChecksPanel(
          checks: [
            ...merged,
            RunSpamCheck.fromJson({
              'step_index': 2,
              'selector': '#send',
              'source': 'drupal-contact-flood',
              'wait_seconds': 0,
              'outcome': 'rate_limited',
              'viewport': 'desktop',
            }),
          ],
          skipped: [
            RunSkippedRun.fromJson(
                {'step_index': 2, 'reason': 'rate-limited', 'viewport': 'tablet'}),
          ],
        ),
      ),
    ));
    expect(find.text('waited out ahead of the click'), findsOneWidget);
    expect(find.text('refused: too many messages sent'), findsOneWidget);
    expect(find.text('asked to wait 0 s'), findsNothing);
    expect(
        find.text("tablet not run: step 2, the site's flood control refused "
            'more messages'),
        findsOneWidget);
    expect(find.textContaining('were not started'), findsOneWidget);
  });

  testWidgets('blocked form service requests get their own panel and explain the undetermined',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(
        body: Column(
          children: [
            FindingsPanel(
              outcomes: [RunOutcome.fromJson(_vendorBlocked)],
              assertions: const [],
            ),
            BlockedRequestsPanel(requests: [RunBlockedRequest.fromJson(_blocked)]),
          ],
        ),
      ),
    ));
    expect(find.textContaining('the service never answered'), findsOneWidget);
    expect(find.textContaining('the page gave no sign either way. In Settings'), findsNothing);
    expect(find.text('Blocked form service requests'), findsOneWidget);
    expect(find.text('HubSpot'), findsOneWidget);
    expect(find.textContaining('POST https://forms.hsforms.com/'), findsOneWidget);
    expect(find.textContaining('--allow-vendor-submit'), findsNothing);
    expect(find.textContaining('Form service sandboxes in Settings'), findsOneWidget);
    expect(blockedLabel(1), '1 form service request blocked');
    expect(blockedLabel(2), '2 form service requests blocked');
  });

  testWidgets('sandbox sends get their own panel naming the pattern', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(
        body: SandboxRequestsPanel(requests: [RunSandboxRequest.fromJson(_sandbox)]),
      ),
    ));
    expect(find.text('Sent to sandbox accounts'), findsOneWidget);
    expect(find.text('HubSpot'), findsOneWidget);
    expect(find.text('matched *.hsforms.com/submissions/*/12345678/*'), findsOneWidget);
    expect(find.textContaining('POST https://api.hsforms.com/'), findsOneWidget);
    expect(sandboxLabel(1), '1 sent to sandbox');
    expect(sandboxLabel(2), '2 sent to sandbox');
  });
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/api/errors.dart';
import 'package:fuzzmark_app/screens/capture_card.dart';
import 'package:fuzzmark_app/screens/findings_panel.dart';
import 'package:fuzzmark_app/theme.dart';
import 'package:fuzzmark_app/theme/fuzzmark_widgets.dart';

const _refusal = "Refused: step 5 clicks a submit button (#send) on shop.example, which is a "
    'production environment (no local or staging host rule matches it, so it defaults to '
    'production). If shop.example is not production, set "environment" to "staging" or "local" '
    'in /p/project.json. To submit forms on production on purpose, run it from the CLI '
    '(fuzzmark run or fuzzmark check) with --allow-submit.';

/// Raw errors, as they reach the app, with how the sentence for each starts.
final _errors = <(Object, String)>[
  ('scan job stream closed before a terminal event', 'Fuzzmark lost touch with its engine'),
  ('starter_test job stream ended without a terminal event', 'Fuzzmark lost touch with its engine'),
  ("ClientException with SocketException: Connection refused (OS Error: Connection refused, "
      'errno = 61), uri=http://127.0.0.1:5/api', 'Fuzzmark\'s engine isn\'t answering.'),
  ('Page.goto: net::ERR_CONNECTION_REFUSED at http://localhost:8000/', 'Nothing answered at http://localhost:8000/.'),
  ('the start page http://shop.test/ did not open: Page.goto: net::ERR_CONNECTION_REFUSED at http://shop.test/',
      'Nothing answered at http://shop.test/.'),
  ('the start page http://shop.test/ did not open: Page.goto: Timeout 15000ms exceeded.',
      'http://shop.test/ didn\'t open within 15 seconds.'),
  ('the start page http://shop.test/ answered 503 and has no link to go on with',
      'The site answered http://shop.test/ with an error (503).'),
  ('the start page http://shop.test/x answered 404 and has no link to go on with',
      'There is no page at http://shop.test/x (404).'),
  ('the start page http://shop.test/ answered 403 and has no link to go on with',
      'The site refused to show http://shop.test/ (403).'),
  ('the start page http://shop.test/ leads to https://www.shop.test/, which is another site',
      'http://shop.test/ leads to https://www.shop.test/, which counts as another site.'),
  ("the site's robots.txt asks scanners not to visit the start page http://shop.test/",
      'The site\'s robots.txt asks scanners not to visit http://shop.test/.'),
  ('scans never visit a page like the start page http://shop.test/logout (logout)',
      'A scan never opens a page like http://shop.test/logout,'),
  (EngineApiException(400, 'refusing to overwrite existing file: /p/shop/project.json'),
      'There is already a project in /p/shop.'),
  ('net::ERR_NAME_NOT_RESOLVED at https://shpo.example/x', 'No site was found at shpo.example.'),
  ('net::ERR_CERT_AUTHORITY_INVALID at https://shop.test/', 'The browser doesn\'t trust the HTTPS certificate of shop.test.'),
  ('net::ERR_ABORTED at https://shop.test/', 'The browser couldn\'t open https://shop.test/ (ERR_ABORTED).'),
  ('Locator.click: Timeout 10000ms exceeded.', 'The page didn\'t get there within 10 seconds.'),
  ('step 4 could not run: nothing on the page matches #go', 'Step 4: nothing on the page matches #go.'),
  (EngineApiException(400, 'refusing to overwrite existing file: /p/tests/home-smoke.json'),
      'There is already a test in home-smoke.json.'),
  (EngineApiException(400, 'project file not found: /p/project.json'), 'The project isn\'t at /p/project.json any more.'),
  (EngineApiException(409, 'the pictures of this run are gone: a newer run of the test replaced them, '
      "or they were deleted. Use the test's latest run, or run it again."),
      'The pictures of these results are gone: a newer run replaced them,'),
  (EngineApiException(404, 'walk w1 is closed or unknown; rebuild it from its steps'), 'The browser closed before this finished.'),
  (EngineApiException(500, 'internal error: KeyError'), 'Something went wrong inside Fuzzmark.'),
  (EngineApiException(403, _refusal),
      'Fuzzmark doesn\'t submit forms on shop.example, because it counts as a live site (production).'),
  (const FormatException('Unexpected character'), 'Something went wrong inside Fuzzmark.'),
  ('EngineStartupException: Could not locate fuzzmark binary. Set FUZZMARK_BIN.', 'Fuzzmark\'s engine, the part that runs the browser, wasn\'t found.'),
];

void main() {
  test('an error reads as a sentence and what to do next', () {
    for (final (raw, start) in _errors) {
      final plain = plainError(raw);
      expect(plain, startsWith(start), reason: '$raw');
      expect(plain, endsWith('.'), reason: '$raw');
      for (final jargon in ['Exception', 'terminal event', '--allow', 'ms exceeded', 'net::', 'errno']) {
        expect(plain, isNot(contains(jargon)), reason: '$raw');
      }
      expect(plainError(plain), plain, reason: 'going through twice changes nothing: $raw');
    }
  });

  test('an error with no words of its own keeps the engine\'s, as a sentence', () {
    expect(plainError(EngineApiException(409, 'that name is taken')), 'That name is taken.');
    expect(plainError('EngineApiException(409): that name is taken'), 'That name is taken.');
    expect(plainError('Why not?'), 'Why not?');
    expect(plainError(''), 'Something went wrong. Try again.');
    expect(knownError('that name is taken'), isNull);
  });

  test('a refusal on a host the project does not cover does not point at its settings', () {
    final other = _refusal.replaceFirst('If shop.example is not production',
        'shop.example is not the host of the project\'s base_url');
    expect(plainError(_refusal), contains('set Environment to staging or local'));
    expect(plainError(other), isNot(contains('set Environment')));
    final fills = _refusal.replaceFirst('clicks a submit button (#send)',
        "fills the security payload '<b>\n on x' into #q");
    expect(plainError(fills), startsWith('Fuzzmark doesn\'t send security values to shop.example'));
  });

  test('why a variant stopped is short, and in words where there are any', () {
    expect(stopReasonLabel('Locator.fill: Timeout 10000ms exceeded.'),
        'the page didn\'t get there within 10 seconds');
    expect(stopReasonLabel('nothing on the page matches #go'), 'nothing on the page matches #go');
    expect(stopReasonLabel('the step failed'), 'the step failed');
  });

  testWidgets('the banner shows the plain words and copies the raw error with them', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,
        (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    const raw = 'scan job stream closed before a terminal event';
    await tester.pumpWidget(MaterialApp(
      theme: buildLightTheme(),
      home: const Scaffold(body: FuzzErrorBanner(message: raw)),
    ));
    expect(find.textContaining('lost touch with its engine'), findsOneWidget);
    expect(find.textContaining('terminal event'), findsNothing);
    await tester.tap(find.byTooltip('Copy error'));
    await tester.pump();
    expect(copied, '${plainError(raw)}\n\n$raw');
  });

  test('likeness is a percentage, never rounded up to the one it missed', () {
    expect(likeness(1), '100% alike');
    expect(likeness(0.99999), '99.9% alike');
    expect(likeness(0.98996, 0.99), '98.9% alike, passes from 99%');
    expect(likeness(0.99, 0.995), '99% alike, passes from 99.5%');
  });

  test('what one value did on one page is one finding, however it landed', () {
    RunSecurityFinding finding(String kind, {String url = 'https://s.test/thanks?id=1', bool stored = false}) =>
        RunSecurityFinding(
            kind: kind, stepIndex: 1, url: url, evidence: 'e', token: 'fzm1', stored: stored);
    final both = [finding('markup-injected'), finding('script-executed')];
    expect(securityCards(both), hasLength(1));
    expect(securityCards(both).values.single.first.kind, 'script-executed', reason: 'the worst first');
    expect(securityCards([...both, finding('markup-injected', url: 'https://s.test/list', stored: true)]),
        hasLength(2));
  });
}

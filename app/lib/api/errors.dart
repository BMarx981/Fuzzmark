import 'client.dart';

/// What went wrong, as a sentence and what to do next.
///
/// Every error the app shows goes through here. The engine words its errors
/// for the command line and for Claude too, and Dart and the browser for
/// programmers; those a user can meet are put in the app's words, and any
/// other keeps its own, tidied into a sentence. What this answers can go
/// through it again unchanged.
String plainError(Object error) {
  final raw = rawError(error);
  return knownError(raw) ?? _sentence(raw);
}

/// [raw] in the app's own words, or null when it has none for it.
String? knownError(String raw) {
  final step = RegExp(r'^step (\d+)\b').firstMatch(raw)?.group(1);
  for (final (pattern, say) in _known) {
    final m = pattern.firstMatch(raw);
    if (m == null) continue;
    final text = say(m);
    return step == null ? text : 'Step $step: ${text[0].toLowerCase()}${text.substring(1)}';
  }
  return null;
}

/// The error as it came, without the name of the exception that carried it.
String rawError(Object error) {
  final text = error is EngineApiException ? error.message : '$error';
  return text
      .replaceFirst(RegExp(r'^(EngineApiException\(\d+\)|EngineStartupException|Exception): '), '')
      .trim();
}

String _sentence(String text) {
  if (text.isEmpty) return 'Something went wrong. Try again.';
  final capital = text.startsWith(RegExp(r'https?://'))
      ? text
      : '${text[0].toUpperCase()}${text.substring(1)}';
  return RegExp(r'[.!?:…)]$').hasMatch(capital) || capital.contains('\n') ? capital : '$capital.';
}

const _reopen = 'Quit Fuzzmark and open it again.';

String _host(String url) => Uri.tryParse(url)?.host ?? '';

/// The address a browser error names, or "the site" without one.
String _site(RegExpMatch m, {bool hostOnly = false}) {
  final url = RegExp(r'https?://[^\s"]+').firstMatch(m.input)?.group(0);
  if (url == null) return 'the site';
  final host = _host(url);
  return hostOnly && host.isNotEmpty ? host : url;
}

String _refused(RegExpMatch m) {
  final host = m.group(2)!;
  final what = m.group(1) == 'fills' ? 'send security values to' : 'submit forms on';
  final why = 'Fuzzmark doesn\'t $what $host, because it counts as a live site (production).';
  return m.input.contains('is not the host of the project')
      ? '$why It isn\'t this project\'s own site, so the project\'s Environment setting '
          'doesn\'t cover it.'
      : '$why If it is really a test copy, set Environment to staging or local in the '
          'project\'s Settings.';
}

/// The errors with words of their own, the first that matches deciding.
final List<(RegExp, String Function(RegExpMatch))> _known = [
  (
    RegExp(
        r'^Refused: .*?\b(submits|clicks|fills) .* on (\S+), which is a production environment',
        dotAll: true),
    _refused,
  ),

  // Why a scan had nowhere to start.
  (
    RegExp(r'^the start page (\S+) did not open: .*Timeout (\d+)ms exceeded'),
    (m) => '${m.group(1)} didn\'t open within ${(int.parse(m.group(2)!) / 1000).round()} seconds. '
        'Check that the site is running, then scan again.',
  ),
  (
    RegExp(r'^the start page (\S+) answered (\d+) and has no link'),
    (m) {
      final (url, status) = (m.group(1)!, int.parse(m.group(2)!));
      if (status == 403) {
        return 'The site refused to show $url (403). Check the address, and that this computer '
            'is allowed to open it.';
      }
      return status >= 500
          ? 'The site answered $url with an error ($status). Check that it is running, then '
              'scan again.'
          : 'There is no page at $url ($status). Check the address, then scan again.';
    },
  ),
  (
    RegExp(r'^the start page (\S+) leads to (\S+), which is another site'),
    (m) => '${m.group(1)} leads to ${m.group(2)}, which counts as another site. To test that '
        'one, scan again with it as the start address.',
  ),
  (
    RegExp(r"^the site's robots\.txt asks scanners not to visit the start page (\S+)"),
    (m) => 'The site\'s robots.txt asks scanners not to visit ${m.group(1)}. If the site is '
        'yours, scan again with Ignore robots.txt ticked under More settings.',
  ),
  (
    RegExp(r'^scans never visit a page like the start page (\S+)'),
    (m) => 'A scan never opens a page like ${m.group(1)}, since opening it can log out or '
        'delete something. Scan again from another page.',
  ),

  // The browser and the site under test.
  (
    RegExp(r'ERR_CONNECTION_REFUSED|ERR_ADDRESS_UNREACHABLE|ERR_CONNECTION_TIMED_OUT'),
    (m) => 'Nothing answered at ${_site(m)}. Check that the site is running, then try again.',
  ),
  (
    RegExp(r'ERR_NAME_NOT_RESOLVED'),
    (m) => 'No site was found at ${_site(m, hostOnly: true)}. Check the address for a typo, '
        'then try again.',
  ),
  (
    RegExp(r'ERR_INTERNET_DISCONNECTED|ERR_NETWORK_CHANGED'),
    (_) => 'The network connection dropped. Check it, then try again.',
  ),
  (
    RegExp(r'ERR_CERT_\w+|ERR_SSL_\w+'),
    (m) => 'The browser doesn\'t trust the HTTPS certificate of ${_site(m, hostOnly: true)}. '
        'Fix the certificate, or use the site\'s http:// address.',
  ),
  (
    RegExp(r'net::(ERR_\w+)'),
    (m) => 'The browser couldn\'t open ${_site(m)} (${m.group(1)}). Check that it opens in your '
        'own browser, then try again.',
  ),
  (
    RegExp(r'Timeout (\d+)ms exceeded'),
    (m) {
      final s = int.parse(m.group(1)!) / 1000;
      final seconds = s == s.roundToDouble() ? '${s.round()}' : s.toStringAsFixed(1);
      return 'The page didn\'t get there within $seconds seconds. It may be slow, or have '
          'changed. Try again.';
    },
  ),
  (
    RegExp(r'nothing on the page matches (?!.*The page may have changed)(.+?)\.?$'),
    (m) => 'Nothing on the page matches ${m.group(1)}. The page may have changed since this '
        'was added.',
  ),
  (
    RegExp(r"Executable doesn't exist|playwright install"),
    (_) => 'The browser Fuzzmark tests with isn\'t installed. In Terminal, run '
        '"playwright install chromium", then try again.',
  ),
  (
    RegExp(r"has been closed|walk's browser (stopped|did not answer)|"
        r'\bwalk \S+ (is closed|has no page)|no open walk'),
    (_) => 'The browser closed before this finished. Try again.',
  ),

  // The project's files.
  (
    RegExp(r'refusing to overwrite existing file: (.+)[\\/]project\.json$'),
    (m) => 'There is already a project in ${m.group(1)}. Choose another name or folder.',
  ),
  (
    RegExp(r'refusing to overwrite existing file: (.+)'),
    (m) => 'There is already a test in ${m.group(1)!.split(RegExp(r'[\\/]')).last}. '
        'Save this one under another name.',
  ),
  (
    RegExp(r"the test's file changed since it was opened"),
    (_) => 'The test\'s file changed since you opened it, so nothing was saved.',
  ),
  (
    RegExp(r'project file not found: (.+)'),
    (m) => 'The project isn\'t at ${m.group(1)} any more. If you moved its folder, open its '
        'project.json from the new place.',
  ),
  (
    RegExp(r'project has no saved scan|scan file (not found|is not valid|must be)'),
    (_) => 'There is no saved scan to read. Scan the site again.',
  ),
  (
    RegExp(r'test file not found: (.+)'),
    (m) => 'The test\'s file isn\'t at ${m.group(1)} any more. It may have been moved or deleted.',
  ),
  (
    RegExp(r'no saved run for (.+?);'),
    (_) => 'This test has no results yet. Run it first.',
  ),
  (
    RegExp(r'^the pictures of this run are gone'),
    (_) => 'The pictures of these results are gone: a newer run replaced them, or they were '
        'deleted. Open the test again for its latest results, or run it again.',
  ),
  (
    RegExp(r'saved run is (unreadable|not a JSON)'),
    (_) => 'The last results can\'t be read. Run the test again.',
  ),
  (
    RegExp(r'vendor_sandboxes\[(\d+)\]: (.+)', dotAll: true),
    (m) => 'Line ${int.parse(m.group(1)!) + 1}: ${m.group(2)}',
  ),

  // The engine itself.
  (
    RegExp(r'Could not locate fuzzmark binary'),
    (_) => 'Fuzzmark\'s engine, the part that runs the browser, wasn\'t found. Install it, or '
        'set FUZZMARK_BIN to where it is, then press Retry.',
  ),
  (
    RegExp(r'did not become ready within (\d+)s'),
    (m) => 'Fuzzmark\'s engine didn\'t start within ${m.group(1)} seconds. Press Retry.',
  ),
  (
    RegExp(r'FUZZMARK_ENGINE_URL=(\S+) is set but'),
    (m) => 'No engine answers at ${m.group(1)}, where FUZZMARK_ENGINE_URL says it is. Start it '
        'there, or open Fuzzmark without that setting.',
  ),
  (
    RegExp(r'ProcessException'),
    (_) => 'Fuzzmark\'s engine couldn\'t be started. Press Retry.',
  ),
  (
    RegExp(r'stream (closed before|ended without) a terminal event|job finished without a result|'
        r'job not finished|job not found'),
    (_) => 'Fuzzmark lost touch with its engine before this finished. Try again. If it keeps '
        'happening, quit Fuzzmark and open it again.',
  ),
  (
    RegExp(r'SocketException|ClientException|HttpException|Connection closed (before|while)'),
    (_) => 'Fuzzmark\'s engine isn\'t answering. $_reopen',
  ),
  (
    RegExp(r'missing or invalid bearer token|^no route for '),
    (_) => 'The engine that is running doesn\'t belong to this copy of Fuzzmark. $_reopen',
  ),
  (
    RegExp(r'^(internal error: |Bad state: |FormatException|TimeoutException|Null check operator|'
        r"type '.+' is not a subtype|\w*(Error|Exception)\b)"),
    (_) => 'Something went wrong inside Fuzzmark. Try again. If it keeps happening, copy this '
        'error into a bug report.',
  ),
];

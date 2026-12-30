import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/findings_panel.dart';
import 'package:fuzzmark_app/screens/page_picture.dart';
import 'package:fuzzmark_app/screens/paths.dart';
import 'package:fuzzmark_app/screens/results_screen.dart';
import 'package:fuzzmark_app/screens/test_builder_screen.dart';
import 'package:fuzzmark_app/state/appearance.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';

const _project = '/work/site/project.json';

String _sse(List<Map<String, dynamic>> events) =>
    events.map((e) => 'data: ${jsonEncode(e)}\n\n').join();

final _runEvents = [
  {'event': 'job_started', 'job_id': 'job1', 'kind': 'run'},
  {'event': 'started', 'test_name': 'signup', 'total_steps': 2, 'viewports': []},
  {'event': 'step_started', 'index': 0, 'kind': 'visit', 'viewport': null},
  {'event': 'step_finished', 'index': 0, 'kind': 'visit', 'viewport': null},
  {
    'event': 'capture',
    'name': 'filled',
    'index': 1,
    'screenshot_path': '/work/site/runs/signup/filled.png',
    'viewport': null,
  },
  {
    'event': 'finished',
    'result': {
      'run_dir': '/work/site/runs/signup',
      'result_path': '/work/site/runs/signup/result.json',
      'result': {
        'test_name': 'signup',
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

FuzzmarkApi _api() => FuzzmarkApi(
      baseUri: Uri.parse('http://engine'),
      token: 't0k',
      client: MockClient.streaming((request, body) async {
        if (request.url.path.endsWith('/events')) {
          return http.StreamedResponse(Stream.value(utf8.encode(_sse(_runEvents))), 200,
              headers: {'content-type': 'text/event-stream'});
        }
        return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({'error': 'no route'}))), 404);
      }),
    );

void main() {
  group('words for codes', () {
    test('page addresses show their path', () {
      expect(shortPageUrl('https://site.test/contact'), '/contact');
      expect(shortPageUrl('https://site.test/'), '/');
      expect(shortPageUrl('https://site.test'), '/');
      expect(shortPageUrl('https://site.test/search?q=%3Cb%3E'), '/search?…');
      expect(shortPageUrl('file:///Users/x/fixtures/security/reflect.html'), '/reflect.html');
      expect(shortPageUrl('not a url'), 'not a url');
    });

    test('field kinds read as words', () {
      expect(fieldKindLabel('input', 'email'), 'email field');
      expect(fieldKindLabel('input', 'text'), 'text field');
      expect(fieldKindLabel('input', null), 'text field');
      expect(fieldKindLabel('input', 'tel'), 'phone field');
      expect(fieldKindLabel('input', 'url'), 'web address field');
      expect(fieldKindLabel('textarea', null), 'text area');
      expect(fieldKindLabel('select', null), 'dropdown');
      expect(fieldKindLabel('input', 'checkbox'), 'checkbox');
      expect(fieldKindLabel('input', 'radio'), 'radio button');
    });

    test('checks and signals read as words, and unknown ones as named', () {
      expect(checkLabel('text_visible'), 'Text is visible');
      expect(checkLabel('no_console_errors'), 'No console errors');
      expect(checkLabel('something_new'), 'something_new');
      expect(ruleLabel('cf7-sent'), 'Contact Form 7 said the message was sent');
      expect(ruleLabel('rule-from-later'), 'rule-from-later');
      expect(outcomeDetail(rule: 'cf7-sent', evidence: 'Thank you'),
          'Contact Form 7 said the message was sent: Thank you');
      expect(outcomeDetail(rule: 'cf7-sent', reason: 'no-signal'),
          'the page gave no sign either way');
      expect(outcomeDetail(reason: 'reason-from-later'), 'reason-from-later');
      expect(outcomeDetail(reason: 'vendor-blocked', evidence: 'HubSpot'),
          'the request to the form service was blocked: HubSpot');
    });
  });

  group('paths', () {
    test('a test is named by its file', () {
      expect(testNameOf('tests/contact-email.json'), 'contact-email');
      expect(testNameOf('/a/b/tests/home.json'), 'home');
      expect(testNameOf('home'), 'home');
    });

    test('paths resolve against the project folder', () {
      expect(resolveInProject(_project, 'tests/a.json'), '/work/site/tests/a.json');
      expect(resolveInProject(_project, '/elsewhere/a.json'), '/elsewhere/a.json');
    });

    test('the home folder is written ~', () {
      expect(homeShort('/Users/me/Projects/site', home: '/Users/me'), '~/Projects/site');
      expect(homeShort('/Users/me', home: '/Users/me'), '~');
      expect(homeShort('/Users/meadow/x', home: '/Users/me'), '/Users/meadow/x');
    });

    test('a long path keeps its start and its last folders', () {
      const long = '/private/var/folders/xy/abcdefghijklmnop/T/fuzzmark-it-6u8w5Y';
      final short = middleShort(long, max: 40);
      expect(short.length, lessThanOrEqualTo(40));
      expect(short, startsWith('/private'));
      expect(short, endsWith('/fuzzmark-it-6u8w5Y'));
      expect(short, contains('…'));
      expect(middleShort('/short', max: 40), '/short');
    });
  });

  group('page picture', () {
    Uint8List image(int w, int h, int contentRows) {
      final data = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final i = (y * w + x) * 4;
          final ink = y < contentRows && x == w ~/ 2;
          data[i] = ink ? 20 : 250;
          data[i + 1] = ink ? 20 : 250;
          data[i + 2] = ink ? 20 : 250;
          data[i + 3] = 255;
        }
      }
      return data;
    }

    test('the content ends at the last row unlike the bottom', () {
      expect(lastContentRow(image(10, 100, 30), 10, 100), 29);
      expect(lastContentRow(image(10, 100, 0), 10, 100), 0);
      expect(lastContentRow(image(10, 100, 100), 10, 100), 99);
    });

    test('a short page in a tall window shows down to its content', () {
      expect(shownPageHeight(pageHeight: 1000, fraction: 0.3, elementBottoms: const []), 332);
      expect(shownPageHeight(pageHeight: 1000, fraction: 0.3, elementBottoms: const [600]), 632,
          reason: 'every element stays in view');
      expect(shownPageHeight(pageHeight: 1000, fraction: 0.05, elementBottoms: const []), 240,
          reason: 'never shorter than the minimum');
      expect(shownPageHeight(pageHeight: 1000, fraction: 0.99, elementBottoms: const []), 1000);
      expect(shownPageHeight(pageHeight: 1000, fraction: null, elementBottoms: const []), 1000);
      expect(shownPageHeight(pageHeight: 120, fraction: 0.5, elementBottoms: const []), 120);
    });
  });

  group('Show in Finder', () {
    testWidgets('shows the full path in a tooltip and reveals it', (tester) async {
      final revealed = <String>[];
      await tester.pumpWidget(ProviderScope(
        overrides: [revealProvider.overrideWithValue((p) async => revealed.add(p))],
        child: MaterialApp(
          theme: buildLightTheme(),
          home: const Scaffold(body: RevealPath(path: '/work/site/runs/home', label: 'Run folder')),
        ),
      ));
      expect(find.text('Run folder'), findsOneWidget);
      expect(find.byTooltip('/work/site/runs/home'), findsOneWidget);
      expect(find.text('/work/site/runs/home'), findsNothing);
      await tester.tap(find.text('Run folder'));
      expect(revealed, ['/work/site/runs/home']);
    });
  });

  group('results screen', () {
    testWidgets('names the test, counts captures in words, and hides paths behind Finder',
        (tester) async {
      tester.view.physicalSize = const Size(1400, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final revealed = <String>[];
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiProvider.overrideWithValue(_api()),
          revealProvider.overrideWithValue((p) async => revealed.add(p)),
        ],
        child: MaterialApp(
          theme: buildLightTheme(),
          home: ResultsScreen(
            project: FuzzmarkProject.fromJson(
                {'path': _project, 'name': 'site', 'base_url': 'https://site.test/'}),
            testPath: 'tests/signup.json',
            attachJobId: 'job1',
          ),
        ),
      ));
      for (var i = 0; i < 10 && find.text('1 capture').evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('signup'), findsOneWidget);
      expect(find.text('1 capture'), findsOneWidget);
      expect(find.textContaining('1 captures'), findsNothing);
      expect(find.textContaining('tests/signup.json'), findsNothing);
      expect(find.textContaining('/work/site/runs/signup'), findsNothing);

      await tester.tap(find.byKey(const Key('reveal-test')));
      await tester.tap(find.byKey(const Key('reveal-run')));
      expect(revealed, ['/work/site/tests/signup.json', '/work/site/runs/signup']);
    });
  });

  group('appearance', () {
    testWidgets('the menu sets light or dark and keeps it for the next launch', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(ProviderScope(
        child: Consumer(
          builder: (context, ref, _) => MaterialApp(
            theme: buildLightTheme(),
            darkTheme: buildDarkTheme(),
            themeMode: ref.watch(appearanceProvider),
            home: Scaffold(appBar: AppBar(actions: const [AppearanceMenu()])),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(Theme.of(tester.element(find.byType(AppBar))).brightness, Brightness.light);

      await tester.tap(find.byKey(const Key('appearance')));
      await tester.pumpAndSettle();
      expect(find.text('Match macOS'), findsOneWidget);
      await tester.tap(find.byKey(const Key('appearance-dark')));
      await tester.pumpAndSettle();
      expect(Theme.of(tester.element(find.byType(AppBar))).brightness, Brightness.dark);
      expect((await SharedPreferences.getInstance()).getString(Appearance.key), 'dark');
    });

    testWidgets('a saved choice is read at launch', (tester) async {
      SharedPreferences.setMockInitialValues({Appearance.key: 'light'});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(container.read(appearanceProvider), ThemeMode.system);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      expect(container.read(appearanceProvider), ThemeMode.light);
    });

    testWidgets('an unreadable choice leaves it matching macOS', (tester) async {
      SharedPreferences.setMockInitialValues({Appearance.key: 'sepia'});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(appearanceProvider);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      expect(container.read(appearanceProvider), ThemeMode.system);
    });
  });
}

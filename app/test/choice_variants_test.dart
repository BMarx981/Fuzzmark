import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/findings_panel.dart';
import 'package:fuzzmark_app/screens/test_builder_screen.dart';
import 'package:fuzzmark_app/screens/variant_grid.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/state/run_controller.dart';
import 'package:fuzzmark_app/theme.dart';

const _projectPath = '/work/site/project.json';
const _pageUrl = 'https://site.test/choices';
const _notAnOption = '__not_a_real_option__';

final _projectJson = {
  'path': _projectPath,
  'name': 'site',
  'base_url': 'https://site.test/',
};

Map<String, dynamic> _field(String selector, String kind,
        {String? type, String? name, String? label, List<Map<String, String>> options = const []}) =>
    {
      'selector': selector,
      'kind': kind,
      'type': type,
      'name': name,
      'label': label ?? name,
      'validation': {'required': true},
      'options': options,
    };

final _jobResults = <String, Map<String, dynamic>>{
  'extract': {
    'fields': [
      _field('#topic', 'select', name: 'topic', options: [
        {'value': '', 'label': 'Choose one'},
        {'value': 'praise', 'label': 'Praise'},
        {'value': 'complaint', 'label': 'Complaint'},
      ]),
      _field('#contact-email', 'input', type: 'radio', name: 'contact', label: 'Email'),
      _field('#contact-phone', 'input', type: 'radio', name: 'contact', label: 'Phone'),
      _field('#consent', 'input', type: 'checkbox', name: 'consent'),
    ],
  },
  'suggest': {
    'suggestions': {
      '#topic': [
        {'category': 'empty', 'value': '', 'label': "placeholder option ('Choose one')",
         'expect': 'rejected', 'interact': {'value': ''}},
        {'category': 'format-valid', 'value': 'praise', 'label': "option 'Praise'",
         'expect': 'accepted', 'interact': {'value': 'praise'}},
        {'category': 'format-invalid', 'value': _notAnOption, 'label': 'value not in options',
         'expect': 'rejected', 'interact': {'value': _notAnOption}, 'needs_novalidate': true},
      ],
      '#contact-email': [
        {'category': 'choice', 'value': '#contact-phone', 'label': "option 'Phone' chosen",
         'expect': 'accepted', 'interact': {'select': '#contact-phone'}},
        {'category': 'choice', 'value': 'skip', 'label': 'none chosen',
         'expect': 'rejected', 'interact': {'select': 'skip'}},
      ],
      '#contact-phone': [
        {'category': 'choice', 'value': '#contact-email', 'label': "option 'Email' chosen",
         'expect': 'accepted', 'interact': {'select': '#contact-email'}},
        {'category': 'choice', 'value': 'skip', 'label': 'none chosen',
         'expect': 'rejected', 'interact': {'select': 'skip'}},
      ],
      '#consent': [
        {'category': 'choice', 'value': 'check', 'label': 'checked', 'interact': {'action': 'check'}},
        {'category': 'choice', 'value': 'uncheck', 'label': 'unchecked',
         'expect': 'rejected', 'interact': {'action': 'uncheck'}},
      ],
    },
  },
};

class _Engine {
  Map<String, dynamic>? saved;

  FuzzmarkApi api() => FuzzmarkApi(
        baseUri: Uri.parse('http://engine'),
        client: MockClient.streaming((request, body) async {
          final text = await body.bytesToString();
          final payload = text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
          final path = request.url.path;
          if (path.endsWith('/events')) {
            final kind = path.split('/')[3];
            final event = {'event': 'finished', 'result': _jobResults[kind]};
            return http.StreamedResponse(
                Stream.value(utf8.encode('data: ${jsonEncode(event)}\n\n')), 200,
                headers: {'content-type': 'text/event-stream'});
          }
          final Object reply;
          if (path == '/api/projects/pages') {
            reply = {
              'pages': [
                {
                  'url': _pageUrl,
                  'depth': 0,
                  'title': 'Choices',
                  'ctas': [
                    {'selector': '#send', 'kind': 'button', 'label': 'Send'},
                  ],
                },
              ],
            };
          } else if (path.startsWith('/api/jobs/')) {
            final kind = path.split('/').last;
            reply = {'job_id': kind, 'kind': kind};
          } else if (path == '/api/projects/tests/save') {
            saved = payload['test'] as Map<String, dynamic>;
            reply = {..._projectJson, 'test': 'tests/${saved!['name']}.json'};
          } else {
            reply = {'error': 'no route $path'};
          }
          return http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(reply))), 200);
        }),
      );
}

Future<_Engine> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1600, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final engine = _Engine();
  await tester.pumpWidget(ProviderScope(
    overrides: [apiProvider.overrideWithValue(engine.api())],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => TestBuilderScreen(
                  project: FuzzmarkProject.fromJson(_projectJson),
                  onClose: () => Navigator.of(context).pop(),
                  onProjectUpdated: (_) {},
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
  await tester.pumpAndSettle();
  await tester.tap(find.text('Choices'));
  for (var i = 0; i < 20 && find.text('Send').evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
  return engine;
}

Future<void> _chip(WidgetTester tester, String selector, String label) async {
  await tester.tap(find.byKey(ValueKey('chip-$selector-$label')));
  await tester.pump();
}

/// Takes away the snack bar, which covers the footer.
Future<void> _dropSnack(WidgetTester tester) async {
  ScaffoldMessenger.of(tester.element(find.byType(TestBuilderScreen))).removeCurrentSnackBar();
  await tester.pumpAndSettle();
}

Future<void> _save(WidgetTester tester) async {
  await tester.tap(find.text('Save test'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(FilledButton, 'Save'));
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pumpAndSettle();
}

Future<void> _pickChoice(WidgetTester tester, String variant, String text) async {
  await tester.tap(find.byKey(ValueKey('choice-$variant')));
  await tester.pumpAndSettle();
  await tester.tap(find.text(text).last);
  await tester.pumpAndSettle();
}

List<Map<String, dynamic>> _flow(Map<String, dynamic> test) =>
    (test['flow'] as List).cast<Map<String, dynamic>>();

void main() {
  group('the builder', () {
    testWidgets('choice chips add interact variants and give the control a setting', (tester) async {
      final engine = await _open(tester);
      await _chip(tester, '#consent', 'unchecked');
      await _chip(tester, '#contact-email', 'none chosen');
      await _chip(tester, '#contact-email', "option 'Phone' chosen");
      await _chip(tester, '#topic', "placeholder option ('Choose one')");
      expect(find.text('VARIANTS (4)'), findsOneWidget);
      await tester.tap(find.text('Send'));
      await tester.pump();
      await _save(tester);

      final test = engine.saved!;
      expect(_flow(test).where((s) => s['kind'] == 'interact').toList(), [
        {'kind': 'interact', 'selector': '#topic', 'action': 'select_option', 'value': 'praise'},
        {'kind': 'interact', 'selector': '#contact-email', 'action': 'check'},
        {'kind': 'interact', 'selector': '#consent', 'action': 'check'},
        {'kind': 'interact', 'selector': '#send', 'action': 'click'},
      ]);
      expect(_flow(test).where((s) => s['kind'] == 'fill'), isEmpty);
      expect(test['variants'], [
        {'id': 'consent-unchecked', 'interact': {'#consent': {'action': 'uncheck', 'expect': 'rejected'}}},
        {'id': 'contact-none-chosen', 'interact': {'#contact-email': {'select': 'skip', 'expect': 'rejected'}}},
        {
          'id': 'contact-option-phone-chosen',
          'interact': {'#contact-email': {'select': '#contact-phone', 'expect': 'accepted'}},
        },
        {'id': 'topic-placeholder-option-choose-one', 'interact': {'#topic': {'value': '', 'expect': 'rejected'}}},
      ]);
      expect(test.containsKey('novalidate'), isFalse);
    });

    testWidgets('a radio variant is saved under the radio the control selects', (tester) async {
      final engine = await _open(tester);
      await tester.tap(find.descendant(
          of: find.ancestor(of: find.text('#contact-phone'), matching: find.byType(Column)).first,
          matching: find.text('select')));
      await tester.pump();
      await _chip(tester, '#contact-email', 'none chosen');
      await _chip(tester, '#contact-phone', "option 'Email' chosen");
      await tester.tap(find.text('Send'));
      await _save(tester);

      final variants = (engine.saved!['variants'] as List).cast<Map<String, dynamic>>();
      expect(variants.map((v) => v['interact']), [
        {'#contact-phone': {'select': 'skip', 'expect': 'rejected'}},
        {'#contact-phone': {'select': '#contact-email', 'expect': 'accepted'}},
      ]);
    });

    testWidgets('selecting a radio clears the others in its group', (tester) async {
      final engine = await _open(tester);
      Finder select(String selector) => find.descendant(
          of: find.ancestor(of: find.text(selector), matching: find.byType(Column)).first,
          matching: find.text('select'));
      await tester.tap(select('#contact-email'));
      await tester.pump();
      await tester.tap(select('#contact-phone'));
      await tester.pump();
      await _save(tester);
      expect(_flow(engine.saved!).where((s) => s['kind'] == 'interact').toList(), [
        {'kind': 'interact', 'selector': '#contact-phone', 'action': 'check'},
      ]);
    });

    testWidgets('a chip that does what the control does adds nothing', (tester) async {
      await _open(tester);
      await _chip(tester, '#consent', 'unchecked');
      await _chip(tester, '#consent', 'checked');
      expect(find.text('The control already checks this box, so the variant would change nothing'),
          findsOneWidget);
      expect(find.text('VARIANTS (1)'), findsOneWidget);
      await _dropSnack(tester);
      await _chip(tester, '#contact-email', "option 'Phone' chosen");
      await _chip(tester, '#contact-phone', "option 'Email' chosen");
      expect(find.text('The control already selects this radio'), findsOneWidget);
      expect(find.text('VARIANTS (2)'), findsOneWidget);
    });

    testWidgets('value not in options is off until browser validation is bypassed', (tester) async {
      final engine = await _open(tester);
      const chip = ValueKey('chip-#topic-value not in options');
      expect(tester.widget<ActionChip>(find.byKey(chip)).onPressed, isNull);
      expect(find.byKey(const ValueKey('needs-novalidate-#topic')), findsOneWidget);
      expect(find.textContaining('a browser can only choose an option'), findsOneWidget);

      await tester.tap(find.text('Bypass browser validation'));
      await tester.pump();
      expect(find.byKey(const ValueKey('needs-novalidate-#topic')), findsNothing);
      await tester.tap(find.byKey(chip));
      await tester.pump();
      await tester.tap(find.text('Send'));

      await tester.tap(find.text('Bypass browser validation'));
      await tester.pump();
      await tester.tap(find.text('Save test'));
      await tester.pumpAndSettle();
      expect(find.textContaining('tries a value the list does not offer'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Save'), findsNothing);

      await _dropSnack(tester);
      await tester.tap(find.text('Bypass browser validation'));
      await tester.pump();
      await _save(tester);
      expect(engine.saved!['novalidate'], isTrue);
      expect((engine.saved!['variants'] as List).single, {
        'id': 'topic-value-not-in-options',
        'interact': {'#topic': {'value': _notAnOption, 'expect': 'rejected'}},
      });
    });

    testWidgets('the variants panel changes what a choice variant does', (tester) async {
      final engine = await _open(tester);
      await _chip(tester, '#consent', 'unchecked');
      await _chip(tester, '#contact-email', 'none chosen');
      await _chip(tester, '#topic', "option 'Praise'");
      await _pickChoice(tester, 'consent-unchecked', 'left as the page set it');
      await _pickChoice(tester, 'contact-none-chosen', 'Phone chosen');
      await _pickChoice(tester, 'topic-option-praise', 'Complaint');
      await tester.tap(find.text('Send'));
      await _save(tester);

      expect((engine.saved!['variants'] as List).map((v) => (v as Map)['interact']), [
        {'#consent': {'action': 'skip'}},
        {'#contact-email': {'select': '#contact-phone'}},
        {'#topic': {'value': 'complaint'}},
      ]);
    });

    testWidgets('a choice variant the control contradicts is refused before saving', (tester) async {
      final engine = await _open(tester);
      await _chip(tester, '#contact-email', 'none chosen');
      await _pickChoice(tester, 'contact-none-chosen', 'Email chosen');
      await tester.tap(find.text('Send'));
      await tester.tap(find.text('Save test'));
      await tester.pumpAndSettle();
      expect(find.text('Variant contact-none-chosen chooses the radio the control selects: choose another'),
          findsOneWidget);

      await tester.tap(find.descendant(
          of: find.ancestor(of: find.text('#contact-email'), matching: find.byType(Column)).first,
          matching: find.text('leave')));
      await _dropSnack(tester);
      await tester.tap(find.text('Save test'));
      await tester.pumpAndSettle();
      expect(find.text('Variant contact-none-chosen chooses a radio: select one in its group above, as the control'),
          findsOneWidget);
      expect(engine.saved, isNull);
    });
  });

  group('results', () {
    const interact = {
      '#consent': {'action': 'uncheck', 'expect': 'rejected'},
    };
    final runResult = RunResult.fromJson({
      'run_dir': '/r',
      'result_path': '/r/result.json',
      'result': {
        'test_name': 'Choices',
        'captures': [],
        'variants': [
          {'id': 'default', 'fill': {}, 'status': 'ran'},
          {'id': 'consent-unchecked', 'fill': {}, 'interact': interact, 'status': 'ran'},
          {
            'id': 'contact-phone',
            'fill': {},
            'interact': {'#contact-email': {'select': '#contact-phone', 'expect': 'accepted'}},
            'status': 'ran',
          },
          {
            'id': 'topic-made-up',
            'fill': {},
            'interact': {'#topic': {'value': _notAnOption, 'expect': 'rejected'}},
            'status': 'stopped',
            'step_index': 1,
            'reason': 'option-not-offered',
          },
        ],
      },
    });

    test('parses interact overrides on run rows, grid rows, and chips', () {
      expect(runResult.variants[1].interact['#consent']?.change, 'unchecked');
      final row = VariantGridRow.fromJson({
        'id': 'consent-unchecked', 'field': '#consent', 'change': 'unchecked',
        'interact': interact, 'status': 'ran',
      });
      expect((row.change, row.interact['#consent']?.action), ('unchecked', 'uncheck'));
      final chip = FieldSuggestion.fromJson(
          {'category': 'format-invalid', 'value': 'x', 'label': 'l', 'interact': {'value': 'x'},
           'needs_novalidate': true});
      expect((chip.interact, chip.needsNovalidate), ((key: 'value', value: 'x'), true));
      expect(FieldSuggestion.fromJson({'category': 'i18n', 'value': 'é', 'label': 'l'}).interact, isNull);
      expect(choiceFor('#contact-phone', runResult.variants[2].interact)?.change, '#contact-phone chosen');
    });

    testWidgets('the grid shows what each choice variant did', (tester) async {
      final state = RunState(
        phase: RunPhase.finished,
        variantIds: const ['default', 'consent-unchecked', 'contact-phone', 'topic-made-up'],
        result: runResult,
      );
      await tester.pumpWidget(MaterialApp(
        theme: buildLightTheme(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(children: [
              VariantGrid(rows: gridRowsFromRun(state), live: false),
              FindingsPanel(
                outcomes: const [
                  RunOutcome(stepIndex: 3, selector: '#consent', value: '', expected: 'rejected',
                      outcome: 'accepted', verdict: 'accepted-invalid', variant: 'consent-unchecked'),
                ],
                assertions: const [],
                choices: {for (final v in runResult.variants) v.id: v.interact},
              ),
            ]),
          ),
        ),
      ));
      expect(find.byKey(const ValueKey('change-consent-unchecked')), findsOneWidget);
      expect(find.text('unchecked'), findsNWidgets(2));
      expect(find.text('#contact-phone chosen'), findsOneWidget);
      expect(find.text(_notAnOption), findsOneWidget);
      expect(
          find.text('stopped at step 1: the list does not offer this option; '
              'it runs only with browser validation bypassed'),
          findsOneWidget);
      expect(find.text('(empty)'), findsNothing);
    });
  });
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fuzzmark_app/state/drafts.dart';

const _project = '/work/site/project.json';

Draft _draft(
  String id, {
  DraftKind kind = DraftKind.test,
  String project = _project,
  String page = 'http://site.test/contact',
  String? form,
  Map<String, dynamic> data = const {},
  List<String> secrets = const [],
}) =>
    Draft(
      id: id,
      kind: kind,
      projectPath: project,
      title: id,
      page: page,
      form: form,
      data: data,
      at: DateTime(2026, 12, 29),
      secrets: secrets,
    );

Future<void> _written() => Future<void>.delayed(const Duration(milliseconds: 10));

Future<String?> _onDisk() async =>
    (await SharedPreferences.getInstance()).getString(Drafts.prefsKey);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('drafts outlive the app, the newest first, each project with its own', () async {
    final drafts = Drafts()
      ..keep(_draft('a', data: {'values': {'#email': 'ada@example.com'}}))
      ..keep(_draft('b', kind: DraftKind.journey))
      ..keep(_draft('other', project: '/work/else/project.json'))
      ..keep(_draft('a', data: {'values': {'#email': 'grace@example.com'}}));
    expect(drafts.of(_project).map((d) => d.id), ['a', 'b']);
    await _written();

    final again = Drafts();
    await _written();
    expect(again.of(_project).map((d) => d.id), ['a', 'b']);
    expect(again.of(_project).first.data['values'], {'#email': 'grace@example.com'});
    expect(again.of(_project, DraftKind.journey).map((d) => d.id), ['b']);

    again.drop('a');
    await _written();
    final last = Drafts();
    await _written();
    expect(last.of(_project).map((d) => d.id), ['b']);
  });

  test('a password is kept while the app runs and never written to disk', () async {
    final data = {
      'values': {'#user': 'ada', '#pass': 'hunter2'},
      'from': {
        'values': {'#pass': 'hunter2'},
      },
    };
    final drafts = Drafts()..keep(_draft('a', data: data, secrets: ['#pass']));
    await _written();
    expect((drafts.of(_project).single.data['values'] as Map)['#pass'], 'hunter2');
    final disk = await _onDisk();
    expect(disk, contains('ada'));
    expect(disk, isNot(contains('hunter2')));
  });

  test('a page\'s draft is found by its form, or any form, or whatever is there', () {
    final drafts = Drafts()
      ..keep(_draft('search', form: '#search'))
      ..keep(_draft('contact', form: '#contact'))
      ..keep(_draft('plain'));
    String? on({String? form, bool anyForm = false}) =>
        drafts.testOn(_project, 'http://site.test/contact', form: form, anyForm: anyForm)?.id;
    expect(on(), 'plain');
    expect(on(anyForm: true), 'contact');
    expect(on(form: '#search', anyForm: true), 'search');
    expect(on(form: '#gone', anyForm: true), isNull);
    expect(drafts.testOn(_project, 'http://site.test/'), isNull);
  });

  test('what cannot be read is left out', () async {
    SharedPreferences.setMockInitialValues({
      Drafts.prefsKey: jsonEncode([
        {'id': 'x'},
        'nonsense',
        _draft('good').toJson(),
      ]),
    });
    final drafts = Drafts();
    await _written();
    expect(drafts.of(_project).map((d) => d.id), ['good']);

    SharedPreferences.setMockInitialValues({Drafts.prefsKey: '{broken'});
    final none = Drafts();
    await _written();
    expect(none.of(_project), isEmpty);
  });
}

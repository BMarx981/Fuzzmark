import 'package:flutter_test/flutter_test.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/state/journey.dart';

Journey _journey() {
  final j = Journey(name: 'blog-to-post');
  final start = j.newAction();
  j.add({'kind': 'visit', 'url': 'http://site.test/'}, start);
  j.addCapture('home', start);
  final click = j.newAction();
  j.add({'kind': 'interact', 'selector': '#blog', 'action': 'click'}, click, target: 'Blog');
  j.addCapture('blog', click);
  return j;
}

void main() {
  test('an idea becomes a journey with a capture after each step', () {
    final idea = JourneyIdea.fromJson({
      'kind': 'list',
      'title': 'Home › Blog › Post A',
      'name': 'blog-journey',
      'page': 'http://site.test/blog',
      'steps': [
        {'step': {'kind': 'visit', 'url': 'http://site.test/'}, 'target': null, 'url': 'http://site.test/'},
        {
          'step': {'kind': 'interact', 'selector': '#blog', 'action': 'click'},
          'target': 'Blog',
          'url': 'http://site.test/blog',
        },
        {
          'step': {'kind': 'interact', 'selector': '.post-a a', 'action': 'click'},
          'target': 'Post A',
          'url': 'http://site.test/blog/post-a',
          'list': {'selector': 'ul > li > a >> nth=0', 'index': 1, 'count': 4},
          'item_selector': '.post-a a',
        },
      ],
    });
    expect(idea.testsForm, isFalse);
    final j = Journey.fromIdea(idea);
    expect(j.name, 'blog-journey');
    expect(j.flow(), [
      {'kind': 'visit', 'url': 'http://site.test/'},
      {'kind': 'capture', 'name': 'blog-journey-1-home'},
      {'kind': 'interact', 'selector': '#blog', 'action': 'click'},
      {'kind': 'capture', 'name': 'blog-journey-2-blog'},
      {'kind': 'interact', 'selector': '.post-a a', 'action': 'click'},
      {'kind': 'capture', 'name': 'blog-journey-3-post-a'},
    ]);
    final item = j.steps[4];
    expect(item.target, 'Post A');
    expect(item.list!.index, 1);
    expect(item.itemSelector, '.post-a a');
    expect(item.followsPosition, isFalse);
    expect(describeStep(item), 'Click "Post A"');
    expect(j.undo().map((s) => s.kind), ['interact', 'capture']);
    expect(JourneyIdea.fromJson({...{
      'kind': 'form', 'title': 't', 'name': 'n', 'page': 'p', 'steps': const [],
    }, 'then': 'test-form'}).testsForm, isTrue);
  });

  test('a form\'s variants go with the action that added them', () {
    final j = _journey();
    final form = j.newAction();
    j.add({'kind': 'fill', 'selector': '#name', 'value': 'Ada'}, form);
    j.addCapture('blog', form);
    expect(
      j.addVariants(form, [
        {'id': 'name-blank', 'fill': {'#name': {'value': '', 'expect': 'rejected'}}},
        {'id': 'Name-Blank', 'fill': {'#name': {'value': ' ', 'expect': 'rejected'}}},
        {'id': 'default', 'fill': {'#name': {'value': 'x', 'expect': 'accepted'}}},
      ]),
      0,
    );
    expect([for (final v in j.toTest()['variants'] as List) v['id']], ['name-blank', 'Name-Blank-2', 'default-2']);
    expect(j.variantCount, 3);
    j.undo();
    expect(j.variantCount, 0);
    expect(j.toTest().containsKey('variants'), isFalse);
  });

  test('a journey holds at most 100 variants', () {
    final j = _journey();
    final a = j.newAction();
    final many = [
      for (var i = 0; i < 70; i++) {'id': 'v$i', 'fill': {'#x': {'value': '$i'}}},
    ];
    expect(j.addVariants(a, many), 0);
    expect(j.addVariants(j.newAction(), many), 40);
    expect(j.variantCount, Journey.maxVariants);
  });

  test('a page slug is the last part of the path, or home', () {
    expect(pageSlug('http://site.test/'), 'home');
    expect(pageSlug('http://site.test'), 'home');
    expect(pageSlug('http://site.test/blog/Post_A/'), 'post-a');
    expect(pageSlug('http://site.test/node/1?x=2#c'), '1');
    expect(pageSlug('file:///work/site/index.html'), 'index-html');
    expect(defaultJourneyName('http://site.test/blog'), 'blog-journey');
  });

  test('a new page ignores the part after #', () {
    expect(isNewPage(null, 'http://a/'), isTrue);
    expect(isNewPage('http://a/x', 'http://a/x#top'), isFalse);
    expect(isNewPage('http://a/x', 'http://a/y'), isTrue);
  });

  test('ordinals', () {
    expect([1, 2, 3, 4, 11, 12, 13, 21, 22, 101, 111].map(ordinal).toList(),
        ['1st', '2nd', '3rd', '4th', '11th', '12th', '13th', '21st', '22nd', '101st', '111th']);
  });

  test('captures are named after the journey, their place, and their page', () {
    final j = _journey();
    expect(j.flow(), [
      {'kind': 'visit', 'url': 'http://site.test/'},
      {'kind': 'capture', 'name': 'blog-to-post-1-home'},
      {'kind': 'interact', 'selector': '#blog', 'action': 'click'},
      {'kind': 'capture', 'name': 'blog-to-post-2-blog'},
    ]);
    j.name = 'Blog tour';
    expect(j.captureName(j.steps[3]), 'Blog-tour-2-blog');
    j.steps.removeAt(1);
    expect(j.captureName(j.steps[2]), 'Blog-tour-1-blog');
  });

  test('undo takes the last action whole, and never the start', () {
    final j = _journey();
    final removed = j.undo();
    expect(removed.map((s) => s.kind), ['interact', 'capture']);
    expect(j.steps.map((s) => s.kind), ['visit', 'capture']);
    expect(j.undo().map((s) => s.kind), ['capture']);
    expect(j.steps.map((s) => s.kind), ['visit']);
    expect(j.undo(), isEmpty);
    expect(j.steps, hasLength(1));
  });

  test('a replay marks the failed step and the ones after it', () {
    final j = _journey();
    j.applyReplay(const [
      WalkReplayedStep(step: {}, status: 'ok'),
      WalkReplayedStep(step: {}, status: 'skipped'),
      WalkReplayedStep(step: {}, status: 'failed', error: 'step 2 could not run: no #blog'),
      WalkReplayedStep(step: {}, status: 'not-run'),
    ]);
    expect(j.steps.map((s) => s.status), [
      JourneyStepStatus.ok,
      JourneyStepStatus.ok,
      JourneyStepStatus.failed,
      JourneyStepStatus.notRun,
    ]);
    expect(j.failedAt, 2);
    expect(j.steps[2].error, 'This step could not run: no #blog');
    expect(j.saveProblem(), contains('no longer works'));
    j.applyReplay(const []);
    expect(j.failedAt, isNull);
  });

  test('a journey needs a name and a capture or a check to save', () {
    final j = _journey();
    expect(j.saveProblem(), isNull);
    j.name = '  ';
    expect(j.saveProblem(), contains('Name the journey'));
    j.name = 'x';
    j.steps.removeWhere((s) => s.isCapture);
    expect(j.saveProblem(), contains('capture or a check'));
    j.add({'kind': 'expect', 'check': 'text_visible', 'text': 'Blog'}, j.newAction());
    expect(j.saveProblem(), isNull);
    expect(j.toTest()['name'], 'x');
  });

  test('a walk error loses the engine\'s step number', () {
    expect(walkStepError('step 4 could not run: Timeout 10000ms exceeded.'),
        'This step could not run: Timeout 10000ms exceeded.');
    expect(walkStepError("step 2 leads off the project's site, to http://x/"),
        "This step leads off the project's site, to http://x/");
    expect(walkStepError('step 3: #pass is a password field'), '#pass is a password field');
    expect(walkStepError('step 1: the value carries the {fzm} placeholder'),
        'The value carries the {fzm} placeholder');
    expect(walkStepError('no open walk w1'), 'no open walk w1');
  });

  test('a journey reads as its pages, and a step added to one goes before the step that leaves', () {
    const site = 'http://site.test';
    final j = Journey(name: 'j');
    j.add({'kind': 'visit', 'url': '$site/'}, 1).opened = '$site/';
    j.addCapture('home', 1);
    final click = j.add({'kind': 'interact', 'selector': '#menu', 'action': 'click'}, 2, target: 'Menu')
      ..opened = '$site/menu';
    j.addCapture('menu', 2);
    final visit = j.add({'kind': 'visit', 'url': '$site/contact'}, 3)..opened = '$site/contact';
    var pages = j.pages;
    expect(pages.map((p) => p.url), ['$site/', '$site/menu', '$site/contact']);
    expect(pages[0].leaving, same(click));
    expect(pages[1].leaving, isNull, reason: 'a visit belongs to the page it opens');
    expect(pages[1].steps.map((s) => s.kind), ['capture']);
    expect(j.endOf(pages[0]), j.steps.indexOf(click));
    expect(j.endOf(pages[1]), j.steps.indexOf(visit));
    expect(j.endOf(pages[2]), j.steps.length);

    final wait = j.add({'kind': 'wait', 'seconds': 1}, 4, at: j.endOf(pages[0]));
    expect(j.steps.indexOf(wait), 2);
    expect(j.undo(), [wait], reason: 'undo takes the last thing done, wherever it is');

    WalkReplayedStep ran(String? url) =>
        WalkReplayedStep(step: const {}, status: url == null ? 'skipped' : 'ok', url: url);
    j.applyReplay([ran('$site/'), ran(null), ran('$site/#menu'), ran(null), ran('$site/contact')]);
    pages = j.pages;
    expect(pages, hasLength(2), reason: 'the click stays on its page now');
    expect(click.opened, isNull);
  });

  test('a page the journey stops before has not run', () {
    final j = Journey(name: 'j');
    j.add({'kind': 'visit', 'url': 'http://site.test/'}, 1);
    j.add({'kind': 'interact', 'selector': '#a', 'action': 'click'}, 2)
      ..opened = 'http://site.test/a'
      ..status = JourneyStepStatus.failed;
    expect(j.pages.map((p) => p.status), [JourneyStepStatus.failed, JourneyStepStatus.notRun]);
  });

  test('a visit reads as the start only when it is the first step', () {
    final j = Journey(name: 'j');
    final s = j.add({'kind': 'visit', 'url': 'http://site.test/contact?topic=1'}, 1);
    expect(describeStep(s, start: true), 'Start at /contact');
    expect(describeStep(s), 'Go to /contact?topic=1');
    s.step = {'kind': 'visit', 'url': 'http://site.test'};
    expect(describeStep(s), 'Go to /');
  });

  test('a click on a list position reads as the nth item', () {
    const list = ListPosition(selector: 'ul > li >> nth=0', index: 1, count: 6);
    final j = Journey(name: 'j');
    final s = j.add({'kind': 'interact', 'selector': list.selector, 'action': 'click'}, 1,
        target: 'Alpha', list: list, itemSelector: '.post-1 a');
    expect(describeStep(s), 'Click the 1st item of the list');
    s.step = {...s.step, 'selector': '.post-1 a'};
    expect(describeStep(s), 'Click "Alpha"');
  });
}

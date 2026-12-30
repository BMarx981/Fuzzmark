import 'dart:convert';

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
    expect(j.undo(), isTrue);
    expect(j.steps, hasLength(4), reason: 'the last click and its capture are gone');
    expect(JourneyIdea.fromJson({...{
      'kind': 'form', 'title': 't', 'name': 'n', 'page': 'p', 'steps': const [],
    }, 'then': 'test-form'}).testsForm, isTrue);
  });

  group('a saved journey', () {
    Map<String, dynamic> saved() => {
          'name': 'Blog tour',
          'flow': [
            {'kind': 'visit', 'url': 'http://site.test/'},
            {'kind': 'capture', 'name': 'Blog-tour-1-home', 'mask_selectors': ['.time']},
            {'kind': 'interact', 'selector': '#blog', 'action': 'click'},
            {'kind': 'capture', 'name': 'Blog-tour-4-blog'},
            {'kind': 'fill', 'selector': '#name', 'value': 'Ada', 'unique': true},
            {'kind': 'fill', 'selector': '#mail', 'value': 'a@b.co'},
            {'kind': 'interact', 'selector': '#send', 'action': 'click'},
            {'kind': 'expect', 'check': 'url', 'value': '/thanks', 'timeout_s': 9.0},
            {'kind': 'capture', 'name': 'by-hand'},
          ],
          'viewports': [
            {'name': 'phone', 'width': 390, 'height': 844},
          ],
          'novalidate': true,
          'variants': [
            {'id': 'mail-bad', 'fill': {'#mail': {'value': 'no', 'expect': 'rejected'}}},
            {'id': 'name-blank', 'fill': {'#name': {'value': '', 'expect': 'rejected'}}},
          ],
        };
    List<Object?> captures(Journey j) =>
        [for (final s in j.flow()) if (s['kind'] == 'capture') s['name']];

    test('comes out as it was, from its file and from a draft', () {
      final j = Journey.fromTest(saved());
      expect(j.toTest(), saved());
      expect(j.undoes, isNull);
      final again = Journey.fromDraft(jsonDecode(jsonEncode(j.toDraft())) as Map<String, dynamic>);
      expect(again.toTest(), saved());
    });

    test('keeps its captures\' names, and new ones count on from them', () {
      final j = Journey.fromTest(saved());
      final action = j.newAction();
      j.add({'kind': 'visit', 'url': 'http://site.test/about'}, action).opened = 'http://site.test/about';
      j.addCapture('about', action);
      expect(captures(j).take(3), ['Blog-tour-1-home', 'Blog-tour-4-blog', 'by-hand']);
      final added = captures(j).last;
      expect(added, isNot(anyOf('Blog-tour-1-about', 'Blog-tour-4-about')));
      expect(added, matches(r'^Blog-tour-\d+-about$'));
      j.steps.removeAt(1);
      expect(captures(j).first, 'Blog-tour-4-blog');
      j.name = 'Another';
      expect(captures(j).first, 'Blog-tour-4-blog');
    });

    test('loses only the variants that need a step that is removed', () {
      List<Object?> ids(Journey j) => [for (final v in j.toTest()['variants'] as List? ?? const []) v['id']];
      final j = Journey.fromTest(saved());
      JourneyStep on(String selector) => j.steps.firstWhere((s) => s.step['selector'] == selector);
      expect([on('#blog'), on('#name'), on('#mail'), on('#send')].map(j.variantsWith), [0, 1, 1, 2]);
      j.record();
      j.removeAction(on('#name').action);
      expect(ids(j), ['mail-bad']);
      j.record();
      j.removeAction(on('#send').action);
      expect(ids(j), isEmpty, reason: 'nothing submits the form any more');
      expect(j.toTest().containsKey('variants'), isFalse);
      j.undo();
      j.undo();
      expect(j.toTest(), saved());
    });

    test('starting over puts it back, and undo brings the changes back', () {
      final j = Journey.fromTest(saved());
      j.record();
      j.steps[4].step['value'] = 'Grace';
      final changed = j.toTest();
      j.resetTo(Journey.fromTest(saved()));
      expect(j.toTest(), saved());
      expect(j.undo(), isTrue);
      expect(j.toTest(), changed);
    });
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
    expect(j.undoes, 'added: Click "Blog"');
    expect(j.undo(), isTrue);
    expect(j.steps.map((s) => s.kind), ['visit', 'capture']);
    expect(j.undoes, isNull);
    expect(j.undo(), isFalse);
    expect(j.steps, hasLength(2));
    expect(j.redoes, 'added: Click "Blog"');
    expect(j.redo(), isTrue);
    expect(j.steps.map((s) => s.kind), ['visit', 'capture', 'interact', 'capture']);
    expect(j.redo(), isFalse);
  });

  test('undo takes back an edit and a removal, with the variants that went', () {
    final j = _journey();
    final form = j.newAction();
    final name = j.add({'kind': 'fill', 'selector': '#name', 'value': 'Ada'}, form);
    j.add({'kind': 'interact', 'selector': '#send', 'action': 'click'}, form);
    j.addCapture('blog', form);
    j.addVariants(form, [
      {'id': 'name-blank', 'fill': {'#name': {'value': ''}}},
    ]);
    expect(j.addedWith(name), hasLength(3));

    j.record();
    name.step = {...name.step, 'value': 'Grace'};
    expect(j.undoes, 'edited');
    j.record();
    j.removeAction(form);
    expect(j.undoes, 'removed: 2 steps');
    expect(j.variantCount, 0);

    j.undo();
    expect(j.variantCount, 1);
    expect(j.steps, hasLength(7));
    expect(name.step['value'], 'Grace');
    j.undo();
    expect(name.step['value'], 'Ada', reason: 'the edit, and not the form added before it');
    expect(j.steps, hasLength(7));
    j.redo();
    expect(name.step['value'], 'Grace');

    j.record();
    j.steps.removeLast();
    expect(j.redo(), isFalse, reason: 'a new change leaves nothing to redo');
  });

  test('a change that was tried and failed leaves nothing to undo', () {
    final j = _journey();
    final before = j.undoes;
    j.add({'kind': 'wait', 'seconds': 1}, j.newAction());
    j.revert();
    expect(j.steps, hasLength(4));
    expect(j.undoes, before);
  });

  test('a draft opens as the journey it was', () {
    final j = _three();
    j.moveGroup(2, 1);
    final form = j.newAction();
    j.add({'kind': 'interact', 'selector': 'li >> nth=0', 'action': 'click'}, form,
        target: 'Post A',
        list: const ListPosition(selector: 'li >> nth=0', index: 1, count: 3),
        itemSelector: '.a');
    j.addVariants(form, [
      {'id': 'name-blank', 'fill': {'#name': {'value': ''}}},
    ]);
    final saved = jsonDecode(jsonEncode(j.toDraft())) as Map<String, dynamic>;
    final again = Journey.fromDraft(saved);
    expect(again.toTest(), j.toTest());
    expect(_paths(again), _paths(j));
    expect(again.steps.last.followsPosition, isTrue);
    expect(again.steps.last.itemSelector, '.a');
    again.removeAction(again.steps.last.action);
    expect(again.variantCount, 0, reason: 'variants still belong to the steps they came with');
    expect(again.newAction(), greaterThan(form));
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

    final action = j.newAction();
    final wait = j.add({'kind': 'wait', 'seconds': 1}, action, at: j.endOf(pages[0]));
    expect(j.steps.indexOf(wait), 2);
    expect(j.undo(), isTrue);
    expect(j.steps, isNot(contains(wait)), reason: 'undo takes the last thing done, wherever it is');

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

  test('the start and each Go to begin a group with the pages clicked from them', () {
    final j = _three();
    expect(_paths(j), ['/', '/blog', '/contact', '/about', '/shop']);
    final groups = j.groups;
    expect([for (final g in groups) [for (final p in g.pages) Uri.parse(p.url).path]], [
      ['/', '/blog'],
      ['/contact', '/about'],
      ['/shop'],
    ]);
    expect([for (final g in groups) (g.from, g.to)], [(0, 6), (6, 10), (10, 12)]);
    expect(groups.first.isStart, isTrue);
    final pages = j.pages;
    expect(whyPageStays(pages[0], 1), 'The journey starts here, so this page stays first.');
    expect(whyPageStays(pages[1], 2),
        'Reached from page 1 by clicking "#blog", so it stays right after that page.');
    expect(whyPageStays(pages[2], 3), isNull);
    expect(whyPageStays(pages[3], 4), startsWith('Reached from page 3 by'));
  });

  test('a group moves whole to another place after the start; the start stays first', () {
    final j = _three();
    final names = _names(j);
    expect(names, ['tour-1-home', 'tour-2-blog', 'tour-3-contact', 'tour-4-about', 'tour-5-shop']);
    expect(j.moveGroup(0, 1), isFalse, reason: 'the start stays first');
    expect(j.moveGroup(1, 0), isFalse, reason: 'nothing goes before the start');
    expect(j.moveGroup(2, 3), isFalse);
    expect(j.moveGroup(1, 1), isFalse);
    expect(j.moveGroup(2, 1), isTrue);
    expect(_paths(j), ['/', '/blog', '/shop', '/contact', '/about']);
    expect(_names(j), ['tour-1-home', 'tour-2-blog', 'tour-5-shop', 'tour-3-contact', 'tour-4-about'],
        reason: 'a capture keeps its name, so its baseline stays');
    j.name = 'trip';
    expect(_names(j).first, 'trip-1-home', reason: 'renaming still renames them');
  });

  test('a capture added after a move counts on from the highest kept', () {
    final j = _three()..moveGroup(2, 1);
    j.addCapture('about', j.newAction());
    expect(_names(j).last, 'tour-6-about');
    j.addCapture('home', j.newAction(), at: 1);
    expect(_names(j).take(2), ['tour-6-home', 'tour-1-home'],
        reason: 'the new ones count among themselves');
    expect(_names(j).last, 'tour-7-about');
    expect(_names(j).toSet(), hasLength(7));
  });

  test('a page\'s steps move among themselves, before the step that leaves', () {
    final j = _three();
    final home = j.pages.first;
    expect(home.movable.map((s) => s.kind), ['capture', 'scroll', 'expect']);
    expect(home.leaving!.step['selector'], '#blog');
    expect(j.whyStepStays(j.steps.first), 'The journey starts here.');
    expect(j.whyStepStays(home.leaving!), 'This step goes on to the next page, so it stays last on its page.');
    expect(j.whyStepStays(j.groups[1].pages.first.arrival), startsWith('Go to opens its page'));
    expect(j.whyStepStays(home.movable[1]), isNull);

    final scroll = home.movable[1];
    expect(j.moveStep(scroll, 3), isFalse, reason: 'not past the step that leaves');
    expect(j.moveStep(home.leaving!, 0), isFalse);
    expect(j.moveStep(scroll, 0), isTrue);
    expect(j.steps.take(5).map((s) => s.kind), ['visit', 'scroll', 'capture', 'expect', 'interact']);
    expect(j.moveStep(scroll, 2), isTrue);
    expect(j.steps.take(5).map((s) => s.kind), ['visit', 'capture', 'expect', 'scroll', 'interact']);

    final shop = j.pages.last;
    expect(shop.leaving, isNull);
    final more = j.add({'kind': 'wait', 'seconds': 1}, j.newAction());
    expect(j.moveStep(more, 0), isTrue, reason: 'on the last page every step can move');
    expect(j.steps.sublist(10).map((s) => s.kind), ['visit', 'wait', 'capture']);
  });

  test('undo puts the order back, and takes back actions and moves in the order they were done', () {
    final j = _three();
    final order = List.of(j.steps);
    j.moveGroup(2, 1);
    final moved = List.of(j.steps);
    final added = j.newAction();
    j.add({'kind': 'wait', 'seconds': 1}, added);
    j.moveStep(j.pages.first.movable[1], 0);

    expect(j.undoes, 'moved');
    expect(j.undo(), isTrue);
    expect(j.steps.take(10), moved.take(10), reason: 'the step move first');
    expect(j.undoes, 'added: Wait 1 s');
    expect(j.undo(), isTrue, reason: 'then the step added after the group move');
    expect(j.steps, moved);
    j.undo();
    expect(j.steps, order, reason: 'then the group move');
    expect(_names(j), ['tour-1-home', 'tour-2-blog', 'tour-3-contact', 'tour-4-about', 'tour-5-shop']);
    expect(j.steps.where((s) => s.isCapture).every((s) => s.number == null), isTrue,
        reason: 'the numbers are counted again, as before any move');
    expect(j.undo(), isTrue);
    expect(_paths(j), isNot(contains('/shop')), reason: 'then the last action');
  });

  test('a page removed after a move comes back first, then the move is taken back', () {
    final j = _three();
    j.moveGroup(2, 1);
    final about = j.groups[2].pages.last;
    j.record();
    j.removeAction(about.arrival.action);
    j.undo();
    expect(_paths(j), ['/', '/blog', '/shop', '/contact', '/about']);
    j.undo();
    expect(_paths(j), ['/', '/blog', '/contact', '/about', '/shop']);
  });
}

/// Start at home, click to the blog, go to /contact and click on to /about,
/// then go to /shop: three groups, each page with its capture.
Journey _three() {
  final j = Journey(name: 'tour');
  JourneyStep go(String path, int action) =>
      j.add({'kind': 'visit', 'url': 'http://site.test$path'}, action)..opened = 'http://site.test$path';
  JourneyStep click(String selector, String path, int action) =>
      j.add({'kind': 'interact', 'selector': selector, 'action': 'click'}, action, target: selector)
        ..opened = 'http://site.test$path';
  var a = j.newAction();
  go('/', a);
  j.addCapture('home', a);
  a = j.newAction();
  j.add({'kind': 'scroll', 'to': 'bottom'}, a);
  a = j.newAction();
  j.add({'kind': 'expect', 'check': 'text_visible', 'text': 'Hi'}, a);
  a = j.newAction();
  click('#blog', '/blog', a);
  j.addCapture('blog', a);
  a = j.newAction();
  go('/contact', a);
  j.addCapture('contact', a);
  a = j.newAction();
  click('#about', '/about', a);
  j.addCapture('about', a);
  a = j.newAction();
  go('/shop', a);
  j.addCapture('shop', a);
  return j;
}

List<String> _paths(Journey j) => [for (final p in j.pages) Uri.parse(p.url).path];

List<String> _names(Journey j) => [
      for (final s in j.flow())
        if (s['kind'] == 'capture') s['name'] as String,
    ];

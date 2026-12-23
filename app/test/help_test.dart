import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fuzzmark_app/help/guide_markdown.dart';
import 'package:fuzzmark_app/help/help.dart';
import 'package:fuzzmark_app/help/help_panel.dart';
import 'package:fuzzmark_app/state/providers.dart';
import 'package:fuzzmark_app/theme.dart';

final _guideFile = File('../docs/user-guide.md');

Widget _app(Widget screen, {List<Override> overrides = const []}) => ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: buildLightTheme(),
        builder: (context, child) => HelpLayout(child: child!),
        home: screen,
      ),
    );

class _Screen extends StatelessWidget {
  const _Screen(this.topic);
  final HelpTopic topic;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Screen'), actions: [HelpButton(topic)]),
        body: const Text('body'),
      );
}

void main() {
  final source = _guideFile.readAsStringSync();
  final guide = parseGuide(source);

  group('the user guide', () {
    test('uses only the Markdown the Help panel draws', () {
      expect(guide.problems, isEmpty);
    });

    test('has a section for every screen Help opens from', () {
      for (final topic in HelpTopic.values) {
        expect(guide.slugs, contains(topic.slug), reason: topic.heading);
      }
    });

    test('names only images that are in docs/images/guide, which the app bundles', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('- ../docs/user-guide.md'));
      expect(pubspec, contains('- ../docs/images/guide/'));
      expect(guide.images, isNotEmpty);
      for (final image in guide.images) {
        expect(image.src, startsWith('images/guide/'), reason: image.src);
        expect(File('../docs/${image.src}').existsSync(), isTrue, reason: image.src);
        expect(image.alt, isNotEmpty, reason: '${image.src} needs alt text');
      }
    });

    test('every picture in docs/images/guide is used', () {
      final used = {for (final i in guide.images) i.src.split('/').last};
      final files = Directory('../docs/images/guide')
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .where((n) => n.endsWith('.png'));
      for (final f in files) {
        expect(used, contains(f), reason: '$f is not in the guide');
      }
    });
  });

  group('parseGuide', () {
    test('headings get GitHub anchors, numbered when repeated', () {
      final g = parseGuide('# A guide\n\n## The report\n\n### Tips\n\n## Other\n\n### Tips\n');
      expect(g.headings.map((h) => h.slug),
          ['a-guide', 'the-report', 'tips', 'other', 'tips-1']);
    });

    test('inline code, strong, emphasis, and links', () {
      final runs = parseInline('Press **Start**, then `fuzzmark scan` and *wait*: see [Help](#help).');
      expect(runs.where((r) => r.strong).single.text, 'Start');
      expect(runs.where((r) => r.code).single.text, 'fuzzmark scan');
      expect(runs.where((r) => r.em).single.text, 'wait');
      expect(runs.where((r) => r.href == '#help').single.text, 'Help');
    });

    test('lists, quotes, code, and images', () {
      final g = parseGuide('- one\n  more\n- two\n\n1. first\n2. second\n\n'
          '> **Tip:** a tip\n\n```\nfuzzmark check\n```\n\n![Alt](images/guide/x.png)\n');
      final lists = g.blocks.whereType<GuideList>().toList();
      expect(lists[0].items.map((i) => i.map((r) => r.text).join()), ['one more', 'two']);
      expect(lists[1].ordered, isTrue);
      expect(g.blocks.whereType<GuideQuote>(), hasLength(1));
      expect(g.blocks.whereType<GuideCode>().single.text, 'fuzzmark check');
      expect(g.images.single.src, 'images/guide/x.png');
      expect(g.problems, isEmpty);
    });

    test('reports what the panel would not draw', () {
      final g = parseGuide('# T\n\n| a | b |\n\n<div>x</div>\n\n---\n\n- one\n  - nested\n\n'
          'Text ![inline](x.png) here and [a page](other.md) and [gone](#nowhere).\n');
      expect(g.problems.join('\n'), allOf(
        contains('tables'),
        contains('HTML'),
        contains('horizontal rules'),
        contains('one level deep'),
        contains('own'),
        contains('other.md'),
        contains('#nowhere'),
      ));
    });
  });

  group('Help', () {
    testWidgets('the Help button opens the panel at its screen\'s section and closes it', (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_app(const _Screen(HelpTopic.results),
          overrides: [guideSourceProvider.overrideWith((ref) async => source)]));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('help-panel')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('help-button')));
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('help-panel'));
      expect(panel, findsOneWidget);
      final heading = find.descendant(
          of: panel, matching: find.text(HelpTopic.results.heading, findRichText: true));
      expect(tester.getRect(heading).top - tester.getRect(panel).top, inInclusiveRange(40, 140));
      expect(tester.getSize(find.text('body')).width, greaterThan(0));
      expect(tester.getRect(find.byType(Scaffold)).width, 1400 - helpPanelWidth);

      await tester.tap(find.byKey(const ValueKey('help-button')));
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(tester.getRect(find.byType(Scaffold)).width, 1400);
    });

    testWidgets('a link to a heading moves within the guide, and a web link opens the browser', (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final opened = <Uri>[];
      final filler = '# Guide\n\n## Projects\n\nSee [the end](#the-end) or [the site](https://example.com/).\n\n'
          '## Filler\n\n${List.filled(80, 'Line of filler text.\n\n').join()}'
          '## The end\n\n${List.filled(80, 'More filler.\n\n').join()}';
      await tester.pumpWidget(_app(const _Screen(HelpTopic.projects), overrides: [
        guideSourceProvider.overrideWith((ref) async => filler),
        openUrlProvider.overrideWithValue((uri) async {
          opened.add(uri);
          return true;
        }),
      ]));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('help-button')));
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('help-panel'));
      final end = find.descendant(of: panel, matching: find.text('The end', findRichText: true));
      expect(tester.getRect(end).top, greaterThan(900));

      await tester.tapOnText(find.textRange.ofSubstring('the end'));
      await tester.pumpAndSettle();
      expect(tester.getRect(end).top - tester.getRect(panel).top, inInclusiveRange(40, 140));

      await tester.tap(find.byKey(const ValueKey('help-contents')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Projects').last);
      await tester.pumpAndSettle();
      await tester.tapOnText(find.textRange.ofSubstring('the site'));
      await tester.pumpAndSettle();
      expect(opened, [Uri.parse('https://example.com/')]);
    });
  });
}

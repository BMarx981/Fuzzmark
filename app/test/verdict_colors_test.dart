import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fuzzmark_app/screens/findings_panel.dart';
import 'package:fuzzmark_app/theme.dart';
import 'package:fuzzmark_app/theme/fuzzmark_tokens.dart';
import 'package:fuzzmark_app/theme/fuzzmark_verdicts.dart';

import 'theme_test.dart' show contrast;

/// The least two hues may differ by and still read as different colors.
const minHueGap = 25.0;

HSVColor hsv(Color c) => HSVColor.fromColor(c);

/// Grays have no hue worth comparing. Chroma (the spread between the
/// strongest and weakest channel) tells a slate gray from a color, where
/// HSV saturation calls dark slate grays blue.
bool isGray(Color c) {
  final channels = [c.r, c.g, c.b];
  return channels.reduce(math.max) - channels.reduce(math.min) < 0.15;
}

double hueGap(Color a, Color b) {
  final d = (hsv(a).hue - hsv(b).hue).abs();
  return math.min(d, 360 - d);
}

void main() {
  for (final (mode, brightness) in [('light', Brightness.light), ('dark', Brightness.dark)]) {
    final verdicts = FuzzVerdicts.forBrightness(brightness);
    final categories = FuzzCategories.forBrightness(brightness);
    final colors = brightness == Brightness.dark ? FuzzColors.dark : FuzzColors.light;
    final surface = colors.surface2;

    group('$mode verdicts', () {
      test('no two visual verdicts share a hue, and only no-baseline is gray', () {
        final chromatic = [for (final v in visualVerdicts) if (v != 'no-baseline') v];
        for (final v in chromatic) {
          expect(isGray(verdicts.visual(v).fg), isFalse, reason: v);
        }
        expect(isGray(verdicts.visual('no-baseline').fg), isTrue);
        for (var i = 0; i < chromatic.length; i++) {
          for (var j = i + 1; j < chromatic.length; j++) {
            final a = chromatic[i], b = chromatic[j];
            expect(hueGap(verdicts.visual(a).fg, verdicts.visual(b).fg),
                greaterThanOrEqualTo(minHueGap),
                reason: '$a and $b');
          }
        }
      });

      test('every verdict has its own icon and readable text', () {
        final icons = {for (final v in visualVerdicts) verdicts.visual(v).icon};
        expect(icons, hasLength(visualVerdicts.length));
        for (final v in visualVerdicts) {
          final s = verdicts.visual(v);
          expect(contrast(s.fg, s.bg), greaterThanOrEqualTo(4.5), reason: v);
        }
      });

      test('only a bug is red: a layout change is orange, apart from it and the amber', () {
        final bug = verdicts.outcome('accepted-invalid').fg;
        for (final v in visualVerdicts) {
          if (v == 'no-baseline') continue;
          expect(hueGap(verdicts.visual(v).fg, bug), greaterThanOrEqualTo(minHueGap), reason: v);
        }
        expect(hsv(verdicts.visual('layout-break').fg).hue, inInclusiveRange(15, 30));
        expect(contrast(bug, verdicts.outcome('accepted-invalid').bg), greaterThanOrEqualTo(4.5));
      });

      test('layout-break and error no longer share a color', () {
        expect(verdicts.visual('layout-break').fg, isNot(verdicts.visual('error').fg));
        expect(verdicts.visual('layout-break').bg, isNot(verdicts.visual('error').bg));
      });

      test('outcomes and security verdicts speak the same language', () {
        Color fg(String v) => verdicts.outcome(v).fg;
        final pass = verdicts.visual('pass').fg;
        final red = colors.dangerText;
        final gray = verdicts.visual('no-baseline').fg;
        expect(fg('pass'), pass);
        for (final bug in [
          'accepted-invalid',
          'rejected-valid',
          'assertion-failed',
          'script-executed',
          'markup-injected',
          'sql-error',
        ]) {
          expect(fg(bug), red, reason: bug);
        }
        expect(verdicts.outcome('script-executed').icon, Icons.shield_outlined);
        expect(verdicts.outcome('accepted-invalid').icon, Icons.bug_report_outlined);
        expect(fg('error'), verdicts.visual('error').fg);
        expect(fg('accepted'), gray, reason: 'what the site did is not yet right or wrong');
        expect(fg('clean'), gray, reason: 'nothing found is not proof of safe');
        expect(fg('rejected'), gray);
        expect(fg('undetermined'), gray);
        expect(fg('something-new'), gray);
      });
    });

    group('$mode categories', () {
      test('no category reuses a verdict hue', () {
        final verdictColors = [for (final v in visualVerdicts) verdicts.visual(v).fg];
        for (final MapEntry(key: group, value: style) in categories.groups.entries) {
          if (group == 'security') continue;
          expect(verdictColors, isNot(contains(style.fg)), reason: group);
          if (isGray(style.fg)) continue;
          for (final v in visualVerdicts) {
            final vf = verdicts.visual(v).fg;
            if (isGray(vf)) continue;
            expect(hueGap(style.fg, vf), greaterThanOrEqualTo(minHueGap),
                reason: '$group and $v');
          }
        }
      });

      test('chips are outlined on the surface and security is filled with a shield', () {
        for (final MapEntry(key: group, value: style) in categories.groups.entries) {
          expect(contrast(style.fg, style.bg), greaterThanOrEqualTo(4.5), reason: group);
          if (group == 'security') continue;
          expect(style.bg, surface, reason: group);
          expect(style.icon, isNull, reason: group);
        }
        final security = categories.style('security');
        expect(security.bg, isNot(surface));
        expect(security.icon, Icons.shield_outlined);
        expect(contrast(security.iconColor!, security.bg), greaterThanOrEqualTo(3));
      });

      test('every engine category has a group and an unknown one looks neutral', () {
        for (final c in [
          'empty',
          'boundary',
          'format-valid',
          'format-invalid',
          'security',
          'i18n',
          'type-specific',
          'layout',
          'choice',
        ]) {
          expect(categoryGroups.containsKey(c), isTrue, reason: c);
        }
        expect(categories.style('brand-new'), categories.groups['neutral']);
      });
    });
  }

  for (final (mode, theme) in [('light', buildLightTheme()), ('dark', buildDarkTheme())]) {
    testWidgets('verdict and outcome badges draw the map\'s icon and hue ($mode)',
        (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: Scaffold(body: Builder(builder: (context) {
          ctx = context;
          return Column(children: [
            for (final v in visualVerdicts)
              VerdictBadge.visual(context, v, key: Key('visual-$v')),
            outcomeBadge(context, 'accepted-invalid'),
          ]);
        })),
      ));
      for (final v in visualVerdicts) {
        final badge = find.byKey(Key('visual-$v'));
        final icon = tester.widget<Icon>(find.descendant(of: badge, matching: find.byType(Icon)));
        expect(icon.icon, ctx.verdicts.visual(v).icon);
        expect(icon.color, ctx.verdicts.visual(v).fg);
      }
      expect(find.byIcon(Icons.bug_report_outlined), findsOneWidget);
    });
  }

  testWidgets('a visual verdict reads in words, with the engine\'s name in a tooltip',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(
        body: Builder(
          builder: (context) => Column(children: [
            for (final v in [...visualVerdicts, 'from-later']) VerdictBadge.visual(context, v),
            VerdictBadge.visual(context, 'content-change', text: '3 to review'),
          ]),
        ),
      ),
    ));
    for (final (verdict, words) in [
      ('size-shift', 'moved slightly'),
      ('content-change', 'content changed'),
      ('layout-break', 'layout changed'),
      ('error', 'couldn\'t compare'),
      ('no-baseline', 'no baseline'),
    ]) {
      expect(find.text(words), findsOneWidget);
      expect(find.byTooltip(verdict), findsOneWidget);
      expect(find.text(verdict), findsNothing);
    }
    expect(find.text('pass'), findsOneWidget);
    expect(find.text('from-later'), findsOneWidget);
    expect(find.text('3 to review'), findsOneWidget);
  });

  testWidgets('a long badge in a narrow cell wraps instead of being cut off', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 150,
            child: Builder(
                builder: (context) =>
                    outcomeBadge(context, 'clean', text: 'a badge with more words than fit')),
          ),
        ),
      ),
    ));
    final text = tester.widget<Text>(find.text('a badge with more words than fit'));
    expect(text.overflow, isNull);
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(VerdictBadge)).width, lessThanOrEqualTo(150));
  });
}

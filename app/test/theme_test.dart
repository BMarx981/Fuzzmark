import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fuzzmark_app/theme.dart';
import 'package:fuzzmark_app/theme/fuzzmark_tokens.dart';

/// WCAG 2 contrast ratio between two opaque colors.
double contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

/// Every pair the app draws text or an icon with, and the ratio it needs:
/// 4.5 for body text, 3 for icons, borders, and large text.
List<(String, Color, Color, double)> pairs(FuzzColors c) => [
      for (final (name, s) in [
        ('surface0', c.surface0),
        ('surface1', c.surface1),
        ('surface2', c.surface2),
      ]) ...[
        ('textPrimary on $name', c.textPrimary, s, 4.5),
        ('textSecondary on $name', c.textSecondary, s, 4.5),
        ('textMuted on $name', c.textMuted, s, 4.5),
        ('accentText on $name', c.accentText, s, 4.5),
        ('dangerText on $name', c.dangerText, s, 4.5),
        ('accentFill on $name', c.accentFill, s, 3),
        ('dangerFill on $name', c.dangerFill, s, 3),
      ],
      ('accentText on accentBg', c.accentText, c.accentBg, 4.5),
      ('onAccent on accentFill', c.onAccent, c.accentFill, 4.5),
      ('successText on successBg', c.successText, c.successBg, 4.5),
      ('warningText on warningBg', c.warningText, c.warningBg, 4.5),
      ('dangerText on dangerBg', c.dangerText, c.dangerBg, 4.5),
      ('onDanger on dangerFill', c.onDanger, c.dangerFill, 4.5),
      ('surface0 on textPrimary (snack bars, tooltips)', c.surface0, c.textPrimary, 4.5),
    ];

void main() {
  for (final (mode, colors) in [('light', FuzzColors.light), ('dark', FuzzColors.dark)]) {
    test('every $mode text and accent pair meets WCAG AA', () {
      final failing = [
        for (final (what, fg, bg, need) in pairs(colors))
          if (contrast(fg, bg) < need)
            '$what: ${contrast(fg, bg).toStringAsFixed(2)} < $need',
      ];
      expect(failing, isEmpty);
    });
  }

  test('snack bar text and its action read on the snack bar', () {
    for (final theme in [buildLightTheme(), buildDarkTheme()]) {
      final bar = theme.snackBarTheme;
      expect(contrast(bar.contentTextStyle!.color!, bar.backgroundColor!), greaterThanOrEqualTo(4.5));
      expect(contrast(bar.actionTextColor!, bar.backgroundColor!), greaterThanOrEqualTo(4.5));
    }
  });

  test('the accent comes from the logo, and the old blues are gone', () {
    expect(FuzzColors.dark.accentFill, FuzzColors.logoCyan);
    expect(FuzzColors.dark.onAccent, FuzzColors.logoNavy);
    for (final theme in [buildLightTheme(), buildDarkTheme()]) {
      final fuzz = theme.extension<FuzzColors>()!;
      expect(theme.colorScheme.primary, fuzz.accentFill);
      for (final old in const [Color(0xFF4A7CFF), Color(0xFF378ADD)]) {
        expect(theme.colorScheme.primary, isNot(old));
        expect(fuzz.accentFill, isNot(old));
      }
    }
  });

  test('both themes set Geist for text and Geist Mono for values', () {
    for (final theme in [buildLightTheme(), buildDarkTheme()]) {
      expect(theme.textTheme.bodyMedium!.fontFamily, FuzzFonts.sans);
      expect(theme.textTheme.titleLarge!.fontFamily, FuzzFonts.sans);
    }
    for (final style in [
      FuzzText.title,
      FuzzText.heading,
      FuzzText.body,
      FuzzText.label,
      FuzzText.caption,
      FuzzText.metric,
    ]) {
      expect(style.fontFamily, FuzzFonts.sans);
    }
    expect(FuzzText.mono.fontFamily, FuzzFonts.mono);
  });

  test('corners: controls 10, cards 16, badges 8, chips fully round', () {
    expect(FuzzSpace.controlRadius.x, 10);
    expect(FuzzSpace.cardRadius.x, 16);
    expect(FuzzSpace.badgeRadius.x, 8);
    expect(buildLightTheme().chipTheme.shape, isA<StadiumBorder>());
  });
}

import 'package:flutter/material.dart';

import 'fuzzmark_tokens.dart';

/// How one verdict looks: a tinted badge with its own hue and icon.
@immutable
class VerdictStyle {
  const VerdictStyle({required this.bg, required this.fg, required this.icon});

  final Color bg;
  final Color fg;
  final IconData icon;
}

/// The visual verdicts, each with one hue and one icon, in the order the
/// app lists them.
const visualVerdicts = [
  'pass',
  'size-shift',
  'content-change',
  'layout-break',
  'error',
  'no-baseline',
];

/// Outcome and security verdicts that mean a bug was found. They share the
/// layout-break red, the strongest hue, with a bug or shield icon.
const _bugVerdicts = {
  'accepted-invalid',
  'rejected-valid',
  'assertion-failed',
  'script-executed',
  'markup-injected',
  'sql-error',
};

const _securityVerdicts = {'script-executed', 'markup-injected', 'sql-error'};

class FuzzVerdicts {
  const FuzzVerdicts._(this._visual);

  final Map<String, VerdictStyle> _visual;

  static const light = FuzzVerdicts._({
    'pass': VerdictStyle(
        bg: Color(0xFFE3F4E1), fg: Color(0xFF2B6A1C), icon: Icons.check_circle_outline),
    'size-shift': VerdictStyle(
        bg: Color(0xFFE3E8F8), fg: Color(0xFF24479F), icon: Icons.open_in_full),
    'content-change': VerdictStyle(
        bg: Color(0xFFFBF0D6), fg: Color(0xFF734D00), icon: Icons.contrast),
    'layout-break': VerdictStyle(
        bg: Color(0xFFFBE4E2), fg: Color(0xFFA0241C), icon: Icons.grid_off),
    'error': VerdictStyle(
        bg: Color(0xFFF7E3F1), fg: Color(0xFF8A2170), icon: Icons.error_outline),
    'no-baseline': VerdictStyle(
        bg: Color(0xFFECEFF3), fg: Color(0xFF555D6C), icon: Icons.radio_button_unchecked),
  });

  static const dark = FuzzVerdicts._({
    'pass': VerdictStyle(
        bg: Color(0xFF16391B), fg: Color(0xFFA6E3A1), icon: Icons.check_circle_outline),
    'size-shift': VerdictStyle(
        bg: Color(0xFF15295A), fg: Color(0xFFA4BCF4), icon: Icons.open_in_full),
    'content-change': VerdictStyle(
        bg: Color(0xFF463207), fg: Color(0xFFF5CF7A), icon: Icons.contrast),
    'layout-break': VerdictStyle(
        bg: Color(0xFF561915), fg: Color(0xFFF6B4AE), icon: Icons.grid_off),
    'error': VerdictStyle(
        bg: Color(0xFF491640), fg: Color(0xFFEFAEDD), icon: Icons.error_outline),
    'no-baseline': VerdictStyle(
        bg: Color(0xFF1E2739), fg: Color(0xFFA9B1C1), icon: Icons.radio_button_unchecked),
  });

  static FuzzVerdicts forBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  /// A visual verdict's style; an unknown one looks like no-baseline.
  VerdictStyle visual(String verdict) => _visual[verdict] ?? _visual['no-baseline']!;

  /// The style of an outcome (`accepted`, `rejected`, `undetermined`,
  /// `error`), an outcome or security verdict, or a run marker, in the same
  /// language as the visual verdicts: green for as expected, red for a bug,
  /// plum for an error, amber for a stored payload, gray for the rest.
  VerdictStyle outcome(String value) {
    if (_securityVerdicts.contains(value)) {
      final red = _visual['layout-break']!;
      return VerdictStyle(bg: red.bg, fg: red.fg, icon: Icons.shield_outlined);
    }
    if (_bugVerdicts.contains(value)) {
      final red = _visual['layout-break']!;
      return VerdictStyle(bg: red.bg, fg: red.fg, icon: Icons.bug_report_outlined);
    }
    final gray = _visual['no-baseline']!;
    return switch (value) {
      'pass' || 'accepted' || 'clean' => _visual['pass']!,
      'error' || 'stopped' => _visual['error']!,
      'stored' => VerdictStyle(
          bg: _visual['content-change']!.bg,
          fg: _visual['content-change']!.fg,
          icon: Icons.inventory_2_outlined),
      'rejected' => VerdictStyle(bg: gray.bg, fg: gray.fg, icon: Icons.block),
      'undetermined' => VerdictStyle(bg: gray.bg, fg: gray.fg, icon: Icons.help_outline),
      _ => VerdictStyle(bg: gray.bg, fg: gray.fg, icon: Icons.info_outline),
    };
  }
}

/// How a suggestion category's chip looks. Categories are outlined on the
/// surface so they never read as a verdict badge; security is filled and
/// inverted with a shield so it stands out.
@immutable
class CategoryStyle {
  const CategoryStyle({
    required this.bg,
    required this.fg,
    required this.border,
    this.icon,
    this.iconColor,
  });

  final Color bg;
  final Color fg;
  final Color border;
  final IconData? icon;
  final Color? iconColor;
}

/// Which group each engine category belongs to.
const categoryGroups = {
  'format-valid': 'valid',
  'i18n': 'valid',
  'type-specific': 'valid',
  'format-invalid': 'invalid',
  'boundary': 'edges',
  'layout': 'edges',
  'empty': 'neutral',
  'choice': 'neutral',
  'security': 'security',
};

class FuzzCategories {
  const FuzzCategories._(this._groups);

  final Map<String, CategoryStyle> _groups;

  static const light = FuzzCategories._({
    'valid': CategoryStyle(bg: Color(0xFFFFFFFF), fg: Color(0xFF0B6A80), border: Color(0xFF7CCBDA)),
    'invalid': CategoryStyle(bg: Color(0xFFFFFFFF), fg: Color(0xFF5536AD), border: Color(0xFFBBA9EE)),
    'edges': CategoryStyle(bg: Color(0xFFFFFFFF), fg: Color(0xFF4F6410), border: Color(0xFFB4C473)),
    'neutral': CategoryStyle(bg: Color(0xFFFFFFFF), fg: Color(0xFF4A5263), border: Color(0xFFCBD2DC)),
    'security': CategoryStyle(
        bg: Color(0xFF0F172A),
        fg: Color(0xFFF8FAFC),
        border: Color(0xFF0F172A),
        icon: Icons.shield_outlined,
        iconColor: Color(0xFFFACC15)),
  });

  static const dark = FuzzCategories._({
    'valid': CategoryStyle(bg: Color(0xFF172238), fg: Color(0xFF67E8F9), border: Color(0xFF1F6B7A)),
    'invalid': CategoryStyle(bg: Color(0xFF172238), fg: Color(0xFFC4B5FD), border: Color(0xFF4C3A8C)),
    'edges': CategoryStyle(bg: Color(0xFF172238), fg: Color(0xFFD4E38A), border: Color(0xFF4F5A1E)),
    'neutral': CategoryStyle(bg: Color(0xFF172238), fg: Color(0xFFB3BCCD), border: Color(0xFF3A4458)),
    'security': CategoryStyle(
        bg: Color(0xFFF1F5F9),
        fg: Color(0xFF0F172A),
        border: Color(0xFFF1F5F9),
        icon: Icons.shield_outlined,
        iconColor: Color(0xFFA15C07)),
  });

  static FuzzCategories forBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  /// Every group's style, by group name.
  Map<String, CategoryStyle> get groups => _groups;

  /// A category's style; one the app doesn't know looks neutral.
  CategoryStyle style(String category) =>
      _groups[categoryGroups[category] ?? 'neutral']!;
}

extension FuzzVerdictTheme on BuildContext {
  FuzzVerdicts get verdicts => FuzzVerdicts.forBrightness(Theme.of(this).brightness);
  FuzzCategories get categories => FuzzCategories.forBrightness(Theme.of(this).brightness);
}

/// A verdict badge: the verdict's icon and text in its hue.
class VerdictBadge extends StatelessWidget {
  const VerdictBadge({
    super.key,
    required this.style,
    required this.text,
    this.dense = false,
  });

  /// A visual verdict's badge, reading the theme's map.
  factory VerdictBadge.visual(BuildContext context, String verdict,
          {String? text, bool dense = false, Key? key}) =>
      VerdictBadge(
          key: key, style: context.verdicts.visual(verdict), text: text ?? verdict, dense: dense);

  /// An outcome, security, or run marker's badge.
  factory VerdictBadge.outcome(BuildContext context, String value,
          {String? text, bool dense = false, Key? key}) =>
      VerdictBadge(
          key: key, style: context.verdicts.outcome(value), text: text ?? value, dense: dense);

  final VerdictStyle style;
  final String text;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: dense ? 6 : 8, vertical: dense ? 1 : 2),
      decoration: BoxDecoration(
        color: style.bg,
        borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(style.icon, size: dense ? 11 : 12, color: style.fg),
          ),
          SizedBox(width: dense ? 3 : 4),
          Flexible(
            child: Text(
              text,
              style: FuzzText.caption.copyWith(color: style.fg, fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}

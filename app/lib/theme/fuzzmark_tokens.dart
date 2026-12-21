import 'package:flutter/material.dart';

@immutable
class FuzzColors extends ThemeExtension<FuzzColors> {
  final Color surface0;
  final Color surface1;
  final Color surface2;
  final Color border;
  final Color borderStrong;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accentBg;
  final Color accentText;
  final Color accentFill;
  final Color onAccent;
  final Color successBg;
  final Color successText;
  final Color warningBg;
  final Color warningText;
  final Color dangerBg;
  final Color dangerText;
  final Color dangerFill;
  final Color onDanger;
  final Color diff;

  const FuzzColors({
    required this.surface0,
    required this.surface1,
    required this.surface2,
    required this.border,
    required this.borderStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accentBg,
    required this.accentText,
    required this.accentFill,
    required this.onAccent,
    required this.successBg,
    required this.successText,
    required this.warningBg,
    required this.warningText,
    required this.dangerBg,
    required this.dangerText,
    required this.dangerFill,
    required this.onDanger,
    required this.diff,
  });

  /// The logo's own colors: its navy tile and its cyan mark.
  static const logoNavy = Color(0xFF021442);
  static const logoCyan = Color(0xFF38E1FD);

  static const light = FuzzColors(
    surface0: Color(0xFFF2F4F7),
    surface1: Color(0xFFF8F9FB),
    surface2: Color(0xFFFFFFFF),
    border: Color(0xFFE3E7ED),
    borderStrong: Color(0xFFCDD3DC),
    textPrimary: Color(0xFF141A26),
    textSecondary: Color(0xFF4A5263),
    textMuted: Color(0xFF646C7E),
    accentBg: Color(0xFFE0F5F9),
    accentText: Color(0xFF0B6A80),
    accentFill: Color(0xFF0E7490),
    onAccent: Color(0xFFFFFFFF),
    successBg: Color(0xFFE3F4E1),
    successText: Color(0xFF2B6A1C),
    warningBg: Color(0xFFFBF0D6),
    warningText: Color(0xFF734D00),
    dangerBg: Color(0xFFFBE4E2),
    dangerText: Color(0xFFA0241C),
    dangerFill: Color(0xFFC0392B),
    onDanger: Color(0xFFFFFFFF),
    diff: Color(0xFFD4537E),
  );

  static const dark = FuzzColors(
    surface0: Color(0xFF0B1222),
    surface1: Color(0xFF111A2E),
    surface2: Color(0xFF172238),
    border: Color(0xFF24304A),
    borderStrong: Color(0xFF33405E),
    textPrimary: Color(0xFFE8ECF4),
    textSecondary: Color(0xFFB3BCCD),
    textMuted: Color(0xFF8C96AA),
    accentBg: Color(0xFF0B3B47),
    accentText: Color(0xFF67E8F9),
    accentFill: logoCyan,
    onAccent: logoNavy,
    successBg: Color(0xFF16391B),
    successText: Color(0xFFA6E3A1),
    warningBg: Color(0xFF463207),
    warningText: Color(0xFFF5CF7A),
    dangerBg: Color(0xFF561915),
    dangerText: Color(0xFFF6B4AE),
    dangerFill: Color(0xFFF2766B),
    onDanger: Color(0xFF240806),
    diff: Color(0xFFE06A93),
  );

  @override
  FuzzColors copyWith({
    Color? surface0,
    Color? surface1,
    Color? surface2,
    Color? border,
    Color? borderStrong,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? accentBg,
    Color? accentText,
    Color? accentFill,
    Color? onAccent,
    Color? successBg,
    Color? successText,
    Color? warningBg,
    Color? warningText,
    Color? dangerBg,
    Color? dangerText,
    Color? dangerFill,
    Color? onDanger,
    Color? diff,
  }) {
    return FuzzColors(
      surface0: surface0 ?? this.surface0,
      surface1: surface1 ?? this.surface1,
      surface2: surface2 ?? this.surface2,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      accentBg: accentBg ?? this.accentBg,
      accentText: accentText ?? this.accentText,
      accentFill: accentFill ?? this.accentFill,
      onAccent: onAccent ?? this.onAccent,
      successBg: successBg ?? this.successBg,
      successText: successText ?? this.successText,
      warningBg: warningBg ?? this.warningBg,
      warningText: warningText ?? this.warningText,
      dangerBg: dangerBg ?? this.dangerBg,
      dangerText: dangerText ?? this.dangerText,
      dangerFill: dangerFill ?? this.dangerFill,
      onDanger: onDanger ?? this.onDanger,
      diff: diff ?? this.diff,
    );
  }

  @override
  FuzzColors lerp(ThemeExtension<FuzzColors>? other, double t) {
    if (other is! FuzzColors) return this;
    return FuzzColors(
      surface0: Color.lerp(surface0, other.surface0, t)!,
      surface1: Color.lerp(surface1, other.surface1, t)!,
      surface2: Color.lerp(surface2, other.surface2, t)!,
      border: Color.lerp(border, other.border, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      accentBg: Color.lerp(accentBg, other.accentBg, t)!,
      accentText: Color.lerp(accentText, other.accentText, t)!,
      accentFill: Color.lerp(accentFill, other.accentFill, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      successBg: Color.lerp(successBg, other.successBg, t)!,
      successText: Color.lerp(successText, other.successText, t)!,
      warningBg: Color.lerp(warningBg, other.warningBg, t)!,
      warningText: Color.lerp(warningText, other.warningText, t)!,
      dangerBg: Color.lerp(dangerBg, other.dangerBg, t)!,
      dangerText: Color.lerp(dangerText, other.dangerText, t)!,
      dangerFill: Color.lerp(dangerFill, other.dangerFill, t)!,
      onDanger: Color.lerp(onDanger, other.onDanger, t)!,
      diff: Color.lerp(diff, other.diff, t)!,
    );
  }
}

class FuzzSpace {
  const FuzzSpace._();
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double radius = 10;
  static const double radiusCard = 16;
  static const double radiusBadge = 8;
  static const Radius cardRadius = Radius.circular(radiusCard);
  static const Radius controlRadius = Radius.circular(radius);
  static const Radius badgeRadius = Radius.circular(radiusBadge);
  static const Radius pillRadius = Radius.circular(999);
}

/// The typefaces: Geist for the interface, Geist Mono for values,
/// selectors, and payloads. Both are bundled under `assets/fonts`.
class FuzzFonts {
  const FuzzFonts._();
  static const String sans = 'Geist';
  static const String mono = 'GeistMono';
  static const List<String> monoFallback = ['SF Mono', 'Menlo', 'monospace'];
}

class FuzzText {
  const FuzzText._();
  static const TextStyle title = TextStyle(
      fontFamily: FuzzFonts.sans,
      fontSize: 16,
      fontWeight: FontWeight.w600,
      height: 1.3,
      letterSpacing: -0.1);
  static const TextStyle heading = TextStyle(
      fontFamily: FuzzFonts.sans,
      fontSize: 14,
      fontWeight: FontWeight.w500,
      height: 1.4);
  static const TextStyle body = TextStyle(
      fontFamily: FuzzFonts.sans,
      fontSize: 13,
      fontWeight: FontWeight.w400,
      height: 1.5);
  static const TextStyle label = TextStyle(
      fontFamily: FuzzFonts.sans,
      fontSize: 12.5,
      fontWeight: FontWeight.w400,
      height: 1.4);
  static const TextStyle caption = TextStyle(
      fontFamily: FuzzFonts.sans,
      fontSize: 11.5,
      fontWeight: FontWeight.w400,
      height: 1.4);
  static const TextStyle metric = TextStyle(
      fontFamily: FuzzFonts.sans,
      fontSize: 22,
      fontWeight: FontWeight.w600,
      height: 1.1,
      letterSpacing: -0.3);
  static const TextStyle mono = TextStyle(
    fontFamily: FuzzFonts.mono,
    fontSize: 12,
    fontWeight: FontWeight.w400,
    height: 1.4,
    fontFamilyFallback: FuzzFonts.monoFallback,
  );
}

extension FuzzTheme on BuildContext {
  FuzzColors get fuzz => Theme.of(this).extension<FuzzColors>()!;
}


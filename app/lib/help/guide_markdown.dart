/// The Markdown the user guide is written in, and only that: headings,
/// paragraphs, flat lists, quotes, fenced code, images on their own line,
/// and inline strong, emphasis, code, and links. Anything else is reported
/// as a problem rather than drawn wrong, so the guide stays within what the
/// Help panel shows.
library;

class GuideRun {
  const GuideRun(
    this.text, {
    this.strong = false,
    this.em = false,
    this.code = false,
    this.href,
  });

  final String text;
  final bool strong;
  final bool em;
  final bool code;
  final String? href;
}

sealed class GuideBlock {
  const GuideBlock(this.line);

  /// 1-based line in the guide where the block starts.
  final int line;
}

class GuideHeading extends GuideBlock {
  const GuideHeading(super.line, this.level, this.runs, this.slug);
  final int level;
  final List<GuideRun> runs;

  /// The anchor GitHub gives the heading, which links and Help use.
  final String slug;

  String get plain => runs.map((r) => r.text).join();
}

class GuideParagraph extends GuideBlock {
  const GuideParagraph(super.line, this.runs);
  final List<GuideRun> runs;
}

class GuideList extends GuideBlock {
  const GuideList(super.line, this.ordered, this.start, this.items);
  final bool ordered;
  final int start;
  final List<List<GuideRun>> items;
}

class GuideQuote extends GuideBlock {
  const GuideQuote(super.line, this.paragraphs);
  final List<List<GuideRun>> paragraphs;
}

class GuideCode extends GuideBlock {
  const GuideCode(super.line, this.text);
  final String text;
}

class GuideImage extends GuideBlock {
  const GuideImage(super.line, this.alt, this.src);
  final String alt;

  /// As written in the guide, relative to `docs/`.
  final String src;
}

class Guide {
  Guide(this.blocks, this.problems);

  final List<GuideBlock> blocks;

  /// What the guide uses that the panel can't show, by line.
  final List<String> problems;

  Iterable<GuideHeading> get headings => blocks.whereType<GuideHeading>();

  Set<String> get slugs => {for (final h in headings) h.slug};

  Iterable<GuideImage> get images => blocks.whereType<GuideImage>();

  Iterable<String> get links sync* {
    for (final b in blocks) {
      final runs = switch (b) {
        GuideHeading(:final runs) => runs,
        GuideParagraph(:final runs) => runs,
        GuideList(:final items) => items.expand((i) => i),
        GuideQuote(:final paragraphs) => paragraphs.expand((p) => p),
        _ => const <GuideRun>[],
      };
      for (final r in runs) {
        if (r.href != null) yield r.href!;
      }
    }
  }
}

final _heading = RegExp(r'^(#{1,6})\s+(.*?)\s*#*\s*$');
final _bullet = RegExp(r'^[-*]\s+(.*)$');
final _numbered = RegExp(r'^(\d+)\.\s+(.*)$');
final _image = RegExp(r'^!\[([^\]]*)\]\(([^)\s]+)\)$');
final _rule = RegExp(r'^(\*\s*){3,}$|^(-\s*){3,}$|^(_\s*){3,}$');
final _setext = RegExp(r'^=+\s*$');

Guide parseGuide(String source) {
  final lines = source.replaceAll('\r\n', '\n').split('\n');
  final blocks = <GuideBlock>[];
  final problems = <String>[];
  final seen = <String, int>{};

  var i = 0;
  while (i < lines.length) {
    final raw = lines[i];
    final line = raw.trimRight();
    final n = i + 1;
    if (line.trim().isEmpty) {
      i++;
      continue;
    }
    if (line.startsWith('```')) {
      final body = <String>[];
      i++;
      while (i < lines.length && !lines[i].trimRight().startsWith('```')) {
        body.add(lines[i]);
        i++;
      }
      if (i >= lines.length) problems.add('line $n: code block never closed');
      i++;
      blocks.add(GuideCode(n, body.join('\n')));
      continue;
    }
    final unsupported = _unsupported(line);
    if (unsupported != null) {
      problems.add('line $n: $unsupported');
      i++;
      continue;
    }
    final h = _heading.firstMatch(line);
    if (h != null) {
      final level = h.group(1)!.length;
      if (level > 4) problems.add('line $n: headings go to four levels');
      final runs = parseInline(h.group(2)!, problems, n);
      final base = slugOf(runs.map((r) => r.text).join());
      final count = seen[base] ?? 0;
      seen[base] = count + 1;
      blocks.add(
        GuideHeading(n, level, runs, count == 0 ? base : '$base-$count'),
      );
      i++;
      continue;
    }
    final img = _image.firstMatch(line);
    if (img != null) {
      blocks.add(GuideImage(n, img.group(1)!, img.group(2)!));
      i++;
      continue;
    }
    if (line.startsWith('>')) {
      final paragraphs = <List<GuideRun>>[];
      var current = <String>[];
      while (i < lines.length && lines[i].trimRight().startsWith('>')) {
        final text = lines[i].trimRight().substring(1).trim();
        if (text.isEmpty) {
          if (current.isNotEmpty) {
            paragraphs.add(parseInline(current.join(' '), problems, i + 1));
          }
          current = [];
        } else {
          current.add(text);
        }
        i++;
      }
      if (current.isNotEmpty) {
        paragraphs.add(parseInline(current.join(' '), problems, i));
      }
      blocks.add(GuideQuote(n, paragraphs));
      continue;
    }
    final bullet = _bullet.firstMatch(line);
    final numbered = _numbered.firstMatch(line);
    if (bullet != null || numbered != null) {
      final ordered = numbered != null;
      final start = ordered ? int.parse(numbered.group(1)!) : 1;
      final items = <List<GuideRun>>[];
      while (i < lines.length) {
        final l = lines[i].trimRight();
        final m = ordered ? _numbered.firstMatch(l) : _bullet.firstMatch(l);
        if (m == null) break;
        final parts = [m.group(ordered ? 2 : 1)!];
        final itemLine = i + 1;
        i++;
        while (i < lines.length) {
          final next = lines[i];
          if (next.trim().isEmpty) break;
          if (!next.startsWith(' ')) break;
          final t = next.trim();
          if (_bullet.hasMatch(t) || _numbered.hasMatch(t)) {
            problems.add('line ${i + 1}: lists are one level deep');
          }
          parts.add(t);
          i++;
        }
        items.add(parseInline(parts.join(' '), problems, itemLine));
        if (i < lines.length && lines[i].trim().isEmpty) {
          var j = i;
          while (j < lines.length && lines[j].trim().isEmpty) {
            j++;
          }
          final after = j < lines.length ? lines[j].trimRight() : '';
          final continues = ordered
              ? _numbered.hasMatch(after)
              : _bullet.hasMatch(after);
          if (!continues) break;
          i = j;
        }
      }
      blocks.add(GuideList(n, ordered, start, items));
      continue;
    }
    if (raw.startsWith(' ') || raw.startsWith('\t')) {
      problems.add('line $n: indented text (nested list or code)');
      i++;
      continue;
    }
    final parts = <String>[];
    while (i < lines.length) {
      final l = lines[i].trimRight();
      if (l.trim().isEmpty ||
          l.startsWith('#') ||
          l.startsWith('>') ||
          l.startsWith('```') ||
          _bullet.hasMatch(l) ||
          _numbered.hasMatch(l) ||
          _image.hasMatch(l)) {
        break;
      }
      if (_setext.hasMatch(l) || _rule.hasMatch(l)) {
        problems.add('line ${i + 1}: underlined headings and rules');
        i++;
        continue;
      }
      parts.add(l.trim());
      i++;
    }
    blocks.add(GuideParagraph(n, parseInline(parts.join(' '), problems, n)));
  }

  final slugs = {for (final b in blocks.whereType<GuideHeading>()) b.slug};
  for (final b in blocks) {
    final runs = switch (b) {
      GuideHeading(:final runs) => runs,
      GuideParagraph(:final runs) => runs,
      GuideList(:final items) => items.expand((i) => i).toList(),
      GuideQuote(:final paragraphs) => paragraphs.expand((p) => p).toList(),
      _ => const <GuideRun>[],
    };
    for (final r in runs) {
      final href = r.href;
      if (href == null) continue;
      if (href.startsWith('#')) {
        if (!slugs.contains(href.substring(1))) {
          problems.add('line ${b.line}: no heading for link $href');
        }
      } else if (!href.startsWith('https://') && !href.startsWith('http://')) {
        problems.add(
          'line ${b.line}: link $href is neither a heading nor '
          'a web address',
        );
      }
    }
  }
  return Guide(blocks, problems);
}

String? _unsupported(String line) {
  final t = line.trimLeft();
  if (t.startsWith('|')) return 'tables';
  if (t.startsWith('<')) return 'HTML';
  if (t.startsWith('~~~')) return 'fenced code with ~~~';
  if (_rule.hasMatch(t)) return 'horizontal rules';
  if (_setext.hasMatch(t)) return 'underlined headings';
  return null;
}

/// GitHub's anchor for a heading: lower case, punctuation dropped, spaces
/// as hyphens.
String slugOf(String text) {
  final lower = text.toLowerCase().trim();
  final buf = StringBuffer();
  for (final rune in lower.runes) {
    final c = String.fromCharCode(rune);
    if (RegExp(r'[a-z0-9_\-]').hasMatch(c)) {
      buf.write(c);
    } else if (c == ' ') {
      buf.write('-');
    } else if (rune > 127 &&
        RegExp(r'\p{L}|\p{N}', unicode: true).hasMatch(c)) {
      buf.write(c);
    }
  }
  return buf.toString();
}

/// Inline strong (`**`), emphasis (`*`), code (backticks), links, and
/// backslash escapes.
List<GuideRun> parseInline(String text, [List<String>? problems, int? line]) {
  final out = <GuideRun>[];
  _inline(
    text,
    out,
    strong: false,
    em: false,
    href: null,
    problems: problems,
    line: line,
  );
  return _merge(out);
}

void _inline(
  String text,
  List<GuideRun> out, {
  required bool strong,
  required bool em,
  required String? href,
  List<String>? problems,
  int? line,
}) {
  final buf = StringBuffer();
  void flush() {
    if (buf.isEmpty) return;
    out.add(GuideRun(buf.toString(), strong: strong, em: em, href: href));
    buf.clear();
  }

  var i = 0;
  while (i < text.length) {
    final c = text[i];
    if (c == r'\' &&
        i + 1 < text.length &&
        RegExp(r'[\\`*_\[\]()#!>|-]').hasMatch(text[i + 1])) {
      buf.write(text[i + 1]);
      i += 2;
      continue;
    }
    if (c == '`') {
      final end = text.indexOf('`', i + 1);
      if (end > i) {
        flush();
        out.add(
          GuideRun(
            text.substring(i + 1, end),
            strong: strong,
            em: em,
            code: true,
            href: href,
          ),
        );
        i = end + 1;
        continue;
      }
    }
    if (c == '!' && i + 1 < text.length && text[i + 1] == '[') {
      problems?.add('line $line: images go on a line of their own');
    }
    if (c == '[' && href == null) {
      final close = _closing(text, i);
      if (close > 0 && close + 1 < text.length && text[close + 1] == '(') {
        final end = text.indexOf(')', close + 2);
        if (end > 0) {
          flush();
          _inline(
            text.substring(i + 1, close),
            out,
            strong: strong,
            em: em,
            href: text.substring(close + 2, end).trim(),
            problems: problems,
            line: line,
          );
          i = end + 1;
          continue;
        }
      }
    }
    if (c == '*' && i + 1 < text.length && text[i + 1] == '*') {
      final end = text.indexOf('**', i + 2);
      if (end > i + 2) {
        flush();
        _inline(
          text.substring(i + 2, end),
          out,
          strong: true,
          em: em,
          href: href,
          problems: problems,
          line: line,
        );
        i = end + 2;
        continue;
      }
    }
    if (c == '*' && i + 1 < text.length && text[i + 1] != ' ') {
      final end = _closingStar(text, i + 1);
      if (end > i + 1) {
        flush();
        _inline(
          text.substring(i + 1, end),
          out,
          strong: strong,
          em: true,
          href: href,
          problems: problems,
          line: line,
        );
        i = end + 1;
        continue;
      }
    }
    if (c == '<' && problems != null) {
      final m = RegExp(r'^<[a-zA-Z/]').firstMatch(text.substring(i));
      if (m != null) problems.add('line $line: inline HTML');
    }
    buf.write(c);
    i++;
  }
  flush();
}

int _closing(String text, int open) {
  var depth = 0;
  for (var i = open; i < text.length; i++) {
    if (text[i] == '`') {
      final end = text.indexOf('`', i + 1);
      if (end > i) {
        i = end;
        continue;
      }
    }
    if (text[i] == '[') depth++;
    if (text[i] == ']') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

int _closingStar(String text, int from) {
  for (var i = from; i < text.length; i++) {
    if (text[i] == '`') {
      final end = text.indexOf('`', i + 1);
      if (end > i) {
        i = end;
        continue;
      }
    }
    if (text[i] == '*' &&
        (i + 1 >= text.length || text[i + 1] != '*') &&
        text[i - 1] != ' ') {
      return i;
    }
  }
  return -1;
}

List<GuideRun> _merge(List<GuideRun> runs) {
  final out = <GuideRun>[];
  for (final r in runs) {
    if (r.text.isEmpty) continue;
    if (out.isNotEmpty) {
      final last = out.last;
      if (last.strong == r.strong &&
          last.em == r.em &&
          last.code == r.code &&
          last.href == r.href &&
          !r.code) {
        out[out.length - 1] = GuideRun(
          last.text + r.text,
          strong: r.strong,
          em: r.em,
          code: r.code,
          href: r.href,
        );
        continue;
      }
    }
    out.add(r);
  }
  return out;
}

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/providers.dart';
import '../theme/fuzzmark_tokens.dart';
import 'guide_markdown.dart';
import 'help.dart';

const helpPanelWidth = 420.0;

/// The Help button every screen's top bar ends with. It opens the guide at
/// [topic], or closes it when it already shows that section.
class HelpButton extends ConsumerWidget {
  const HelpButton(this.topic, {super.key});

  final HelpTopic topic;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final help = ref.watch(helpProvider);
    final showing = help.open && help.anchor == topic.slug;
    return IconButton(
      key: const ValueKey('help-button'),
      tooltip: showing ? 'Close Help' : 'Help',
      isSelected: help.open,
      icon: const Icon(Icons.help_outline),
      selectedIcon: const Icon(Icons.help),
      onPressed: () => ref.read(helpProvider.notifier).toggle(topic),
    );
  }
}

/// The app's screens with the Help panel beside them when it is open. The
/// screens keep their state as the panel opens and closes.
class HelpLayout extends ConsumerWidget {
  const HelpLayout({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = ref.watch(helpProvider.select((s) => s.open));
    return LayoutBuilder(
      builder: (context, constraints) {
        final media = MediaQuery.of(context);
        final width = open
            ? (constraints.maxWidth - helpPanelWidth).clamp(
                0.0,
                double.infinity,
              )
            : constraints.maxWidth;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: MediaQuery(
                data: media.copyWith(size: Size(width, media.size.height)),
                child: child,
              ),
            ),
            if (open) const SizedBox(width: helpPanelWidth, child: HelpPanel()),
          ],
        );
      },
    );
  }
}

/// The guide, in a panel of its own beside the screens: its own navigator,
/// so its menus open over it and not over the screen beside it.
class HelpPanel extends StatelessWidget {
  const HelpPanel({super.key});

  @override
  Widget build(BuildContext context) {
    return HeroControllerScope.none(
      child: Navigator(
        onGenerateRoute: (_) => PageRouteBuilder<void>(
          pageBuilder: (_, _, _) => const _HelpPanelBody(),
        ),
      ),
    );
  }
}

class _HelpPanelBody extends ConsumerWidget {
  const _HelpPanelBody();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fuzz = context.fuzz;
    final guide = ref.watch(guideProvider);
    final sizes = ref.watch(guideImageSizesProvider);
    return Material(
      key: const ValueKey('help-panel'),
      color: fuzz.surface1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: fuzz.border)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                FuzzSpace.lg,
                FuzzSpace.sm,
                FuzzSpace.xs,
                FuzzSpace.sm,
              ),
              child: Row(
                children: [
                  Icon(Icons.help_outline, size: 20, color: fuzz.accentText),
                  const SizedBox(width: FuzzSpace.sm),
                  Text(
                    'Help',
                    style: FuzzText.title.copyWith(color: fuzz.textPrimary),
                  ),
                  const Spacer(),
                  if (guide.hasValue) _ContentsMenu(guide.value!),
                  IconButton(
                    key: const ValueKey('help-close'),
                    tooltip: 'Close Help',
                    icon: const Icon(Icons.close),
                    onPressed: () => ref.read(helpProvider.notifier).close(),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: fuzz.border),
            Expanded(
              child: guide.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Padding(
                  padding: const EdgeInsets.all(FuzzSpace.lg),
                  child: Text(
                    'The guide could not be read: $e',
                    style: FuzzText.body.copyWith(color: fuzz.dangerText),
                  ),
                ),
                data: (g) => sizes.when(
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (_, _) => GuideView(guide: g),
                  data: (s) => GuideView(guide: g, imageSizes: s),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ContentsMenu extends ConsumerWidget {
  const _ContentsMenu(this.guide);

  final Guide guide;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sections = guide.headings.where((h) => h.level <= 2).toList();
    return PopupMenuButton<String>(
      key: const ValueKey('help-contents'),
      tooltip: 'Contents',
      icon: const Icon(Icons.toc),
      onSelected: (slug) => ref.read(helpProvider.notifier).showAnchor(slug),
      itemBuilder: (_) => [
        for (final h in sections)
          PopupMenuItem(
            value: h.slug,
            child: Text(
              h.plain,
              style: h.level == 1
                  ? FuzzText.body.copyWith(fontWeight: FontWeight.w600)
                  : FuzzText.body,
            ),
          ),
      ],
    );
  }
}

/// The guide drawn with the app's type and colours, scrolled to the section
/// Help last asked for.
class GuideView extends ConsumerStatefulWidget {
  const GuideView({super.key, required this.guide, this.imageSizes = const {}});

  final Guide guide;

  /// Each image's size by its `src`, so it takes its room before it loads.
  final Map<String, Size> imageSizes;

  @override
  ConsumerState<GuideView> createState() => _GuideViewState();
}

class _GuideViewState extends ConsumerState<GuideView> {
  final _scroll = ScrollController();
  final _keys = <String, GlobalKey>{};
  List<TapGestureRecognizer> _recognizers = [];
  int _shown = -1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _jump(animate: false));
  }

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  void _jump({bool animate = true}) {
    if (!mounted) return;
    final help = ref.read(helpProvider);
    _shown = help.request;
    final anchor = help.anchor;
    final ctx = anchor == null ? null : _keys[anchor]?.currentContext;
    if (ctx == null) {
      if (_scroll.hasClients) _scroll.jumpTo(0);
      return;
    }
    Scrollable.ensureVisible(
      ctx,
      duration: animate ? const Duration(milliseconds: 250) : Duration.zero,
      curve: Curves.easeOutCubic,
    );
  }

  void _follow(String href) {
    if (href.startsWith('#')) {
      ref.read(helpProvider.notifier).showAnchor(href.substring(1));
    } else {
      ref.read(openUrlProvider)(Uri.parse(href));
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(helpProvider, (prev, next) {
      if (next.open && next.request != _shown) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _jump());
      }
    });
    final old = _recognizers;
    _recognizers = [];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final r in old) {
        r.dispose();
      }
    });
    final fuzz = context.fuzz;
    final children = <Widget>[];
    for (final block in widget.guide.blocks) {
      children.add(_block(block, fuzz));
    }
    return SelectionArea(
      child: Scrollbar(
        controller: _scroll,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(
            FuzzSpace.xl,
            FuzzSpace.lg,
            FuzzSpace.xl,
            48,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }

  Widget _block(GuideBlock block, FuzzColors fuzz) {
    final body = FuzzText.body.copyWith(color: fuzz.textPrimary);
    switch (block) {
      case GuideHeading(:final level, :final runs, :final slug):
        final key = _keys.putIfAbsent(slug, () => GlobalKey());
        final style = switch (level) {
          1 => FuzzText.title.copyWith(fontSize: 21, letterSpacing: -0.3),
          2 => FuzzText.title.copyWith(fontSize: 17),
          3 => FuzzText.heading.copyWith(fontWeight: FontWeight.w600),
          _ => FuzzText.body.copyWith(fontWeight: FontWeight.w600),
        }.copyWith(color: fuzz.textPrimary);
        return Padding(
          key: key,
          padding: EdgeInsets.only(
            top: level <= 2 ? FuzzSpace.xl + FuzzSpace.sm : FuzzSpace.lg,
            bottom: FuzzSpace.sm,
          ),
          child: Text.rich(
            _spans(runs, style, fuzz),
            semanticsIdentifier: 'help-heading-$slug',
          ),
        );
      case GuideParagraph(:final runs):
        return Padding(
          padding: const EdgeInsets.only(bottom: FuzzSpace.md),
          child: Text.rich(_spans(runs, body, fuzz)),
        );
      case GuideList(:final ordered, :final start, :final items):
        return Padding(
          padding: const EdgeInsets.only(bottom: FuzzSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < items.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: FuzzSpace.xs),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 22,
                        child: Text(
                          ordered ? '${start + i}.' : '•',
                          style: body.copyWith(color: fuzz.textSecondary),
                        ),
                      ),
                      Expanded(child: Text.rich(_spans(items[i], body, fuzz))),
                    ],
                  ),
                ),
            ],
          ),
        );
      case GuideQuote(:final paragraphs):
        return Container(
          margin: const EdgeInsets.only(bottom: FuzzSpace.md),
          padding: const EdgeInsets.fromLTRB(
            FuzzSpace.md,
            FuzzSpace.sm,
            FuzzSpace.md,
            FuzzSpace.sm,
          ),
          decoration: BoxDecoration(
            color: fuzz.accentBg,
            borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < paragraphs.length; i++)
                Padding(
                  padding: EdgeInsets.only(
                    bottom: i == paragraphs.length - 1 ? 0 : FuzzSpace.sm,
                  ),
                  child: Text.rich(_spans(paragraphs[i], body, fuzz)),
                ),
            ],
          ),
        );
      case GuideCode(:final text):
        return Container(
          margin: const EdgeInsets.only(bottom: FuzzSpace.md),
          padding: const EdgeInsets.all(FuzzSpace.md),
          decoration: BoxDecoration(
            color: fuzz.surface2,
            border: Border.all(color: fuzz.border),
            borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Text(
              text,
              style: FuzzText.mono.copyWith(color: fuzz.textPrimary),
            ),
          ),
        );
      case GuideImage(:final alt, :final src):
        return Padding(
          padding: const EdgeInsets.only(bottom: FuzzSpace.md),
          child: Semantics(
            label: alt,
            image: true,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: fuzz.border),
                borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
              ),
              child: ClipRRect(
                borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
                child: AspectRatio(
                  aspectRatio: widget.imageSizes[src]?.aspectRatio ?? 1.6,
                  child: Image.asset(
                    guideImageAsset(src),
                    fit: BoxFit.fill,
                    errorBuilder: (_, _, _) => Padding(
                      padding: const EdgeInsets.all(FuzzSpace.md),
                      child: Text(
                        alt,
                        style: FuzzText.caption.copyWith(color: fuzz.textMuted),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
    }
  }

  TextSpan _spans(List<GuideRun> runs, TextStyle base, FuzzColors fuzz) {
    return TextSpan(
      style: base,
      children: [for (final r in runs) _span(r, base, fuzz)],
    );
  }

  InlineSpan _span(GuideRun r, TextStyle base, FuzzColors fuzz) {
    var style = base;
    if (r.code) {
      style = FuzzText.mono.copyWith(
        fontSize: (base.fontSize ?? 13) - 0.5,
        color: base.color,
        backgroundColor: fuzz.surface0,
      );
    }
    if (r.strong) style = style.copyWith(fontWeight: FontWeight.w600);
    if (r.em) style = style.copyWith(fontStyle: FontStyle.italic);
    TapGestureRecognizer? tap;
    final href = r.href;
    if (href != null) {
      style = style.copyWith(
        color: fuzz.accentText,
        decoration: TextDecoration.underline,
        decorationColor: fuzz.accentText.withValues(alpha: 0.5),
      );
      tap = TapGestureRecognizer()..onTap = () => _follow(href);
      _recognizers.add(tap);
    }
    return TextSpan(
      text: r.text,
      style: style,
      recognizer: tap,
      mouseCursor: href != null ? SystemMouseCursors.click : null,
    );
  }
}

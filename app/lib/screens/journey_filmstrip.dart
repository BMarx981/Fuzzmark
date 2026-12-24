import 'package:flutter/material.dart';

import '../api/client.dart';
import '../state/journey.dart';
import '../theme/fuzzmark_tokens.dart';
import 'page_thumb.dart';
import 'project_sidebar.dart';

/// The scan's page at [url], the part after `#` and a slash at the end aside.
ScannedPage? scannedPageAt(PagesByUrl pages, String url) {
  final hash = url.indexOf('#');
  final plain = hash < 0 ? url : url.substring(0, hash);
  final other = plain.endsWith('/') ? plain.substring(0, plain.length - 1) : '$plain/';
  return pages[plain] ?? pages[other];
}

/// A journey as the pages it goes through, in a row joined by arrows. The
/// last card can say the walk is [here]; [trailing] follows it.
class JourneyFilmstrip extends StatefulWidget {
  const JourneyFilmstrip({
    super.key,
    required this.pages,
    required this.selected,
    required this.onSelect,
    required this.scanned,
    required this.trailing,
    this.here,
    this.compact = false,
  });

  final List<JourneyPage> pages;
  final int selected;
  final ValueChanged<JourneyPage> onSelect;
  final PagesByUrl scanned;
  final Widget trailing;

  /// What the last card's badge says, such as "You are here".
  final String? here;

  /// Less of each picture, for a low window.
  final bool compact;

  static double heightOf({required bool compact}) => compact ? 184 : 222;

  @override
  State<JourneyFilmstrip> createState() => _JourneyFilmstripState();
}

class _JourneyFilmstripState extends State<JourneyFilmstrip> {
  final _scroll = ScrollController();

  @override
  void didUpdateWidget(JourneyFilmstrip old) {
    super.didUpdateWidget(old);
    final last = widget.pages.length - 1;
    if (widget.pages.length > old.pages.length && widget.selected == last) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Scrollbar(
      controller: _scroll,
      child: SingleChildScrollView(
        key: const Key('filmstrip'),
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.only(bottom: FuzzSpace.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, page) in widget.pages.indexed) ...[
              if (i > 0)
                SizedBox(
                  width: 28,
                  child: Icon(Icons.arrow_forward, size: 16, color: c.textMuted),
                ),
              _PageCard(
                key: ValueKey('journey-page-${i + 1}'),
                page: page,
                number: i + 1,
                selected: i == widget.selected,
                onTap: () => widget.onSelect(page),
                scanned: scannedPageAt(widget.scanned, page.url),
                here: i == widget.pages.length - 1 ? widget.here : null,
                compact: widget.compact,
              ),
            ],
            const SizedBox(width: FuzzSpace.md),
            Center(child: widget.trailing),
          ],
        ),
      ),
    );
  }
}

class _PageCard extends StatelessWidget {
  const _PageCard({
    super.key,
    required this.page,
    required this.number,
    required this.selected,
    required this.onTap,
    required this.scanned,
    required this.here,
    required this.compact,
  });

  final JourneyPage page;
  final int number;
  final bool selected;
  final VoidCallback onTap;
  final ScannedPage? scanned;
  final String? here;
  final bool compact;

  static const _width = 172.0;
  static const _picture = (_width - 2) * 9 / 16;
  static const _low = 58.0;

  /// Decoded larger than it shows: a walk's screenshot is as wide as the
  /// browser's window, and shrinking it all the way while decoding leaves
  /// its text jagged.
  static const _decode = 640.0;

  /// How many steps a card names; with more, how many it leaves out.
  static const _labels = 3;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final shown = page.shown;
    final path = pathOf(page.url);
    final title = shown != null && shown.title.isNotEmpty ? shown.title : scanned?.label ?? path;
    final (icon, reached) = switch (page.arrival.kind) {
      _ when page.isStart => (Icons.flag_outlined, 'Start'),
      'visit' => (Icons.link, 'Go to'),
      _ => (Icons.ads_click, shortStep(page.arrival)),
    };
    final failed = page.status == JourneyStepStatus.failed;
    final waiting = page.status == JourneyStepStatus.notRun;
    final steps = page.steps;
    final cut = steps.length > _labels;
    return Semantics(
      button: true,
      selected: selected,
      label: 'Page $number, $title, $reached',
      child: SizedBox(
        width: _width,
        child: Material(
          color: selected ? c.accentBg : c.surface2,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
            side: BorderSide(
              color: failed ? c.dangerText : selected ? c.accentFill : c.border,
              width: failed || selected ? 2 : 0.5,
            ),
          ),
          child: InkWell(
            onTap: onTap,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: compact ? _low : _picture,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ClipRect(
                        child: OverflowBox(
                          alignment: Alignment.topCenter,
                          minHeight: _picture,
                          maxHeight: _picture,
                          child: Opacity(
                            opacity: waiting ? 0.5 : 1,
                            child: PageThumb(
                              picture: shown == null
                                  ? scanned?.picture
                                  : PagePicture(path: shown.screenshot, at: 0),
                              icon: placeholderIcon(scanned),
                              decodeWidth: _decode,
                              radius: 0,
                              framed: false,
                            ),
                          ),
                        ),
                      ),
                      if (here case final here?)
                        Align(
                          alignment: Alignment.bottomLeft,
                          child: Container(
                            key: ValueKey('here-$path'),
                            margin: const EdgeInsets.all(6),
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: c.accentFill,
                              borderRadius: const BorderRadius.all(FuzzSpace.pillRadius),
                            ),
                            child: Text(here, style: FuzzText.caption.copyWith(color: c.onAccent)),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: FuzzText.label.copyWith(color: c.textPrimary)),
                        Text(path,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: FuzzText.mono.copyWith(color: c.textSecondary, fontSize: 11)),
                        _line(context, icon, reached, c.textSecondary),
                        const SizedBox(height: 2),
                        for (final (i, s) in steps.indexed)
                          if (!cut || i == 0 || i == steps.length - 1)
                            Tooltip(
                              message: describeStep(s),
                              waitDuration: const Duration(milliseconds: 300),
                              child: _line(
                                context,
                                _stepIcon(s),
                                shortStep(s),
                                s.status == JourneyStepStatus.failed ? c.dangerText : c.textMuted,
                              ),
                            )
                          else if (i == 1)
                            _line(context, Icons.more_horiz, '${steps.length - 2} more steps', c.textMuted),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static IconData _stepIcon(JourneyStep s) => switch (s.kind) {
        _ when s.status == JourneyStepStatus.failed => Icons.error_outline,
        _ when s.opened != null => Icons.arrow_forward,
        'capture' => Icons.photo_camera_outlined,
        'expect' => Icons.text_fields,
        'wait' => Icons.hourglass_empty,
        'scroll' => Icons.vertical_align_bottom,
        'fill' => Icons.edit_outlined,
        'interact' when s.step['action'] != 'click' => Icons.check_box_outlined,
        _ => Icons.ads_click,
      };

  Widget _line(BuildContext context, IconData icon, String text, Color color) => Row(
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Expanded(
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: FuzzText.caption.copyWith(color: color)),
          ),
        ],
      );
}

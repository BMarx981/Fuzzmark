import 'package:flutter/gestures.dart';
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
///
/// The first card of a group the journey goes to by its address moves the
/// group: dragged to a gap between groups, or with its arrows, which the
/// keyboard reaches. A card reached by a click shows a lock, and dragging a
/// card that can't move says why.
class JourneyFilmstrip extends StatefulWidget {
  const JourneyFilmstrip({
    super.key,
    required this.groups,
    required this.selected,
    required this.onSelect,
    required this.scanned,
    required this.trailing,
    this.onMoveGroup,
    this.onStays,
    this.here,
    this.compact = false,
  });

  final List<JourneyGroup> groups;
  final int selected;
  final ValueChanged<JourneyPage> onSelect;
  final PagesByUrl scanned;
  final Widget trailing;

  /// Moves the group at `from` so it becomes the group at `to`; null while
  /// nothing can move.
  final void Function(int from, int to)? onMoveGroup;

  /// Says why a card someone tried to drag stays where it is.
  final ValueChanged<String>? onStays;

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

  /// The group being dragged, while it is.
  int? _dragging;

  /// Each movable group's arrows, by the step that opens its first page, so
  /// the keyboard stays on a group's arrow after it moves.
  final _earlier = <JourneyStep, FocusNode>{};
  final _later = <JourneyStep, FocusNode>{};

  /// The arrow to give the keyboard back to once the group can move again,
  /// and the other one, for when the group has reached an end.
  (FocusNode, FocusNode)? _refocus;

  /// Whether any group has another to change places with: the start's stays
  /// first. Without one the cards show no arrows and no locks.
  bool get _movable => widget.groups.length > 2;

  int get _pageCount => widget.groups.fold(0, (n, g) => n + g.pages.length);

  @override
  void didUpdateWidget(JourneyFilmstrip old) {
    super.didUpdateWidget(old);
    final last = _pageCount - 1;
    final before = old.groups.fold(0, (n, g) => n + g.pages.length);
    if (_pageCount > before && widget.selected == last) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      });
    }
    final firsts = {for (final g in widget.groups) g.pages.first.arrival};
    for (final nodes in [_earlier, _later]) {
      nodes.removeWhere((step, node) {
        if (firsts.contains(step)) return false;
        node.dispose();
        return true;
      });
    }
    if (_refocus case (final node, final other) when widget.onMoveGroup != null) {
      _refocus = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        (node.canRequestFocus ? node : other).requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    for (final node in [..._earlier.values, ..._later.values]) {
      node.dispose();
    }
    super.dispose();
  }

  /// Moves group [from] by the arrow [node], and keeps the keyboard on it,
  /// or on [other] when [node] can't go further.
  void _step(int from, int to, FocusNode node, FocusNode other) {
    _refocus = (node, other);
    widget.onMoveGroup?.call(from, to);
  }

  /// Where a group dragged from [from] would go if dropped in the gap before
  /// group [gap], or null when that leaves it where it is.
  static int? _target(int from, int gap) {
    final to = gap > from ? gap - 1 : gap;
    return to == from || to < 1 ? null : to;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final groups = widget.groups;
    final total = _pageCount;
    final children = <Widget>[];
    var n = 0;
    for (final (g, group) in groups.indexed) {
      for (final (p, page) in group.pages.indexed) {
        n++;
        if (n > 1) {
          children.add(p == 0
              ? _gap(context, g)
              : SizedBox(width: 28, child: Icon(Icons.arrow_forward, size: 16, color: c.textMuted)));
        }
        final first = p == 0 && !group.isStart;
        final why = whyPageStays(page, n);
        Widget card({Key? key}) => _PageCard(
              key: key,
              page: page,
              number: n,
              selected: n - 1 == widget.selected,
              onTap: () => widget.onSelect(page),
              scanned: scannedPageAt(widget.scanned, page.url),
              here: n == total ? widget.here : null,
              compact: widget.compact,
              lock: p > 0 && _movable ? why : null,
              moves: first && _movable ? _arrows(context, g, group, n) : null,
              grab: first && _movable && widget.onMoveGroup != null,
            );
        final key = ValueKey('journey-page-$n');
        if (first && _movable && widget.onMoveGroup != null) {
          children.add(Draggable<int>(
            key: ObjectKey(page.arrival),
            data: g,
            onDragStarted: () => setState(() => _dragging = g),
            onDragEnd: (_) => setState(() => _dragging = null),
            feedback: Material(
              color: Colors.transparent,
              elevation: 6,
              borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
              child: SizedBox(
                height: JourneyFilmstrip.heightOf(compact: widget.compact) - FuzzSpace.md,
                child: card(),
              ),
            ),
            childWhenDragging: Opacity(opacity: 0.35, child: card(key: key)),
            child: card(key: key),
          ));
        } else {
          children.add(GestureDetector(
            key: ObjectKey(page.arrival),
            supportedDevices: const {
              PointerDeviceKind.mouse,
              PointerDeviceKind.touch,
              PointerDeviceKind.stylus,
            },
            onPanStart: why == null || widget.onStays == null ? null : (_) => widget.onStays!(why),
            child: card(key: key),
          ));
        }
      }
    }
    children.add(_gap(context, groups.length));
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
            ...children,
            const SizedBox(width: FuzzSpace.md),
            Center(child: widget.trailing),
          ],
        ),
      ),
    );
  }

  /// The arrow before group [gap], or after the last group when [gap] is
  /// past it; while a group is dragged, a place to drop it where that moves it.
  Widget _gap(BuildContext context, int gap) {
    final c = context.fuzz;
    final end = gap == widget.groups.length;
    final dragging = _dragging;
    final to = dragging == null ? null : _target(dragging, gap);
    if (to == null) {
      if (end) return const SizedBox.shrink();
      return SizedBox(width: 28, child: Icon(Icons.arrow_forward, size: 16, color: c.textMuted));
    }
    return DragTarget<int>(
      key: ValueKey('gap-$gap'),
      onWillAcceptWithDetails: (d) => _target(d.data, gap) != null,
      onAcceptWithDetails: (d) => widget.onMoveGroup?.call(d.data, _target(d.data, gap)!),
      builder: (context, candidates, _) {
        final over = candidates.isNotEmpty;
        return Semantics(
          label: 'Drop here',
          child: Container(
            width: 44,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(
              color: over ? c.accentBg : null,
              borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
              border: Border.all(color: c.accentFill, width: over ? 2 : 1),
            ),
            child: Center(child: Container(width: 3, height: 48, color: c.accentFill)),
          ),
        );
      },
    );
  }

  /// The arrows that move group [g], whose first page is page [number].
  Widget _arrows(BuildContext context, int g, JourneyGroup group, int number) {
    final c = context.fuzz;
    final arrival = group.pages.first.arrival;
    final earlier = _earlier.putIfAbsent(arrival, FocusNode.new);
    final later = _later.putIfAbsent(arrival, FocusNode.new);
    final move = widget.onMoveGroup;
    final what = group.pages.length == 1 ? 'this page' : 'these ${group.pages.length} pages';
    Widget arrow(String key, IconData icon, String tip, FocusNode node, FocusNode other, int? to) =>
        IconButton(
          key: ValueKey('$key-$number'),
          focusNode: node,
          tooltip: tip,
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 26, height: 26),
          iconSize: 16,
          color: c.textPrimary,
          onPressed: move == null || to == null ? null : () => _step(g, to, node, other),
          icon: Icon(icon),
        );
    return Container(
      decoration: BoxDecoration(
        color: c.surface2.withValues(alpha: 0.92),
        borderRadius: const BorderRadius.all(FuzzSpace.pillRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          arrow(
              'move-earlier',
              Icons.chevron_left,
              g > 1 ? 'Move $what earlier' : 'Can\'t go earlier: the start stays first',
              earlier,
              later,
              g > 1 ? g - 1 : null),
          arrow(
              'move-later',
              Icons.chevron_right,
              g < widget.groups.length - 1 ? 'Move $what later' : 'Already at the end',
              later,
              earlier,
              g < widget.groups.length - 1 ? g + 1 : null),
        ],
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
    this.lock,
    this.moves,
    this.grab = false,
  });

  final JourneyPage page;
  final int number;
  final bool selected;
  final VoidCallback onTap;
  final ScannedPage? scanned;
  final String? here;
  final bool compact;

  /// Why the page stays after the one before it, shown on a lock.
  final String? lock;

  /// The arrows that move the group this page starts.
  final Widget? moves;

  /// Whether the card can be dragged now.
  final bool grab;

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
      label: 'Page $number, $title, $reached${lock == null ? '' : '. $lock'}',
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
            mouseCursor: grab ? SystemMouseCursors.grab : null,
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
                      Align(
                        alignment: Alignment.topLeft,
                        child: Container(
                          key: ValueKey('page-number-$number'),
                          margin: const EdgeInsets.all(6),
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: c.surface2.withValues(alpha: 0.92),
                            borderRadius: const BorderRadius.all(FuzzSpace.pillRadius),
                            border: Border.all(color: c.border, width: 0.5),
                          ),
                          child: ExcludeSemantics(
                            child: Text('$number',
                                style: FuzzText.caption
                                    .copyWith(color: c.textPrimary, fontWeight: FontWeight.w500)),
                          ),
                        ),
                      ),
                      if (moves case final moves?)
                        Align(
                          alignment: Alignment.topRight,
                          child: Padding(padding: const EdgeInsets.all(4), child: moves),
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
                        _line(
                          context,
                          icon,
                          reached,
                          c.textSecondary,
                          trailing: switch (lock) {
                            final lock? => Tooltip(
                                message: lock,
                                child: Icon(Icons.lock_outline,
                                    key: ValueKey('lock-$number'), size: 12, color: c.textMuted),
                              ),
                            null => null,
                          },
                        ),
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

  Widget _line(BuildContext context, IconData icon, String text, Color color, {Widget? trailing}) =>
      Row(
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Expanded(
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: FuzzText.caption.copyWith(color: color)),
          ),
          ?trailing,
        ],
      );
}

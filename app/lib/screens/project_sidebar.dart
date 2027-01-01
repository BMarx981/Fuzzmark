import 'dart:async';

import 'package:flutter/material.dart';

import '../state/scan_controller.dart';
import '../theme/fuzzmark_tokens.dart';

/// The project's sections, in the sidebar's order.
enum FrameSection {
  overview('Overview', Icons.dashboard_outlined),
  pages('Pages', Icons.web_asset_outlined),
  tests('Tests', Icons.checklist_outlined),
  journeys('Journeys', Icons.route_outlined),
  runs('Runs', Icons.history),
  settings('Settings', Icons.settings_outlined);

  const FrameSection(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// How long ago [then] was, in words.
String agoLabel(DateTime then, DateTime now) {
  String some(int n, String unit) => n == 1 ? '1 $unit ago' : '$n ${unit}s ago';
  final gone = now.difference(then);
  if (gone.inMinutes < 1) return 'just now';
  if (gone.inHours < 1) return some(gone.inMinutes, 'minute');
  if (gone.inDays < 1) return some(gone.inHours, 'hour');
  return some(gone.inDays, 'day');
}

String pagesLabel(int n) => n == 1 ? '1 page' : '$n pages';

/// The project's sections with their counts, and the scan at the foot.
/// Shrunk, it shows icons with their names in tooltips.
class ProjectSidebar extends StatelessWidget {
  const ProjectSidebar({
    super.key,
    required this.shrunk,
    required this.current,
    required this.counts,
    required this.attention,
    required this.wentWrong,
    required this.onSelect,
    required this.onToggle,
    required this.scanBox,
  });

  static const wideWidth = 224.0;
  static const shrunkWidth = 60.0;

  final bool shrunk;
  final FrameSection current;

  /// How many each section holds; a section left out shows no count.
  final Map<FrameSection, int> counts;

  /// How many tests' latest runs have something to look at.
  final int attention;

  /// Whether any of those went wrong: the mark is red then, and amber when
  /// there are only captures to review.
  final bool wentWrong;
  final ValueChanged<FrameSection> onSelect;
  final VoidCallback onToggle;
  final Widget scanBox;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Container(
      key: const Key('sidebar'),
      width: shrunk ? shrunkWidth : wideWidth,
      decoration: BoxDecoration(
        color: c.surface1,
        border: Border(right: BorderSide(color: c.border, width: 0.5)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.all(FuzzSpace.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: shrunk ? Alignment.center : Alignment.centerRight,
                child: IconButton(
                  key: const Key('sidebar-toggle'),
                  tooltip: shrunk ? 'Widen the sidebar' : 'Shrink the sidebar',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(shrunk ? Icons.chevron_right : Icons.chevron_left),
                  onPressed: onToggle,
                ),
              ),
              const SizedBox(height: FuzzSpace.xs),
              for (final s in FrameSection.values)
                _SectionRow(
                  section: s,
                  shrunk: shrunk,
                  selected: s == current,
                  count: counts[s],
                  attention: s == FrameSection.runs ? attention : 0,
                  wentWrong: wentWrong,
                  onTap: () => onSelect(s),
                ),
              const Spacer(),
              scanBox,
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionRow extends StatelessWidget {
  const _SectionRow({
    required this.section,
    required this.shrunk,
    required this.selected,
    required this.count,
    required this.attention,
    required this.wentWrong,
    required this.onTap,
  });

  final FrameSection section;
  final bool shrunk;
  final bool selected;
  final int? count;
  final int attention;
  final bool wentWrong;
  final VoidCallback onTap;

  String get _tooltip => [
        count == null ? section.label : '${section.label} ($count)',
        if (attention > 0) '$attention to check',
      ].join(', ');

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final color = selected ? c.accentText : c.textSecondary;
    final icon = Icon(section.icon, size: 18, color: color);
    final row = InkWell(
      key: Key('nav-${section.name}'),
      onTap: onTap,
      borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
      child: Ink(
        height: 38,
        padding: EdgeInsets.symmetric(horizontal: shrunk ? 0 : FuzzSpace.md),
        decoration: BoxDecoration(
          color: selected ? c.accentBg : null,
          borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
        ),
        child: shrunk
            ? Center(
                child: Badge(
                  key: attention > 0 ? const Key('runs-badge') : null,
                  isLabelVisible: attention > 0,
                  smallSize: 8,
                  backgroundColor: wentWrong ? c.dangerFill : c.warningText,
                  child: icon,
                ),
              )
            : Row(
                children: [
                  icon,
                  const SizedBox(width: FuzzSpace.md),
                  Expanded(
                    child: Text(
                      section.label,
                      overflow: TextOverflow.ellipsis,
                      style: FuzzText.heading.copyWith(color: color),
                    ),
                  ),
                  if (attention > 0)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 110),
                      child: Container(
                        key: const Key('runs-badge'),
                        margin: const EdgeInsets.only(right: FuzzSpace.sm),
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                        decoration: BoxDecoration(
                          color: wentWrong ? c.dangerBg : c.warningBg,
                          borderRadius: const BorderRadius.all(FuzzSpace.pillRadius),
                        ),
                        child: Text(
                          '$attention to check',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: FuzzText.caption
                              .copyWith(
                                  color: wentWrong ? c.dangerText : c.warningText,
                                  fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  if (count case final n?)
                    Text(
                      '$n',
                      key: Key('count-${section.name}'),
                      style: FuzzText.caption.copyWith(color: c.textMuted),
                    ),
                ],
              ),
      ),
    );
    return Semantics(
      button: true,
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: shrunk ? Tooltip(message: _tooltip, child: row) : row,
      ),
    );
  }
}

/// The sidebar's foot: when the site was last scanned and Re-scan, or a
/// running scan's progress and Stop.
class ScanBox extends StatefulWidget {
  const ScanBox({
    super.key,
    required this.shrunk,
    required this.state,
    required this.hasScan,
    required this.scannedAt,
    required this.pageCount,
    required this.onScan,
    required this.onStop,
  });

  final bool shrunk;
  final ScanState state;
  final bool hasScan;
  final DateTime? scannedAt;
  final int? pageCount;
  final VoidCallback onScan;
  final VoidCallback onStop;

  @override
  State<ScanBox> createState() => _ScanBoxState();
}

class _ScanBoxState extends State<ScanBox> {
  /// Keeps "5 minutes ago" true while the screen stays open.
  late final Timer _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(minutes: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  String get _last {
    if (!widget.hasScan) return 'Not scanned yet';
    return [
      switch (widget.scannedAt) {
        null => 'Scanned',
        final at => 'Scanned ${agoLabel(at, DateTime.now())}',
      },
      if (widget.pageCount case final n?) pagesLabel(n),
    ].join(' · ');
  }

  /// What a scan is doing, or how one that didn't finish ended; null when
  /// there is only the last scan to speak of.
  String? get _status {
    final state = widget.state;
    final found = state.pagesFound.length;
    final most = state.maxPages > 0 ? ', ${state.maxPages} at most' : '';
    return switch (state.phase) {
      ScanPhase.starting || ScanPhase.running when state.addingUrl != null =>
        'Adding ${pathOf(state.addingUrl!)}…',
      ScanPhase.starting => 'Starting the scan…',
      ScanPhase.running => 'Scanning… ${pagesLabel(found)} found$most',
      ScanPhase.cancelled when found == 0 => 'Scan stopped before it found a page.',
      ScanPhase.cancelled => 'Scan stopped: '
          '${found == 1 ? 'the page it found is kept' : 'the $found pages it found are kept'}. '
          'Re-scan for the rest.',
      ScanPhase.error => 'The scan failed.',
      _ => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final busy = widget.state.isBusy;
    final failed = widget.state.phase == ScanPhase.error;
    final stop = widget.state.handle == null ? null : widget.onStop;
    final scanLabel = widget.hasScan ? 'Re-scan' : 'Scan';
    final text = _status ?? _last;
    if (widget.shrunk) {
      return Center(
        child: busy
            ? Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox(
                    width: 30,
                    height: 30,
                    child: CircularProgressIndicator(strokeWidth: 2, color: c.accentFill),
                  ),
                  IconButton(
                    key: const Key('scan-stop'),
                    tooltip: '$text. Stop',
                    icon: const Icon(Icons.stop),
                    onPressed: stop,
                  ),
                ],
              )
            : IconButton(
                key: const Key('scan-open'),
                tooltip: '$scanLabel. $text',
                icon: Icon(Icons.travel_explore, color: failed ? c.dangerText : null),
                onPressed: widget.onScan,
              ),
      );
    }
    return Container(
      padding: const EdgeInsets.all(FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            text,
            key: Key(_status == null ? 'scan-last' : 'scan-status'),
            style: FuzzText.caption.copyWith(color: failed ? c.dangerText : c.textMuted),
          ),
          const SizedBox(height: FuzzSpace.sm),
          if (busy) ...[
            LinearProgressIndicator(
              minHeight: 3,
              backgroundColor: c.surface1,
              valueColor: AlwaysStoppedAnimation(c.accentFill),
            ),
            const SizedBox(height: FuzzSpace.sm),
            OutlinedButton.icon(
              key: const Key('scan-stop'),
              onPressed: stop,
              icon: const Icon(Icons.stop_circle_outlined),
              label: const Text('Stop'),
            ),
          ] else
            OutlinedButton.icon(
              key: const Key('scan-open'),
              onPressed: widget.onScan,
              icon: const Icon(Icons.travel_explore),
              label: Text(scanLabel),
            ),
        ],
      ),
    );
  }
}

/// The path and query of [url], as the page tree names a page.
String pathOf(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return url;
  final path = uri.path.isEmpty ? '/' : uri.path;
  return uri.hasQuery ? '$path?${uri.query}' : path;
}

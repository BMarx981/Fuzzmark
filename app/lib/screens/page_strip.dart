import 'dart:io';

import 'package:flutter/material.dart';

import '../api/client.dart';
import '../theme/fuzzmark_tokens.dart';
import 'findings_panel.dart';

/// A flow that crossed pages, as its captures in step order with their
/// verdicts; when it stopped, the stop comes last with the page it stopped
/// on. One strip per viewport.
class PageStripsPanel extends StatelessWidget {
  const PageStripsPanel({super.key, required this.strips});

  final List<PageStrip> strips;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Pages', style: FuzzText.heading.copyWith(color: c.textPrimary)),
          for (final strip in strips) ...[
            if (strip.viewport case final viewport?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(viewport, style: FuzzText.label.copyWith(color: c.textMuted)),
              ),
            const SizedBox(height: FuzzSpace.sm),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final (i, item) in strip.items.indexed) ...[
                    if (i > 0)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 60, 6, 0),
                        child: Icon(item.isStop ? Icons.close : Icons.arrow_forward,
                            size: 18, color: item.isStop ? c.dangerText : c.textMuted),
                      ),
                    _StripCard(item: item),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A URL's path and query, without its scheme and host.
String pathOf(String? url) {
  if (url == null || url.isEmpty) return '';
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.hasScheme) return url;
  final path = uri.path.isEmpty ? '/' : uri.path;
  return uri.hasQuery ? '$path?${uri.query}' : path;
}

class _StripCard extends StatelessWidget {
  const _StripCard({required this.item});

  final PageStripItem item;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final path = item.imagePath;
    final picture = SizedBox(
      width: 200,
      height: 130,
      child: path == null
          ? Center(child: Text('no screenshot', style: FuzzText.caption.copyWith(color: c.textMuted)))
          : Image.file(
              File(path),
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              errorBuilder: (_, _, _) => ColoredBox(color: c.surface1),
            ),
    );
    return SizedBox(
      width: 200,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('step ${item.stepIndex}  ${pathOf(item.url)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: FuzzText.caption.copyWith(color: c.textSecondary)),
          const SizedBox(height: 4),
          DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
              border: Border.all(
                color: item.isStop ? c.dangerText : c.border,
                width: item.isStop ? 2 : 0.5,
              ),
            ),
            child: ClipRRect(borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius), child: picture),
          ),
          const SizedBox(height: 4),
          if (item.isStop) ...[
            Text('Stopped: ${stopReasonLabel(item.reason ?? '')}',
                style: FuzzText.caption.copyWith(color: c.dangerText)),
            if (path != null)
              TextButton(
                style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                onPressed: () => showStoppedPage(context, path,
                    title: 'Step ${item.stepIndex} stopped on ${pathOf(item.url)}'),
                child: const Text('See the page it stopped on'),
              ),
          ] else
            Row(
              children: [
                Flexible(
                  child: Text(item.name ?? '',
                      overflow: TextOverflow.ellipsis,
                      style: FuzzText.mono.copyWith(color: c.textPrimary, fontSize: 12)),
                ),
                if (item.verdict case final verdict?) ...[
                  const SizedBox(width: 6),
                  _verdictBadge(context, verdict),
                ],
              ],
            ),
        ],
      ),
    );
  }
}

Widget _verdictBadge(BuildContext context, String verdict) {
  final c = context.fuzz;
  final (bg, fg) = switch (verdict) {
    'pass' => (c.successBg, c.successText),
    'size-shift' || 'content-change' => (c.warningBg, c.warningText),
    'layout-break' || 'error' => (c.dangerBg, c.dangerText),
    _ => (c.surface1, c.textMuted),
  };
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(color: bg, borderRadius: const BorderRadius.all(FuzzSpace.controlRadius)),
    child: Text(verdict, style: FuzzText.caption.copyWith(color: fg, fontWeight: FontWeight.w500)),
  );
}

/// Shows the page a run stopped on. It is never compared or approved.
Future<void> showStoppedPage(BuildContext context, String path, {required String title}) =>
    showDialog<void>(
      context: context,
      builder: (context) {
        final c = context.fuzz;
        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 900,
            height: 600,
            child: SingleChildScrollView(
              child: Image.file(
                File(path),
                fit: BoxFit.fitWidth,
                errorBuilder: (_, _, _) => Text('Screenshot not available',
                    style: FuzzText.body.copyWith(color: c.dangerText)),
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
          ],
        );
      },
    );

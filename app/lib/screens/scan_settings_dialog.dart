import 'package:flutter/material.dart';

import '../api/client.dart';
import '../theme/fuzzmark_tokens.dart';

/// What to scan: the address to start from and the crawl limits.
class ScanRequest {
  const ScanRequest({required this.baseUrl, this.bounds = const CrawlBoundsRequest()});

  final String baseUrl;
  final CrawlBoundsRequest bounds;
}

/// Scan settings on the project screen: where the scan starts and how far
/// it goes. Pops with the request when the user starts the scan.
class ScanSettingsDialog extends StatefulWidget {
  const ScanSettingsDialog({super.key, required this.initial, this.removedCount = 0});

  final ScanRequest initial;

  /// Pages the user removed, which the scan skips.
  final int removedCount;

  @override
  State<ScanSettingsDialog> createState() => _ScanSettingsDialogState();
}

class _ScanSettingsDialogState extends State<ScanSettingsDialog> {
  late final _baseUrl = TextEditingController(text: widget.initial.baseUrl);
  late final _depth =
      TextEditingController(text: '${widget.initial.bounds.maxDepth}');
  late final _pages =
      TextEditingController(text: '${widget.initial.bounds.maxPages}');
  late final _delay =
      TextEditingController(text: _number(widget.initial.bounds.rateLimit));
  late bool _ignoreRobots = widget.initial.bounds.ignoreRobots;
  late bool _otherHosts = widget.initial.bounds.allowCrossOrigin;
  late bool _sitemap = widget.initial.bounds.useSitemap;
  String? _error;

  static String _number(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : '$v';

  @override
  void dispose() {
    _baseUrl.dispose();
    _depth.dispose();
    _pages.dispose();
    _delay.dispose();
    super.dispose();
  }

  void _start() {
    final url = _baseUrl.text.trim();
    final depth = int.tryParse(_depth.text.trim());
    final pages = int.tryParse(_pages.text.trim());
    final delay = double.tryParse(_delay.text.trim());
    String? error;
    if (!RegExp(r'^https?://[^/\s]', caseSensitive: false).hasMatch(url)) {
      error = 'The start address must begin with http:// or https://.';
    } else if (depth == null || depth < 0) {
      error = 'Link depth must be 0 or more.';
    } else if (pages == null || pages < 1) {
      error = 'Most pages must be 1 or more.';
    } else if (delay == null || delay < 0) {
      error = 'Seconds between pages must be 0 or more.';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.of(context).pop(ScanRequest(
      baseUrl: url,
      bounds: CrawlBoundsRequest(
        maxDepth: depth!,
        maxPages: pages!,
        rateLimit: delay!,
        ignoreRobots: _ignoreRobots,
        allowCrossOrigin: _otherHosts,
        useSitemap: _sitemap,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    Widget numberField(String label, TextEditingController controller, Key key) => Expanded(
          child: TextField(
            key: key,
            controller: controller,
            decoration: InputDecoration(labelText: label, isDense: true),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
        );
    return AlertDialog(
      title: const Text('Scan the site'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const Key('scan-base-url'),
              controller: _baseUrl,
              decoration: const InputDecoration(labelText: 'Start address', isDense: true),
              keyboardType: TextInputType.url,
              autocorrect: false,
              style: FuzzText.mono.copyWith(color: c.textPrimary),
            ),
            const SizedBox(height: 4),
            Text(
              'A changed address is saved to the project when the scan starts.',
              style: FuzzText.caption.copyWith(color: c.textMuted),
            ),
            const SizedBox(height: FuzzSpace.md),
            Row(children: [
              numberField('Link depth', _depth, const Key('scan-depth')),
              const SizedBox(width: FuzzSpace.md),
              numberField('Most pages', _pages, const Key('scan-pages')),
              const SizedBox(width: FuzzSpace.md),
              numberField('Seconds between pages', _delay, const Key('scan-delay')),
            ]),
            const SizedBox(height: FuzzSpace.sm),
            CheckboxListTile(
              key: const Key('scan-ignore-robots'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              value: _ignoreRobots,
              onChanged: (v) => setState(() => _ignoreRobots = v ?? false),
              title: const Text('Ignore robots.txt'),
            ),
            CheckboxListTile(
              key: const Key('scan-other-hosts'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              value: _otherHosts,
              onChanged: (v) => setState(() => _otherHosts = v ?? false),
              title: const Text('Follow links to other hosts'),
            ),
            CheckboxListTile(
              key: const Key('scan-sitemap'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              value: _sitemap,
              onChanged: (v) => setState(() => _sitemap = v ?? false),
              title: const Text('Read the sitemap'),
              subtitle: const Text(
                  'After following links, visit pages the site\'s sitemap lists '
                  'that no link reached, at most 3 per section like /blog/.'),
            ),
            const SizedBox(height: FuzzSpace.sm),
            Text(
              'Pages appear on the project screen as the scan finds them, and '
              'a stopped scan keeps them.'
              '${widget.removedCount > 0 ? ' The ${widget.removedCount == 1 ? 'page' : '${widget.removedCount} pages'} you removed '
                  '${widget.removedCount == 1 ? 'is' : 'are'} skipped.' : ''}',
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
            if (_error case final error?) ...[
              const SizedBox(height: FuzzSpace.sm),
              Text(error, style: FuzzText.caption.copyWith(color: c.dangerText)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          key: const Key('scan-go'),
          onPressed: _start,
          icon: const Icon(Icons.travel_explore, size: 18),
          label: const Text('Scan'),
        ),
      ],
    );
  }
}

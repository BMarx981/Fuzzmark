import 'package:flutter/material.dart';

import '../api/client.dart';
import '../theme/fuzzmark_tokens.dart';
import 'enter_submits.dart';

/// What to scan: the address to start from and the crawl limits.
class ScanRequest {
  const ScanRequest({required this.baseUrl, this.bounds = const CrawlBoundsRequest()});

  final String baseUrl;
  final CrawlBoundsRequest bounds;
}

/// The settings under More settings that differ from the defaults, in
/// words: what the summary line beside it shows. A value that isn't a
/// number yet is left out until it is one.
List<String> scanSettingChanges({
  required int? depth,
  required double? delay,
  required bool ignoreRobots,
  required bool otherHosts,
  required bool sitemap,
  required bool pictures,
}) {
  const d = CrawlBoundsRequest();
  return [
    if (depth != null && depth != d.maxDepth)
      depth == 0 ? 'start page only' : '$depth ${depth == 1 ? 'link' : 'links'} deep',
    if (delay != null && delay != d.rateLimit)
      '${delay == delay.roundToDouble() ? delay.toStringAsFixed(0) : delay} s between pages',
    if (ignoreRobots != d.ignoreRobots) 'ignores robots.txt',
    if (otherHosts != d.allowCrossOrigin) 'follows other hosts',
    if (sitemap != d.useSitemap) 'no sitemap',
    if (pictures != d.pagePictures) 'no page pictures',
  ];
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

class _ScanSettingsDialogState extends State<ScanSettingsDialog> with EnterSubmits<ScanSettingsDialog> {
  late final _baseUrl = TextEditingController(text: widget.initial.baseUrl);
  late final _depth = TextEditingController(text: '${widget.initial.bounds.maxDepth}');
  late final _pages = TextEditingController(text: '${widget.initial.bounds.maxPages}');
  late final _delay = TextEditingController(text: _number(widget.initial.bounds.rateLimit));
  late bool _ignoreRobots = widget.initial.bounds.ignoreRobots;
  late bool _otherHosts = widget.initial.bounds.allowCrossOrigin;
  late bool _sitemap = widget.initial.bounds.useSitemap;
  late bool _pictures = widget.initial.bounds.pagePictures;
  bool _more = false;
  String? _error;

  static String _number(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : '$v';

  @override
  void initState() {
    super.initState();
    _depth.addListener(_changed);
    _delay.addListener(_changed);
  }

  void _changed() => setState(() {});

  void _useDefaults() {
    const d = CrawlBoundsRequest();
    setState(() {
      _depth.text = '${d.maxDepth}';
      _delay.text = _number(d.rateLimit);
      _ignoreRobots = d.ignoreRobots;
      _otherHosts = d.allowCrossOrigin;
      _sitemap = d.useSitemap;
      _pictures = d.pagePictures;
    });
  }

  /// What differs from the defaults among the settings under More
  /// settings, as typed so far.
  List<String> get _changes => scanSettingChanges(
    depth: int.tryParse(_depth.text.trim()),
    delay: double.tryParse(_delay.text.trim()),
    ignoreRobots: _ignoreRobots,
    otherHosts: _otherHosts,
    sitemap: _sitemap,
    pictures: _pictures,
  );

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
    final (String? error, bool underMore) = switch (true) {
      _ when !RegExp(r'^https?://[^/\s]', caseSensitive: false).hasMatch(url) => (
        'The start address must begin with http:// or https://.',
        false,
      ),
      _ when pages == null || pages < 1 => ('Most pages must be 1 or more.', false),
      _ when depth == null || depth < 0 => ('Link depth must be 0 or more.', true),
      _ when delay == null || delay < 0 => ('Seconds between pages must be 0 or more.', true),
      _ => (null, false),
    };
    if (error != null) {
      setState(() {
        _error = error;
        _more = _more || underMore;
      });
      return;
    }
    Navigator.of(context).pop(
      ScanRequest(
        baseUrl: url,
        bounds: CrawlBoundsRequest(
          maxDepth: depth!,
          maxPages: pages!,
          rateLimit: delay!,
          ignoreRobots: _ignoreRobots,
          allowCrossOrigin: _otherHosts,
          useSitemap: _sitemap,
          pagePictures: _pictures,
        ),
      ),
    );
  }

  List<Widget> _moreSettings(
    BuildContext context,
    Widget Function(String, TextEditingController, Key) numberField, {
    required bool changed,
  }) {
    final c = context.fuzz;
    Widget check(Key key, String title, bool value, ValueChanged<bool> onChanged, {String? subtitle}) =>
        CheckboxListTile(
          key: key,
          contentPadding: EdgeInsets.zero,
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          value: value,
          onChanged: (v) => setState(() => onChanged(v ?? false)),
          title: Text(title),
          subtitle: subtitle == null ? null : Text(subtitle),
        );
    return [
      Material(
        key: const Key('scan-more-settings'),
        color: c.surface1,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
          side: BorderSide(color: c.border, width: 0.5),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(FuzzSpace.md, FuzzSpace.md, FuzzSpace.md, FuzzSpace.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: numberField('Link depth', _depth, const Key('scan-depth'))),
                  const SizedBox(width: FuzzSpace.md),
                  Expanded(child: numberField('Seconds between pages', _delay, const Key('scan-delay'))),
                ],
              ),
              const SizedBox(height: FuzzSpace.xs),
              check(
                const Key('scan-ignore-robots'),
                'Ignore robots.txt',
                _ignoreRobots,
                (v) => _ignoreRobots = v,
              ),
              check(
                const Key('scan-other-hosts'),
                'Follow links to other hosts',
                _otherHosts,
                (v) => _otherHosts = v,
              ),
              check(
                const Key('scan-sitemap'),
                'Read the sitemap',
                _sitemap,
                (v) => _sitemap = v,
                subtitle:
                    'After following links, visit pages the site\'s sitemap lists '
                    'that no link reached, at most 3 per section like /blog/.',
              ),
              check(
                const Key('scan-page-pictures'),
                'Page pictures',
                _pictures,
                (v) => _pictures = v,
                subtitle:
                    'Keep a small picture of the top of each page in the project\'s '
                    'folder. Pages behind a login may show account details.',
              ),
              if (changed)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    key: const Key('scan-use-defaults'),
                    onPressed: _useDefaults,
                    child: const Text('Use the defaults'),
                  ),
                ),
            ],
          ),
        ),
      ),
    ];
  }

  @override
  VoidCallback? get onSubmit => _start;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    Widget numberField(String label, TextEditingController controller, Key key) => TextField(
      key: key,
      controller: controller,
      decoration: InputDecoration(labelText: label, isDense: true),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
    );
    final changes = _changes;
    return AlertDialog(
      scrollable: true,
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
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 160, child: numberField('Most pages', _pages, const Key('scan-pages'))),
                const SizedBox(width: FuzzSpace.md),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      'The scan stops after this many pages.',
                      style: FuzzText.caption.copyWith(color: c.textMuted),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: FuzzSpace.sm),
            InkWell(
              key: const Key('scan-more'),
              onTap: () => setState(() => _more = !_more),
              borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Icon(_more ? Icons.expand_less : Icons.expand_more, size: 18, color: c.accentText),
                    const SizedBox(width: 4),
                    Text(
                      'More settings',
                      style: FuzzText.label.copyWith(color: c.accentText, fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(width: FuzzSpace.sm),
                    Expanded(
                      child: Text(
                        changes.isEmpty ? 'all at their defaults' : changes.join(' · '),
                        key: const Key('scan-more-summary'),
                        overflow: TextOverflow.ellipsis,
                        style: FuzzText.caption.copyWith(
                          color: changes.isEmpty ? c.textMuted : c.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_more) ..._moreSettings(context, numberField, changed: changes.isNotEmpty),
            const SizedBox(height: FuzzSpace.sm),
            Text(
              'Pages appear on the project screen as the scan finds them, and '
              'a stopped scan keeps them. These settings are saved with the '
              'project, and the next scan starts with them.'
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
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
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

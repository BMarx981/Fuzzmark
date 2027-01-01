import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/errors.dart';
import '../state/providers.dart';
import '../state/scan_controller.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';
import 'page_thumb.dart';
import 'project_frame.dart';
import 'test_table.dart';

/// One scanned page: its picture, its form fields at a glance, the tests that visit it,
/// and the ways on from here.
class PageScreen extends ConsumerStatefulWidget {
  const PageScreen({
    super.key,
    required this.projectPath,
    required this.page,
    required this.onNewTest,
    required this.onRunTest,
    required this.onOpenTest,
    this.onEditTest,
    this.onStartJourney,
    this.onTestForm,
    this.hasLogin,
    this.onLogIn,
    this.onRescan,
  });

  final String projectPath;

  /// Opens the test builder on a starter test for this page's form. Offered
  /// when the scan counted form fields on the page.
  final VoidCallback? onTestForm;
  final ScannedPage page;
  final VoidCallback onNewTest;
  final ValueChanged<String> onRunTest;

  /// Opens a test's latest result.
  final ValueChanged<String> onOpenTest;

  /// Opens a test in its builder.
  final ValueChanged<String>? onEditTest;

  /// Opens the journey builder with a walk that starts on this page.
  final VoidCallback? onStartJourney;

  /// Whether the project has a saved login now.
  final ValueGetter<bool>? hasLogin;

  /// Logs in to the site; offered on a page the scan met a login on.
  final Future<void> Function()? onLogIn;

  /// Scans the site again, to open the page with a login saved since.
  final VoidCallback? onRescan;

  @override
  ConsumerState<PageScreen> createState() => _PageScreenState();
}

class _PageScreenState extends ConsumerState<PageScreen> {
  static const _pictureWidth = 320.0;

  /// Below this the picture stands above the rest.
  static const _besideWidth = 640.0;

  Future<void> _openInBrowser(ScannedPage page) async {
    final messenger = ScaffoldMessenger.of(context);
    final uri = Uri.tryParse(page.url);
    var opened = false;
    if (uri != null && const {'http', 'https', 'file'}.contains(uri.scheme)) {
      try {
        opened = await ref.read(openUrlProvider)(uri);
      } catch (_) {
        opened = false;
      }
    }
    if (!opened) {
      messenger.showSnackBar(
          SnackBar(content: Text('Could not open ${page.url} in a browser')));
    }
  }

  Future<void> _logIn() async {
    await widget.onLogIn?.call();
    if (mounted) setState(() {});
  }

  /// The way past the login: logging in, or once that is done, a new scan.
  List<Widget> _loginButtons(bool scanning) {
    final why = scanning ? 'Wait for the scan to finish' : null;
    const icon = Icon(Icons.lock_outline, size: 18);
    final logIn = scanning ? null : _logIn;
    if (!_hasLogin) {
      return [
        WhyOff(why,
            child: FilledButton.icon(
                key: const Key('page-log-in'),
                onPressed: logIn,
                icon: icon,
                label: const Text('Log in…'))),
      ];
    }
    return [
      WhyOff(why,
          child: OutlinedButton.icon(
              key: const Key('page-log-in'),
              onPressed: logIn,
              icon: icon,
              label: const Text('Log in again…'))),
      WhyOff(why,
          child: FilledButton.icon(
              key: const Key('page-rescan'),
              onPressed: scanning ? null : widget.onRescan,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Re-scan'))),
    ];
  }

  bool get _hasLogin => widget.hasLogin?.call() ?? false;

  String _about(ScannedPage page) {
    if (page.access == 'login-required') {
      return _hasLogin
          ? 'The last scan saw a login instead of this page. Re-scan to open it '
              'with the saved login. If it still asks for one, log in again.'
          : 'The scan saw a login instead of this page. Log in, then re-scan.';
    }
    if (page.access == 'access-denied') {
      return 'The site refused to show this page to the scan.';
    }
    if (page.error case final error?) {
      return 'The page didn\'t open in the last scan. ${plainError(error)}';
    }
    if (page.status case final status?) {
      return 'The site answered this page with an error ($status) in the last scan.';
    }
    return switch (page.fieldCount) {
      null => 'This scan did not count form fields. Re-scan to see them here.',
      0 => 'No form fields.',
      1 => '1 form field.',
      final n => '$n form fields.',
    };
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    // Read again after a test is saved, so the list below includes it.
    final pages = {
      for (final p in ref.watch(scannedPagesProvider(widget.projectPath)).valueOrNull ??
          const <ScannedPage>[])
        p.url: p,
    };
    final page = pages[widget.page.url] ?? widget.page;
    final testForm = (page.fieldCount ?? 0) > 0 ? widget.onTestForm : null;
    final needsLogin = page.access == 'login-required' && widget.onLogIn != null;
    final scanning = ref.watch(scanControllerProvider(widget.projectPath)).isBusy;
    final onNewTest = widget.onNewTest;
    final onStartJourney = widget.onStartJourney;
    const newTestIcon = Icon(Icons.add, size: 18);
    const newTestLabel = Text('New test');
    final about = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ScreenHeader(title: page.label),
        const SizedBox(height: 2),
        SelectableText(
          page.url,
          style: FuzzText.mono.copyWith(color: c.textSecondary),
        ),
        const SizedBox(height: FuzzSpace.sm),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: () => _openInBrowser(page),
              icon: const Icon(Icons.open_in_new, size: 18),
              label: const Text('Open in browser'),
            ),
            if (onStartJourney != null)
              OutlinedButton.icon(
                onPressed: onStartJourney,
                icon: const Icon(Icons.route, size: 18),
                label: const Text('Start a journey here'),
              ),
            if (testForm != null || needsLogin)
              OutlinedButton.icon(
                  onPressed: onNewTest, icon: newTestIcon, label: newTestLabel),
            if (needsLogin)
              ..._loginButtons(scanning)
            else if (testForm != null)
              FilledButton.icon(
                onPressed: testForm,
                icon: const Icon(Icons.edit_note, size: 18),
                label: const Text('Test this form'),
              )
            else
              FilledButton.icon(
                  onPressed: onNewTest, icon: newTestIcon, label: newTestLabel),
          ],
        ),
        if (testForm != null && !needsLogin) ...[
          const SizedBox(height: FuzzSpace.sm),
          Text(
            '"Test this form" fills in values and variants for you to check. '
            '"New test" starts with nothing filled in.',
            key: const Key('new-or-form'),
            style: FuzzText.caption.copyWith(color: c.textMuted),
          ),
        ],
        const SizedBox(height: FuzzSpace.sm),
        Text(_about(page),
            style: FuzzText.body.copyWith(color: c.textSecondary)),
      ],
    );
    return ReadingScroll(
      children: [
        LayoutBuilder(builder: (context, box) {
          final beside = box.maxWidth >= _besideWidth;
          final picture = PageThumbButton(page: page, width: _pictureWidth);
          return Flex(
            direction: beside ? Axis.horizontal : Axis.vertical,
            mainAxisSize: beside ? MainAxisSize.max : MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              picture,
              const SizedBox(width: FuzzSpace.lg, height: FuzzSpace.md),
              if (beside) Expanded(child: about) else about,
            ],
          );
        }),
        const SizedBox(height: 24),
        if (page.tests.isEmpty)
          FuzzStateCard(
            kind: FuzzStateKind.empty,
            title: 'No tests for this page yet',
            message: testForm != null
                ? '"Test this form" is the quickest way to one.'
                : '"New test" opens the test builder on this page.',
          )
        else ...[
          Text('Tests', style: FuzzText.title.copyWith(color: c.textPrimary)),
          const SizedBox(height: FuzzSpace.sm),
          TestTable(
            tests: page.tests,
            facts: ref.watch(nextUpProvider(widget.projectPath)).valueOrNull?.tests,
            onOpen: widget.onOpenTest,
            onRun: widget.onRunTest,
            onEdit: widget.onEditTest,
            pages: pages,
          ),
        ],
      ],
    );
  }
}

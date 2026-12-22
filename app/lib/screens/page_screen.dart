import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../state/providers.dart';
import '../help/help.dart';
import '../help/help_panel.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';
import 'pages_section.dart';

/// One scanned page: its form fields at a glance, the tests that visit it,
/// and the ways on from here.
class PageScreen extends ConsumerWidget {
  const PageScreen({
    super.key,
    required this.projectPath,
    required this.page,
    required this.onClose,
    required this.onNewTest,
    required this.onRunTest,
    this.onStartJourney,
    this.onTestForm,
  });

  final String projectPath;

  /// Opens the test builder on a starter test for this page's form. Offered
  /// when the scan counted form fields on the page.
  final VoidCallback? onTestForm;
  final ScannedPage page;
  final VoidCallback onClose;
  final VoidCallback onNewTest;
  final ValueChanged<String> onRunTest;

  /// Opens the journey builder with a walk that starts on this page.
  final VoidCallback? onStartJourney;

  Future<void> _openInBrowser(BuildContext context, WidgetRef ref) async {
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

  String _about(ScannedPage page) {
    if (page.access == 'login-required') {
      return 'The scan saw a login instead of this page. Log in from the scan '
          'screen, then re-scan.';
    }
    if (page.access == 'access-denied') {
      return 'The site refused to show this page to the scan.';
    }
    return switch (page.fieldCount) {
      null => 'This scan did not count form fields. Re-scan to see them here.',
      0 => 'No form fields.',
      1 => '1 form field.',
      final n => '$n form fields.',
    };
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.fuzz;
    // Read again after a test is saved, so the list below includes it.
    final page = ref
            .watch(scannedPagesProvider(projectPath))
            .valueOrNull
            ?.where((p) => p.url == this.page.url)
            .firstOrNull ??
        this.page;
    return Scaffold(
      backgroundColor: c.surface0,
      appBar: AppBar(
        backgroundColor: c.surface2,
        foregroundColor: c.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: Border(bottom: BorderSide(color: c.border, width: 0.5)),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: onClose,
        ),
        title: Text(page.label,
            style: FuzzText.title.copyWith(color: c.textPrimary)),
        actions: const [HelpButton(HelpTopic.page), SizedBox(width: 8)],
      ),
      body: SingleChildScrollView(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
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
                        onPressed: () => _openInBrowser(context, ref),
                        icon: const Icon(Icons.open_in_new, size: 18),
                        label: const Text('Open in browser'),
                      ),
                      if (onStartJourney != null)
                        OutlinedButton.icon(
                          onPressed: onStartJourney,
                          icon: const Icon(Icons.route, size: 18),
                          label: const Text('Start a journey here'),
                        ),
                      if (onTestForm != null && (page.fieldCount ?? 0) > 0)
                        FilledButton.tonalIcon(
                          onPressed: onTestForm,
                          icon: const Icon(Icons.edit_note, size: 18),
                          label: const Text('Test this form'),
                        ),
                      FilledButton.icon(
                        onPressed: onNewTest,
                        icon: const Icon(Icons.add),
                        label: const Text('New test'),
                      ),
                    ],
                  ),
                  const SizedBox(height: FuzzSpace.sm),
                  Text(_about(page),
                      style: FuzzText.body.copyWith(color: c.textSecondary)),
                  const SizedBox(height: 24),
                  if (page.tests.isEmpty)
                    const FuzzStateCard(
                      kind: FuzzStateKind.empty,
                      title: 'No tests for this page yet',
                      message: '"New test" opens the test builder on this page.',
                    )
                  else
                    TestsSection(
                        title: 'Tests',
                        tests: page.tests,
                        onRunTest: onRunTest),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

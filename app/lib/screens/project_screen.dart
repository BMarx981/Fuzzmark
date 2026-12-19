import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../state/providers.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';
import 'journey_builder_screen.dart';
import 'page_screen.dart';
import 'pages_section.dart';
import 'run_screen.dart';
import 'scan_screen.dart';
import 'test_builder_screen.dart';

class ProjectScreen extends ConsumerStatefulWidget {
  const ProjectScreen({
    super.key,
    required this.project,
    required this.onClose,
    required this.onSwitchProject,
    this.startScan = false,
  });

  final FuzzmarkProject project;
  final VoidCallback onClose;
  final Future<void> Function(FuzzmarkProject) onSwitchProject;

  /// Opens the scan with the first scan already running, for a project
  /// just made from a URL.
  final bool startScan;

  @override
  ConsumerState<ProjectScreen> createState() => _ProjectScreenState();
}

class _ProjectScreenState extends ConsumerState<ProjectScreen> {
  late FuzzmarkProject _project = widget.project;

  @override
  void initState() {
    super.initState();
    if (widget.startScan) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openScan(autoStart: true);
      });
    }
  }

  /// A scan or a test was saved, so the pages need reading again.
  void _contentUpdated(FuzzmarkProject project) {
    setState(() => _project = project);
    ref.invalidate(scannedPagesProvider(project.path));
    ref.invalidate(journeyIdeasProvider(project.path));
  }

  Future<void> _openScan({bool autoStart = false}) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ScanScreen(
          project: _project,
          autoStart: autoStart,
          onClose: () => Navigator.of(context).pop(),
          onProjectUpdated: _contentUpdated,
          onSwitchProject: widget.onSwitchProject,
        ),
      ),
    );
  }

  Future<void> _openPage(ScannedPage page) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PageScreen(
          projectPath: _project.path,
          page: page,
          onClose: () => Navigator.of(context).pop(),
          onNewTest: () => _openTestBuilder(page: page),
          onRunTest: _openRun,
          onStartJourney: () => _openJourneyBuilder(page: page),
          onTestForm: () => _openTestBuilder(page: page, fromForm: true),
        ),
      ),
    );
  }

  /// Opens the journey builder on [page], on [idea]'s steps, or on the
  /// site's base URL.
  Future<void> _openJourneyBuilder({ScannedPage? page, JourneyIdea? idea}) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => JourneyBuilderScreen(
          project: _project,
          startUrl: idea?.steps.first.url ?? page?.url ?? _project.baseUrl,
          idea: idea,
          onClose: () => Navigator.of(context).pop(),
          onProjectUpdated: _contentUpdated,
          onRunTest: (testPath) => _openRun(testPath, start: true),
          returnLabel: page == null ? 'Back to project' : 'Back to page',
        ),
      ),
    );
  }

  /// Opens the test builder, on [page] when there is one; with [fromForm],
  /// on a starter test for the page's form.
  Future<void> _openTestBuilder({ScannedPage? page, bool fromForm = false}) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TestBuilderScreen(
          project: _project,
          initialPageUrl: page?.url,
          startFromForm: fromForm,
          onClose: () => Navigator.of(context).pop(),
          onProjectUpdated: _contentUpdated,
          onRunTest: (testPath) => _openRun(testPath, start: true),
          returnLabel: page == null ? 'Back to project' : 'Back to page',
        ),
      ),
    );
  }

  Future<void> _editSettings() async {
    final changes = await showDialog<Map<String, String?>>(
      context: context,
      builder: (_) => _SettingsDialog(project: _project),
    );
    if (changes == null || changes.isEmpty || !mounted) return;
    try {
      final updated = await ref.read(apiProvider).updateProjectSettings(
            projectPath: _project.path,
            changes: changes,
          );
      if (!mounted) return;
      setState(() => _project = updated);
    } on EngineApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _editSandboxes() async {
    final api = ref.read(apiProvider);
    final path = _project.path;
    final updated = await showDialog<FuzzmarkProject>(
      context: context,
      builder: (_) => SandboxesDialog(
        initial: _project.vendorSandboxes,
        save: (patterns) => api.updateProjectSettings(
          projectPath: path,
          changes: {'vendor_sandboxes': patterns},
        ),
      ),
    );
    if (updated == null || !mounted) return;
    setState(() => _project = updated);
  }

  String _sandboxesText() {
    final sandboxes = _project.vendorSandboxes;
    return sandboxes.isEmpty
        ? '(none: every vendor submit is blocked)'
        : sandboxes.join('\n');
  }

  String _environmentText() {
    final env = _project.resolvedEnvironment;
    if (env == null) return '(unknown)';
    final how = env.source == 'project' ? 'set on this project' : 'from the host table';
    return '${env.environment} · ${env.host} ($how)';
  }

  String _successText() {
    final parts = [
      if (_project.successSelector != null) 'selector ${_project.successSelector}',
      if (_project.successText != null) 'text "${_project.successText}"',
    ];
    return parts.isEmpty ? '(none: CMS rules only)' : parts.join(' · ');
  }

  Future<void> _openRun(String testPath, {bool start = false}) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => RunScreen(
          project: _project,
          testPath: testPath,
          onClose: () => Navigator.of(context).pop(),
          startOnOpen: start,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final scan = _project.scan;
    final tests = _project.tests;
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
          onPressed: widget.onClose,
        ),
        title: Text(_project.name, style: FuzzText.title.copyWith(color: c.textPrimary)),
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
                  Row(
                    children: [
                      Expanded(
                        child: SelectableText(
                          _project.baseUrl,
                          style: FuzzText.mono.copyWith(color: c.textSecondary),
                        ),
                      ),
                      const SizedBox(width: 12),
                      OutlinedButton.icon(
                        onPressed: _openJourneyBuilder,
                        icon: const Icon(Icons.route),
                        label: const Text('New journey'),
                      ),
                      const SizedBox(width: 12),
                      FilledButton.tonalIcon(
                        onPressed: scan == null ? null : _openTestBuilder,
                        icon: const Icon(Icons.add),
                        label: const Text('New test'),
                      ),
                      const SizedBox(width: 12),
                      FilledButton.icon(
                        onPressed: _openScan,
                        icon: const Icon(Icons.travel_explore),
                        label: Text(scan == null ? 'Run scan' : 'Re-scan'),
                      ),
                    ],
                  ),
                  const SizedBox(height: FuzzSpace.lg),
                  _settingsPanel(context),
                  const SizedBox(height: 24),
                  if (scan == null) ...[
                    const FuzzStateCard(
                      kind: FuzzStateKind.empty,
                      title: 'No pages yet',
                      message: 'Run a scan to find the site\'s pages. '
                          'Tests are built from them.',
                    ),
                    ..._testsSection('Tests', tests),
                  ] else
                    ..._pages(context, tests),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _testsSection(String title, List<String> tests, {String? note}) => [
        if (tests.isNotEmpty) ...[
          const SizedBox(height: 24),
          TestsSection(
              title: title, note: note, tests: tests, onRunTest: _openRun),
        ],
      ];

  /// The site's pages with their tests, then the tests on none of them. When
  /// the pages can't be read, every test is still listed.
  List<Widget> _pages(BuildContext context, List<String> tests) {
    final provider = scannedPagesProvider(_project.path);
    return ref.watch(provider).when(
          loading: () => const [
            FuzzStateCard(
              kind: FuzzStateKind.loading,
              title: 'Loading pages…',
              message: 'Reading the saved scan.',
            ),
          ],
          error: (e, _) => [
            FuzzErrorBanner(
                message: e is EngineApiException ? e.message : e.toString()),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => ref.invalidate(provider),
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Try again'),
              ),
            ),
            ..._testsSection('Tests', tests),
          ],
          data: (pages) {
            final onPages = {for (final p in pages) ...p.tests};
            return [
              if (tests.isEmpty) ...[
                Text(
                  'No tests yet. Use "New test" to build one for a page.',
                  style: FuzzText.body
                      .copyWith(color: context.fuzz.textSecondary),
                ),
                const SizedBox(height: FuzzSpace.md),
              ],
              ..._ideas(),
              PagesSection(
                  pages: pages, onOpenPage: _openPage, onRunTest: _openRun),
              ..._testsSection(
                'Other tests',
                tests.where((t) => !onPages.contains(t)).toList(),
                note: 'These visit no page in the saved scan, or their file '
                    'can\'t be read.',
              ),
            ];
          },
        );
  }

  /// The scan's journey ideas, when it has any. Ideas that can't be read
  /// are left out: the pages below say what is wrong with the scan.
  List<Widget> _ideas() {
    final ideas = ref.watch(journeyIdeasProvider(_project.path)).valueOrNull ?? const [];
    if (ideas.isEmpty) return const [];
    return [
      JourneyIdeasSection(
        ideas: ideas,
        onOpenIdea: (idea) => _openJourneyBuilder(idea: idea),
      ),
      const SizedBox(height: 24),
    ];
  }

  Widget _settingsPanel(BuildContext context) {
    final c = context.fuzz;
    final environment = _project.resolvedEnvironment?.environment ?? 'unknown';
    return Container(
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: ExpansionTile(
          shape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 16),
          collapsedIconColor: c.textSecondary,
          iconColor: c.textSecondary,
          title: Text('Settings',
              style: FuzzText.heading.copyWith(color: c.textPrimary)),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '$environment environment · '
              '${_project.hasLogin ? 'login saved' : 'no login'}',
              style: FuzzText.caption.copyWith(color: c.textMuted),
            ),
          ),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _row(context, 'Environment', _environmentText()),
                      const SizedBox(height: FuzzSpace.md),
                      _row(context, 'Success signal', _successText()),
                    ],
                  ),
                ),
                TextButton.icon(
                  onPressed: _editSettings,
                  icon: const Icon(Icons.tune, size: 16),
                  label: const Text('Edit'),
                ),
              ],
            ),
            const SizedBox(height: FuzzSpace.md),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _row(context, 'Vendor sandboxes', _sandboxesText()),
                ),
                TextButton.icon(
                  onPressed: _editSandboxes,
                  icon: const Icon(Icons.dns_outlined, size: 16),
                  label: const Text('Edit sandboxes'),
                ),
              ],
            ),
            const SizedBox(height: FuzzSpace.md),
            _row(
              context,
              'Login',
              _project.hasLogin
                  ? 'saved: scans and tests run logged in'
                  : '(none: log in from the scan screen)',
            ),
            const SizedBox(height: FuzzSpace.md),
            _row(context, 'Project file', _project.path),
            const SizedBox(height: FuzzSpace.md),
            _row(context, 'Scan file', _project.scan ?? '(not saved yet)'),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, String label, String value) {
    final c = context.fuzz;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: FuzzText.label.copyWith(color: c.textMuted)),
        const SizedBox(height: 4),
        SelectableText(value, style: FuzzText.mono.copyWith(color: c.textPrimary)),
      ],
    );
  }
}

/// Edits the environment guard and the success signal for expected outcomes.
/// Pops with only the settings that changed; null removes one.
class _SettingsDialog extends StatefulWidget {
  const _SettingsDialog({required this.project});

  final FuzzmarkProject project;

  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  static const _auto = 'auto';
  static const _environments = ['local', 'staging', 'production'];

  late String _environment = widget.project.environment ?? _auto;
  late final TextEditingController _name =
      TextEditingController(text: widget.project.name);
  late final TextEditingController _selector =
      TextEditingController(text: widget.project.successSelector ?? '');
  late final TextEditingController _text =
      TextEditingController(text: widget.project.successText ?? '');

  @override
  void dispose() {
    _name.dispose();
    _selector.dispose();
    _text.dispose();
    super.dispose();
  }

  Map<String, String?> _changes() {
    String? blankToNull(String v) => v.trim().isEmpty ? null : v.trim();
    final p = widget.project;
    final name = blankToNull(_name.text);
    final environment = _environment == _auto ? null : _environment;
    final selector = blankToNull(_selector.text);
    final text = blankToNull(_text.text);
    return {
      if (name != null && name != p.name) 'name': name,
      if (environment != p.environment) 'environment': environment,
      if (selector != p.successSelector) 'success_selector': selector,
      if (text != p.successText) 'success_text': text,
    };
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final resolved = widget.project.resolvedEnvironment;
    final autoLabel = resolved != null && resolved.source != 'project'
        ? 'Auto (host table: ${resolved.environment})'
        : 'Auto (host table decides)';
    return AlertDialog(
      title: const Text('Project settings'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const Key('settings-name'),
              controller: _name,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            const SizedBox(height: 6),
            Text(
              'The project is in ${_folderOf(widget.project.path)}. To move '
              'it, move that folder and open its project.json from the new '
              'place: the files in it are found from there.',
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              initialValue: _environment,
              decoration: const InputDecoration(labelText: 'Environment'),
              items: [
                DropdownMenuItem(value: _auto, child: Text(autoLabel)),
                for (final e in _environments)
                  DropdownMenuItem(value: e, child: Text(e)),
              ],
              onChanged: (v) => setState(() => _environment = v ?? _auto),
            ),
            const SizedBox(height: 6),
            Text(
              'On production, tests that submit forms or send security '
              'payloads are refused. Mark a host staging or local only if '
              'it really is one.',
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _selector,
              decoration: const InputDecoration(
                labelText: 'Success selector (optional)',
                hintText: '.contact-thanks',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _text,
              decoration: const InputDecoration(
                labelText: 'Success text (optional)',
                hintText: 'Your message has been sent',
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Shown only after a successful submit. Tells an accepted value '
              'apart when the CMS rules can\'t.',
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_changes()),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// Edits the vendor portals whose requests are sent instead of blocked, one
/// URL pattern per line. Saves through [save] and stays open to show the
/// engine's reason when a pattern is refused; pops with the saved project.
class SandboxesDialog extends StatefulWidget {
  const SandboxesDialog({super.key, required this.initial, required this.save});

  final List<String> initial;
  final Future<FuzzmarkProject> Function(List<String> patterns) save;

  @override
  State<SandboxesDialog> createState() => _SandboxesDialogState();
}

class _SandboxesDialogState extends State<SandboxesDialog> {
  late final TextEditingController _patterns =
      TextEditingController(text: widget.initial.join('\n'));
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _patterns.dispose();
    super.dispose();
  }

  List<String> _lines() => _patterns.text
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList(growable: false);

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final project = await widget.save(_lines());
      if (!mounted) return;
      Navigator.of(context).pop(project);
    } on EngineApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return AlertDialog(
      title: const Text('Vendor sandboxes'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Form vendors such as HubSpot or Marketo receive submissions on '
              'their production portal from every copy of a site, so test '
              'runs block them. List sandbox portals that are safe to send '
              'test data to, one pattern per line, without https://.',
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _patterns,
              minLines: 3,
              maxLines: 8,
              style: FuzzText.mono.copyWith(color: c.textPrimary),
              decoration: InputDecoration(
                labelText: 'Sandbox patterns',
                hintText: '*.hsforms.com/submissions/*/12345678/*',
                errorText: _error,
                errorMaxLines: 4,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'The path or query must name your sandbox, such as a HubSpot '
              'portal id or a form id: most vendors share their hosts across '
              'accounts. * matches anything; a leading *. matches subdomains.',
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}

String _folderOf(String projectPath) {
  final i = projectPath.lastIndexOf(RegExp(r'[\\/]'));
  return i <= 0 ? projectPath : projectPath.substring(0, i);
}

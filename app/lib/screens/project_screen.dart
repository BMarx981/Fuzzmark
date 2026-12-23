import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../state/providers.dart';
import '../state/scan_controller.dart';
import '../help/help.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';
import 'add_page_dialog.dart';
import 'journey_builder_screen.dart';
import 'login_panel.dart';
import 'next_up_section.dart';
import 'page_screen.dart';
import 'pages_section.dart';
import 'paths.dart';
import 'project_frame.dart';
import 'project_sidebar.dart';
import 'report_screen.dart';
import 'run_screen.dart';
import 'scan_settings_dialog.dart';
import 'test_builder_screen.dart';

/// A run job of a test in the project.
typedef WatchedRun = ({String testPath, String jobId});

/// A project in its frame. It holds the project's state for every screen
/// inside it.
class ProjectScreen extends ConsumerStatefulWidget {
  const ProjectScreen({
    super.key,
    required this.project,
    required this.onClose,
    this.onBack,
    this.startScan = false,
    this.watch,
  });

  final FuzzmarkProject project;

  /// Goes to the projects screen.
  final VoidCallback onClose;

  /// Goes back from the project's first screen, when that isn't to the
  /// projects screen.
  final VoidCallback? onBack;

  /// A run Claude started, to open on.
  final WatchedRun? watch;

  /// Starts the first scan with the default limits as the screen opens, for
  /// a project just made from a URL.
  final bool startScan;

  @override
  ConsumerState<ProjectScreen> createState() => ProjectScreenState();
}

class ProjectScreenState extends ConsumerState<ProjectScreen> {
  final _frameKey = GlobalKey<ProjectFrameState>();

  /// Bumped with the state, so the section on view is built again: it is in
  /// the frame's navigator, which a rebuild of this screen doesn't reach.
  final _changes = ValueNotifier(0);

  ProjectFrameState get _frame => _frameKey.currentState!;

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _changes.value++;
  }

  late FuzzmarkProject _project = widget.project;

  /// The limits the next scan starts with: the project's saved scan
  /// settings, else the defaults.
  late CrawlBoundsRequest _bounds = widget.project.scanSettings ?? const CrawlBoundsRequest();

  /// Pending reread of the saved scan while a scan saves pages.
  Timer? _refresh;

  /// Whether the Settings panel is open.
  bool _settingsOpen = false;

  /// Whether the login gets a card of its own: the project has a login or a
  /// login page, or the scan found pages behind one. Otherwise it is a line
  /// in Settings with its Log in button beside it.
  bool _loginCard(WidgetRef ref) =>
      _project.hasLogin ||
      _project.loginUrl != null ||
      (ref.watch(savedScanProvider(_project.path)).valueOrNull?.loginRequiredCount ?? 0) > 0;

  ScanController get _scanner =>
      ref.read(scanControllerProvider(_project.path).notifier);

  @override
  void initState() {
    super.initState();
    if (widget.startScan) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _startScan(ScanRequest(baseUrl: _project.baseUrl, bounds: _bounds));
      });
    }
    if (widget.watch case final run?) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) watchRun(run);
      });
    }
  }

  @override
  void dispose() {
    _refresh?.cancel();
    _changes.dispose();
    super.dispose();
  }

  /// A scan or a test was saved, so the pages need reading again.
  void _contentUpdated(FuzzmarkProject project) {
    setState(() {
      _project = project;
      _bounds = project.scanSettings ?? _bounds;
    });
    ref.invalidate(savedScanProvider(project.path));
    ref.invalidate(scannedPagesProvider(project.path));
    ref.invalidate(journeyIdeasProvider(project.path));
    _refreshNext();
  }

  /// Reads what to do next again, after anything that may change it.
  void _refreshNext() {
    if (mounted) ref.invalidate(nextUpProvider(_project.path));
  }

  /// Does what a "Next up" item says.
  Future<void> _doNext(NextUpItem item) async {
    switch (item.action) {
      case 'open-report':
        await _openReport(item.test!);
      case 'test-form':
        await _openTestBuilder(pageUrl: item.page, fromForm: true, form: item.form);
      case 'log-in':
        await _logIn();
      case 'run':
        await _openRun(item.test!);
    }
    _refreshNext();
  }

  /// Opens the report of [testPath]'s latest run.
  Future<void> _openReport(String testPath) async {
    final RunResult result;
    try {
      result = await ref.read(apiProvider).lastRun(projectPath: _project.path, test: testPath);
    } on EngineApiException catch (e) {
      _showSnack(e.message);
      return;
    }
    if (!mounted) return;
    await _showReport(testPath, result, fromRun: false);
    _refreshNext();
  }

  Future<void> _showReport(String testPath, RunResult result, {required bool fromRun}) =>
      _frame.push(FrameRoute.item(
        section: () => _sectionOf(testPath),
        label: 'Report',
        help: HelpTopic.report,
        working: true,
        parent: fromRun
            ? null
            : (label: testNameOf(testPath), open: () => unawaited(_openRun(testPath))),
        builder: (_) => ReportScreen(
          project: _project,
          testPath: testPath,
          runResult: result,
        ),
      ));

  /// The sidebar section a test's run and report belong to: Runs when they
  /// were opened from there, else the one that lists the test.
  FrameSection _sectionOf(String testPath) {
    if (_frameKey.currentState?.root == FrameSection.runs) return FrameSection.runs;
    return _facts(testPath)?.journey ?? false ? FrameSection.journeys : FrameSection.tests;
  }

  ProjectTestFacts? _facts(String testPath) => ref
      .read(nextUpProvider(_project.path))
      .valueOrNull
      ?.tests
      .where((t) => t.path == testPath)
      .firstOrNull;

  Future<void> _scanSettings() async {
    final request = await showDialog<ScanRequest>(
      context: context,
      builder: (_) => ScanSettingsDialog(
        initial: ScanRequest(baseUrl: _project.baseUrl, bounds: _bounds),
        removedCount: _project.removedPages.length,
      ),
    );
    if (request != null && mounted) await _startScan(request);
  }

  /// Saves a changed start address, then starts the scan. The engine saves
  /// pages as they are found, so the tree fills in while it runs.
  Future<void> _startScan(ScanRequest request) async {
    final api = ref.read(apiProvider);
    try {
      if (request.baseUrl != _project.baseUrl) {
        final updated = await api.setBaseUrl(projectPath: _project.path, baseUrl: request.baseUrl);
        if (!mounted) return;
        setState(() => _project = updated);
      }
      _bounds = request.bounds;
      _scanner.reset();
      await _scanner.start(request.bounds);
      if (!mounted) return;
      if (_project.scan == null) {
        final loaded = await api.loadProject(_project.path);
        if (mounted) _contentUpdated(loaded);
      } else {
        ref.invalidate(savedScanProvider(_project.path));
      }
    } on EngineApiException catch (e) {
      _showSnack(e.message);
    }
  }

  void _onScanState(ScanState? prev, ScanState next) {
    if (next.pagesFound.length != (prev?.pagesFound.length ?? 0)) {
      _refresh ??= Timer(const Duration(milliseconds: 300), () {
        _refresh = null;
        if (mounted) ref.invalidate(savedScanProvider(_project.path));
      });
    }
    if (next.isTerminal && !(prev?.isTerminal ?? false)) {
      _refresh?.cancel();
      _refresh = null;
      unawaited(_afterScan());
      _afterAdd(next);
    }
  }

  Future<void> _afterScan() async {
    try {
      final loaded = await ref.read(apiProvider).loadProject(_project.path);
      if (mounted) _contentUpdated(loaded);
    } catch (_) {
      if (mounted) _contentUpdated(_project);
    }
  }

  Future<void> _removePage(ScannedPage page) async {
    final api = ref.read(apiProvider);
    try {
      final updated = await api.removePages(_project.path, [page.url]);
      if (!mounted) return;
      _contentUpdated(updated);
      _frame.messenger.showSnackBar(SnackBar(
        content: Text('Removed ${page.path}. Later scans skip it.'),
        action: SnackBarAction(label: 'Undo', onPressed: () => _restore([page.url])),
      ));
    } on EngineApiException catch (e) {
      _showSnack(e.message);
    }
  }

  /// Asks for a page's address and adds it: the engine scans that page
  /// alone, and the tree shows it when the scan finds it.
  Future<void> _addPage() async {
    final api = ref.read(apiProvider);
    AddPageResult? result;
    final added = await showDialog<bool>(
      context: context,
      builder: (_) => AddPageDialog(
        baseUrl: _project.baseUrl,
        add: (url) async {
          try {
            result = await api.addPage(_project.path, url);
            return null;
          } on EngineApiException catch (e) {
            return e.message;
          }
        },
      ),
    );
    final done = result;
    if (added != true || done == null || !mounted) return;
    final path = pathOf(done.url);
    switch (done.status) {
      case 'added' when done.scan != null:
        setState(() => _project = done.project);
        _scanner.reset();
        await _scanner.follow(done.scan!, addingUrl: done.url);
        if (mounted) ref.invalidate(savedScanProvider(_project.path));
      case 'restored':
        _contentUpdated(done.project);
        _showSnack('Restored $path.');
      default:
        _contentUpdated(done.project);
        _showSnack('$path is already in the tree.');
    }
  }

  /// What became of the page a one-page scan added, once it ends.
  void _afterAdd(ScanState state) {
    final url = state.addingUrl;
    final result = state.result;
    if (url == null || state.phase != ScanPhase.finished || result == null) return;
    final path = pathOf(url);
    if (result.pages.any((p) => p.url == url)) {
      _showSnack('Added $path. Every scan visits it from now on.');
      return;
    }
    final refused = (result.raw['refused_pages'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .where((r) => r['url'] == url)
        .firstOrNull;
    if (refused != null) {
      _showSnack('$path: ${refused['message']}');
      _reloadProject();
      return;
    }
    final skip = result.skipped.where((s) => s.url == url).firstOrNull;
    _showSnack(switch (skip?.reason) {
      null => 'The scan didn\'t reach $path.',
      'max-pages' => 'The scan stopped at its page limit before $path.',
      _ => 'The scan skipped $path.',
    });
  }

  /// Reads the project file again, after the engine changed it on its own.
  Future<void> _reloadProject() async {
    try {
      final fresh = await ref.read(apiProvider).loadProject(_project.path);
      if (mounted) _contentUpdated(fresh);
    } on EngineApiException catch (e) {
      _showSnack(e.message);
    }
  }

  Future<void> _restorePages() async {
    final urls = await showDialog<List<String>>(
      context: context,
      builder: (_) => RemovedPagesDialog(urls: _project.removedPages),
    );
    if (urls != null && urls.isNotEmpty && mounted) await _restore(urls);
  }

  Future<void> _restore(List<String> urls) async {
    try {
      final updated = await ref.read(apiProvider).restorePages(_project.path, urls);
      if (mounted) _contentUpdated(updated);
    } on EngineApiException catch (e) {
      _showSnack(e.message);
    }
  }

  Future<void> _logIn() async {
    final updated = await showDialog<FuzzmarkProject>(
      context: context,
      barrierDismissible: false,
      builder: (_) => LoginDialog(project: _project),
    );
    if (updated == null || !mounted) return;
    setState(() => _project = updated);
    _refreshNext();
    _showSnack('Login saved. Re-scan to reach the pages behind it.');
  }

  Future<void> _removeLogin() async {
    try {
      final updated = await ref.read(apiProvider).clearLogin(_project.path);
      if (mounted) setState(() => _project = updated);
    } on EngineApiException catch (e) {
      _showSnack(e.message);
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    _frame.messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openPage(ScannedPage page) async {
    await _frame.push(
      FrameRoute.item(
        section: () => FrameSection.pages,
        label: page.label,
        help: HelpTopic.page,
        builder: (_) => PageScreen(
          projectPath: _project.path,
          page: page,
          onNewTest: () => _openTestBuilder(page: page),
          onRunTest: _openRun,
          onStartJourney: () => _openJourneyBuilder(page: page),
          onTestForm: () => _openTestBuilder(page: page, fromForm: true),
        ),
      ),
    );
    _refreshNext();
  }

  /// Opens the journey builder on [page], on [idea]'s steps, or on the
  /// site's base URL.
  Future<void> _openJourneyBuilder({ScannedPage? page, JourneyIdea? idea}) async {
    await _frame.push(
      FrameRoute.item(
        section: () => FrameSection.journeys,
        label: idea?.title ?? 'New journey',
        help: HelpTopic.journeyBuilder,
        working: true,
        builder: (_) => JourneyBuilderScreen(
          project: _project,
          startUrl: idea?.steps.first.url ?? page?.url ?? _project.baseUrl,
          idea: idea,
          onClose: _frame.close,
          onProjectUpdated: _contentUpdated,
          onRunTest: (testPath) => _openRun(testPath, start: true),
          returnLabel: page == null ? 'Back to project' : 'Back to page',
        ),
      ),
    );
    _refreshNext();
  }

  /// Opens the test builder, on [page] or [pageUrl] when there is one; with
  /// [fromForm], on a starter test for the page's form, or for [form].
  Future<void> _openTestBuilder({
    ScannedPage? page,
    String? pageUrl,
    bool fromForm = false,
    String? form,
  }) async {
    await _frame.push(
      FrameRoute.item(
        section: () => FrameSection.tests,
        label: 'New test',
        help: HelpTopic.testBuilder,
        working: true,
        builder: (_) => TestBuilderScreen(
          project: _project,
          initialPageUrl: pageUrl ?? page?.url,
          startFromForm: fromForm,
          startForm: form,
          onClose: _frame.close,
          onProjectUpdated: _contentUpdated,
          onRunTest: (testPath) => _openRun(testPath, start: true),
          returnLabel: page == null ? 'Back to project' : 'Back to page',
        ),
      ),
    );
    _refreshNext();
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
      _frame.messenger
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

  /// Opens the run screen of [testPath]; with [start], running it, or with
  /// [attach], following a run job already going.
  Future<void> _openRun(String testPath, {bool start = false, String? attach}) async {
    await _frame.push(
      FrameRoute.item(
        section: () => _sectionOf(testPath),
        label: testNameOf(testPath),
        help: HelpTopic.run,
        working: true,
        builder: (_) => RunScreen(
          project: _project,
          testPath: testPath,
          startOnOpen: start,
          attachJobId: attach,
          onOpenReport: (result) => _showReport(testPath, result, fromRun: true),
        ),
      ),
    );
    _refreshNext();
  }

  /// Follows a run Claude started, on top of what is open.
  Future<void> watchRun(WatchedRun run) => _openRun(run.testPath, attach: run.jobId);

  @override
  Widget build(BuildContext context) {
    final path = _project.path;
    ref.listen<ScanState>(scanControllerProvider(path), _onScanState);
    final scanState = ref.watch(scanControllerProvider(path));
    final next = ref.watch(nextUpProvider(path)).valueOrNull;
    final facts = next?.tests ?? const <ProjectTestFacts>[];
    final journeys = facts.where((t) => t.journey).length;
    final pageCount = _project.scan == null
        ? null
        : ref.watch(savedScanProvider(path)).valueOrNull?.pages.length;
    return ProjectFrame(
      key: _frameKey,
      projectName: _project.name,
      home: FrameSection.overview,
      sectionRoute: _sectionRoute,
      counts: {
        FrameSection.pages: ?pageCount,
        FrameSection.tests: _project.tests.length - journeys,
        FrameSection.journeys: journeys,
        FrameSection.runs: facts.where((t) => t.ranAt != null).length,
      },
      attention: facts.where((t) => t.attention).length,
      onProjects: widget.onClose,
      onBack: widget.onBack ?? widget.onClose,
      scanBox: (shrunk) => ScanBox(
        shrunk: shrunk,
        state: scanState,
        hasScan: _project.scan != null,
        scannedAt: next?.scannedAt,
        pageCount: pageCount,
        onScan: _scanSettings,
        onStop: _scanner.cancel,
      ),
    );
  }

  FrameRoute _sectionRoute(FrameSection section) => FrameRoute.section(
        section,
        help: HelpTopic.project,
        builder: (_) => ValueListenableBuilder(
          valueListenable: _changes,
          builder: (_, _, _) => Consumer(
            builder: (context, ref, _) => _SectionScroll(
              children: switch (section) {
                FrameSection.overview => _overview(context, ref),
                FrameSection.pages => _pagesSection(context, ref),
                FrameSection.tests => _testsOnly(context, ref),
                FrameSection.journeys => _journeysSection(context, ref),
                FrameSection.runs => _runsSection(context, ref),
                FrameSection.settings => _settingsSection(context, ref),
              },
            ),
          ),
        ),
      );

  Widget _newJourneyButton() => OutlinedButton.icon(
        onPressed: _openJourneyBuilder,
        icon: const Icon(Icons.route),
        label: const Text('New journey'),
      );

  Widget _newTestButton() => FilledButton.icon(
        onPressed: _project.scan == null ? null : _openTestBuilder,
        icon: const Icon(Icons.add),
        label: const Text('New test'),
      );

  List<Widget> _overview(BuildContext context, WidgetRef ref) {
    final c = context.fuzz;
    final scanState = ref.watch(scanControllerProvider(_project.path));
    final tests = _project.tests;
    final loginCard = _project.scan == null || _loginCard(ref);
    return [
      Row(
        children: [
          Expanded(
            child: SelectableText(
              _project.baseUrl,
              style: FuzzText.mono.copyWith(color: c.textSecondary),
            ),
          ),
          const SizedBox(width: 12),
          _newJourneyButton(),
          const SizedBox(width: 12),
          _newTestButton(),
        ],
      ),
      ..._scanError(scanState),
      const SizedBox(height: FuzzSpace.lg),
      if (loginCard) ...[
        _loginPanel(scanState),
        const SizedBox(height: FuzzSpace.md),
      ],
      _settingsPanel(context, loginButton: !loginCard, busy: scanState.isBusy),
      const SizedBox(height: 24),
      _main(context, ref, [
        if (_project.scan == null) ...[
          _noScan(scanState),
          ..._testsSection('Tests', tests),
        ] else
          ..._pages(context, ref, scanState, tests: tests),
      ]),
    ];
  }

  Widget _loginPanel(ScanState scanState) => LoginPanel(
        project: _project,
        enabled: !scanState.isBusy,
        onLogIn: _logIn,
        onRemove: _removeLogin,
      );

  Widget _noScan(ScanState scanState) => scanState.isBusy
      ? const FuzzStateCard(
          kind: FuzzStateKind.loading,
          title: 'Scanning…',
          message: 'Pages appear here as they are found.',
        )
      : FuzzStateCard(
          kind: FuzzStateKind.empty,
          title: 'No pages yet',
          message: 'Scan to find the site\'s pages. '
              'Tests are built from them.',
          actionLabel: 'Scan',
          actionIcon: Icons.travel_explore,
          onAction: _scanSettings,
        );

  List<Widget> _pagesSection(BuildContext context, WidgetRef ref) {
    final scanState = ref.watch(scanControllerProvider(_project.path));
    return [
      ..._scanError(scanState),
      if (_project.scan == null) _noScan(scanState) else ..._pages(context, ref, scanState),
    ];
  }

  List<ProjectTestFacts> _allFacts(WidgetRef ref) =>
      ref.watch(nextUpProvider(_project.path)).valueOrNull?.tests ?? const [];

  Widget _sectionHead(String title, List<Widget> actions) => Padding(
        padding: const EdgeInsets.only(bottom: FuzzSpace.md),
        child: ScreenHeader(title: title, actions: actions),
      );

  List<Widget> _testsOnly(BuildContext context, WidgetRef ref) {
    final journeys = {for (final t in _allFacts(ref)) if (t.journey) t.path};
    final tests = _project.tests.where((t) => !journeys.contains(t)).toList();
    return [
      _sectionHead('Tests', [_newTestButton()]),
      if (tests.isEmpty)
        const FuzzStateCard(
          kind: FuzzStateKind.empty,
          title: 'No tests yet',
          message: 'Open a page, or use "New test", to build one.',
        )
      else
        TestsSection(tests: tests, onRunTest: _openRun),
    ];
  }

  List<Widget> _journeysSection(BuildContext context, WidgetRef ref) {
    final journeys = [for (final t in _allFacts(ref)) if (t.journey) t.path];
    return [
      _sectionHead('Journeys', [_newJourneyButton()]),
      if (journeys.isEmpty)
        const FuzzStateCard(
          kind: FuzzStateKind.empty,
          title: 'No journeys yet',
          message: 'A journey is a test that moves through several pages. '
              '"New journey" builds one by walking the site.',
        )
      else
        TestsSection(tests: journeys, onRunTest: _openRun),
      if (_project.scan != null) ..._ideas(ref),
    ];
  }

  List<Widget> _runsSection(BuildContext context, WidgetRef ref) {
    final runs = _allFacts(ref).where((t) => t.ranAt != null).toList()
      ..sort((a, b) => b.ranAt!.compareTo(a.ranAt!));
    return [
      _sectionHead('Runs', const []),
      if (runs.isEmpty)
        const FuzzStateCard(
          kind: FuzzStateKind.empty,
          title: 'No runs yet',
          message: 'Each test\'s latest run is listed here.',
        )
      else
        RunsSection(runs: runs, onOpen: _openReport),
    ];
  }

  List<Widget> _settingsSection(BuildContext context, WidgetRef ref) {
    final c = context.fuzz;
    return [
      _sectionHead('Settings', const []),
      _loginPanel(ref.watch(scanControllerProvider(_project.path))),
      const SizedBox(height: FuzzSpace.md),
      Container(
        padding: const EdgeInsets.all(FuzzSpace.lg),
        decoration: BoxDecoration(
          color: c.surface2,
          borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
          border: Border.all(color: c.border, width: 0.5),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: _settingsRows(context),
        ),
      ),
    ];
  }

  /// The pages and tests in [left], with what to do next and the journey
  /// ideas beside them, or above them in a narrow window (mockup 2).
  Widget _main(BuildContext context, WidgetRef ref, List<Widget> left) {
    final next = ref.watch(nextUpProvider(_project.path));
    final right = [
      NextUpSection(
        next: next.valueOrNull,
        loading: next.isLoading,
        scanning: ref.watch(scanControllerProvider(_project.path)).isBusy,
        onAction: _doNext,
      ),
      if (_project.scan != null) ..._ideas(ref),
    ];
    return LayoutBuilder(builder: (context, box) {
      Widget column(List<Widget> children) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          );
      if (box.maxWidth >= 880) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: column(left)),
            const SizedBox(width: 24),
            SizedBox(width: 340, child: column(right)),
          ],
        );
      }
      return column([...right, const SizedBox(height: 24), ...left]);
    });
  }

  List<Widget> _testsSection(String title, List<String> tests, {String? note}) => [
        if (tests.isNotEmpty) ...[
          const SizedBox(height: 24),
          TestsSection(
              title: title, note: note, tests: tests, onRunTest: _openRun),
        ],
      ];

  /// Why the last scan failed, and what it kept. The sidebar says the rest.
  List<Widget> _scanError(ScanState state) {
    if (state.phase != ScanPhase.error) return const [];
    final found = state.pagesFound.length;
    final kept = switch (found) {
      0 => '',
      1 => ' The page it found is kept.',
      _ => ' The $found pages it found are kept.',
    };
    return [
      const SizedBox(height: FuzzSpace.md),
      FuzzErrorBanner(message: '${state.errorMessage ?? 'The scan failed.'}$kept'),
    ];
  }

  /// What the saved scan says a login kept from it, or that it did not
  /// finish; null when there is nothing to say.
  String? _scanNote(SavedScan saved, ScanState state, {required bool loginAbove}) {
    if (saved.loginExpired) {
      return 'The saved login no longer works, so the scan saw only public '
          'pages. Log in again, then re-scan.';
    }
    final n = saved.loginRequiredCount;
    if (n > 0) {
      final pages = n == 1 ? '1 page' : '$n pages';
      return saved.loggedIn
          ? '$pages asked for a login even though the scan was logged in. The '
              'account may not have access, or the site ended the session.'
          : '$pages asked for a login. ${loginAbove ? 'Log in above' : 'Log in from Settings'}, then re-scan to see what '
              'is behind ${n == 1 ? 'it' : 'them'}.';
    }
    if (saved.incomplete && state.phase == ScanPhase.idle) {
      return 'The last scan stopped before it finished, so some pages may be '
          'missing. Re-scan for the rest.';
    }
    return null;
  }

  /// The site's pages with their tests, then those of [tests] on none of
  /// them. When the pages can't be read, all of [tests] is still listed.
  List<Widget> _pages(BuildContext context, WidgetRef ref, ScanState scanState,
      {List<String>? tests}) {
    final provider = savedScanProvider(_project.path);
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
            ..._testsSection('Tests', tests ?? const []),
          ],
          data: (saved) {
            final pages = saved.pages;
            final onPages = {for (final p in pages) ...p.tests};
            final note = _scanNote(saved, scanState, loginAbove: tests != null);
            return [
              if (note != null) ...[
                Container(
                  key: const Key('scan-note'),
                  padding: const EdgeInsets.all(FuzzSpace.md),
                  decoration: BoxDecoration(
                    color: context.fuzz.surface1,
                    borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
                  ),
                  child: Row(children: [
                    Icon(Icons.lock_outline, size: 18, color: context.fuzz.textSecondary),
                    const SizedBox(width: FuzzSpace.sm),
                    Expanded(
                      child: Text(note,
                          style: FuzzText.body.copyWith(color: context.fuzz.textPrimary)),
                    ),
                  ]),
                ),
                const SizedBox(height: FuzzSpace.md),
              ],
              if (pages.isEmpty && scanState.isBusy)
                const FuzzStateCard(
                  kind: FuzzStateKind.loading,
                  title: 'Scanning…',
                  message: 'Pages appear here as they are found.',
                )
              else
                PagesSection(
                  pages: pages,
                  onOpenPage: _openPage,
                  onRunTest: _openRun,
                  onRemovePage: _removePage,
                  removedPages: saved.removedPages,
                  onRestorePages: _restorePages,
                  onAddPage: scanState.isBusy ? null : _addPage,
                  marks: ref.watch(nextUpProvider(_project.path)).valueOrNull?.marks ?? const {},
                ),
              if (tests != null && tests.isEmpty && pages.isNotEmpty)
                Padding(
                  key: const Key('no-tests'),
                  padding: const EdgeInsets.only(top: FuzzSpace.md),
                  child: Row(children: [
                    Icon(Icons.info_outline, size: 16, color: context.fuzz.textMuted),
                    const SizedBox(width: FuzzSpace.sm),
                    Expanded(
                      child: Text(
                        'No tests yet. Open a page above, or use "New test", to build one.',
                        style: FuzzText.body.copyWith(color: context.fuzz.textSecondary),
                      ),
                    ),
                  ]),
                ),
              ..._testsSection(
                'Other tests',
                tests?.where((t) => !onPages.contains(t)).toList() ?? const [],
                note: 'These visit no page in the saved scan, or their file '
                    'can\'t be read.',
              ),
            ];
          },
        );
  }

  /// The scan's journey ideas, when it has any. Ideas that can't be read
  /// are left out: the pages below say what is wrong with the scan.
  List<Widget> _ideas(WidgetRef ref) {
    final ideas = ref.watch(journeyIdeasProvider(_project.path)).valueOrNull ?? const [];
    if (ideas.isEmpty) return const [];
    return [
      const SizedBox(height: 24),
      JourneyIdeasSection(
        ideas: ideas,
        onOpenIdea: (idea) => _openJourneyBuilder(idea: idea),
      ),
    ];
  }

  Widget _settingsPanel(BuildContext context, {required bool loginButton, required bool busy}) {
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
          onExpansionChanged: (open) => setState(() => _settingsOpen = open),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (loginButton)
                TextButton(
                  key: const Key('settings-log-in'),
                  onPressed: busy ? null : _logIn,
                  child: const Text('Log in…'),
                ),
              const SizedBox(width: 4),
              Icon(_settingsOpen ? Icons.expand_less : Icons.expand_more, color: c.textSecondary),
            ],
          ),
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
          children: _settingsRows(context),
        ),
      ),
    );
  }

  List<Widget> _settingsRows(BuildContext context) {
    final c = context.fuzz;
    return [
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
                  : '(none)',
            ),
            const SizedBox(height: FuzzSpace.md),
            Text('Project file', style: FuzzText.label.copyWith(color: c.textMuted)),
            const SizedBox(height: 2),
            Align(
              alignment: Alignment.centerLeft,
              child: RevealPath(
                key: const Key('reveal-project'),
                path: _project.path,
                label: _project.path.split('/').last,
              ),
            ),
            const SizedBox(height: FuzzSpace.md),
            _row(context, 'Scan file', _project.scan ?? '(not saved yet)'),
    ];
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

/// A section's content, in one column that scrolls.
class _SectionScroll extends StatelessWidget {
  const _SectionScroll({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: context.fuzz.surface0,
        body: SingleChildScrollView(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1200),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ),
        ),
      );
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

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/errors.dart';
import '../state/drafts.dart';
import '../state/providers.dart';
import '../state/scan_controller.dart';
import '../state/watch_run.dart';
import '../help/help.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';
import 'add_page_dialog.dart';
import 'journey_builder_screen.dart';
import 'drafts_section.dart';
import 'enter_submits.dart';
import 'jump_dialog.dart';
import 'login_panel.dart';
import 'next_up_section.dart';
import 'page_screen.dart';
import 'page_thumb.dart';
import 'pages_section.dart';
import 'paths.dart';
import 'project_frame.dart';
import 'project_sidebar.dart';
import 'results_screen.dart';
import 'scan_settings_dialog.dart';
import 'test_table.dart';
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
  /// a project just made from a URL or never scanned. One still running is
  /// followed instead.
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


  ScanController get _scanner =>
      ref.read(scanControllerProvider(_project.path).notifier);

  @override
  void initState() {
    super.initState();
    // Reads the saved choice, so it is there before a run starts.
    ref.read(watchRunProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openScan());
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

  /// Finds the project's scan when the engine still runs one, left behind
  /// when the project was closed or started by Claude, and follows it from
  /// its first page. Else it starts the first scan, when there is to be one.
  Future<void> _openScan() async {
    JobSnapshot? running;
    try {
      final jobs = await ref
          .read(apiProvider)
          .listJobs(project: _project.path, activeOnly: true);
      running = jobs.where((j) => j.kind == 'scan' && !j.isTerminal).firstOrNull;
    } catch (_) {
      // Without an answer the project opens as it is.
    }
    if (!mounted || ref.read(scanControllerProvider(_project.path)).isBusy) return;
    if (running != null) {
      final label = running.label;
      await _scanner.follow(
        JobHandle(jobId: running.jobId, kind: running.kind),
        addingUrl: label == null || label == _project.baseUrl ? null : label,
      );
    } else if (widget.startScan) {
      await _startScan(_nextScan);
    }
  }

  /// A scan of the site with the limits it has now.
  ScanRequest get _nextScan => ScanRequest(baseUrl: _project.baseUrl, bounds: _bounds);

  /// Whether a scan has found the site: false for the empty scan a first one
  /// leaves when it fails or is stopped before its first page.
  bool _scanned(WidgetRef ref) {
    if (_project.scan == null) return false;
    if (ref.watch(scanControllerProvider(_project.path)).isBusy) return true;
    final saved = ref.watch(savedScanProvider(_project.path)).valueOrNull;
    return saved == null || saved.pages.isNotEmpty || saved.removedPages.isNotEmpty;
  }

  /// Reads what to do next again, after anything that may change it.
  void _refreshNext() {
    if (mounted) ref.invalidate(nextUpProvider(_project.path));
  }

  /// Does what a "Next up" item says.
  Future<void> _doNext(NextUpItem item) async {
    switch (item.action) {
      case 'open-report':
        await _openResults(item.test!, start: ResultsStart.latest);
      case 'test-form':
        await _openTestBuilder(pageUrl: item.page, fromForm: true, form: item.form);
      case 'log-in':
        await _logIn();
      case 'run':
        await _openResults(item.test!);
    }
    _refreshNext();
  }

  /// The sidebar section a test's results belong to: Runs when they were
  /// opened from there, else the one that lists the test.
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
        initial: _nextScan,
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
      _showSnack(plainError(e));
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
        persist: false,
        duration: noticeTime,
        action: SnackBarAction(label: 'Undo', onPressed: () => _restore([page.url])),
      ));
    } on EngineApiException catch (e) {
      _showSnack(plainError(e));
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
            return plainError(e);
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
    if (result.pages.where((p) => p.url == url).firstOrNull case final page?) {
      _showSnack(switch (page) {
        ScannedPage(:final error?) => 'Added $path, but it didn\'t open. ${plainError(error)}',
        ScannedPage(failed: true, :final status?) =>
          'Added $path, but the site answered it with an error ($status).',
        _ => 'Added $path. Every scan visits it from now on.',
      });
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
      _showSnack(plainError(e));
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
      _showSnack(plainError(e));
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
    final pages = _project.scan == null
        ? null
        : ref.read(savedScanProvider(_project.path)).valueOrNull?.pages;
    final scan = pages == null || pages.isEmpty ? 'Scan' : 'Re-scan';
    _frame.messenger.showSnackBar(SnackBar(
      content: Text('Login saved. $scan to reach the pages behind it.'),
      persist: false,
      duration: noticeTime,
      action: SnackBarAction(
        label: scan,
        onPressed: () {
          if (mounted && !ref.read(scanControllerProvider(_project.path)).isBusy) {
            _startScan(_nextScan);
          }
        },
      ),
    ));
  }

  /// Asks first: a removed login can't be put back, only made again.
  Future<void> _removeLogin() async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove the saved login?'),
        content: const Text('Scans and tests will open the site logged out. '
            'To get it back, you log in again.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove login'),
          ),
        ],
      ),
    );
    if (remove != true || !mounted) return;
    try {
      final updated = await ref.read(apiProvider).clearLogin(_project.path);
      if (mounted) setState(() => _project = updated);
    } on EngineApiException catch (e) {
      _showSnack(plainError(e));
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
          onRunTest: _openResults,
          onOpenTest: _openLatest,
          hasLogin: () => _project.hasLogin,
          onLogIn: _logIn,
          onRescan: () => _startScan(_nextScan),
          onEditTest: _editAndRun,
          onStartJourney: () => _openJourneyBuilder(page: page),
          onTestForm: () => _openTestBuilder(page: page, fromForm: true),
        ),
      ),
    );
    _refreshNext();
  }

  /// Opens the journey builder on [page], on [idea]'s steps, on a [draft]
  /// left unsaved, or on the site's base URL.
  Future<void> _openJourneyBuilder({ScannedPage? page, JourneyIdea? idea, Draft? draft}) async {
    final scan = _project.scan == null
        ? null
        : ref.read(savedScanProvider(_project.path)).valueOrNull;
    await _frame.push(
      FrameRoute.item(
        section: () => FrameSection.journeys,
        label: draft?.title ?? idea?.title ?? 'New journey',
        help: HelpTopic.journeyBuilder,
        working: true,
        builder: (_) => JourneyBuilderScreen(
          project: _project,
          startUrl: draft?.page ?? idea?.steps.first.url ?? page?.url ?? _project.baseUrl,
          idea: idea,
          draft: draft,
          pages: {for (final p in scan?.pages ?? const <ScannedPage>[]) p.url: p},
          onClose: _frame.close,
          onProjectUpdated: _contentUpdated,
          onRunTest: (testPath) => _openResults(testPath, start: ResultsStart.run),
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
    Draft? draft,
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
          draft: draft,
          onClose: _frame.close,
          onProjectUpdated: _contentUpdated,
          onRunTest: (testPath) => _openResults(testPath, start: ResultsStart.run),
          returnLabel: page == null ? 'Back to project' : 'Back to page',
        ),
      ),
    );
    _refreshNext();
  }

  /// Whether a saved test is being read to be changed: a second click on
  /// Edit then does nothing.
  bool _openingEdit = false;

  /// Opens the saved test at [testPath] in the builder that made it. Answers
  /// whether to run it now; a change saved without a run can be taken back.
  Future<bool> _edit(String testPath) async {
    if (_openingEdit) return false;
    _openingEdit = true;
    final SavedTestFile test;
    try {
      test = await ref.read(apiProvider).loadTest(projectPath: _project.path, test: testPath);
    } catch (e) {
      _showSnack(plainError(e));
      return false;
    } finally {
      _openingEdit = false;
    }
    if (!mounted) return false;
    final journey = test.journey ||
        (test.test['flow'] as List).where((s) => (s as Map)['kind'] == 'visit').length > 1;
    final scan = _project.scan == null
        ? null
        : ref.read(savedScanProvider(_project.path)).valueOrNull;
    var changed = false;
    var runNow = false;
    void done({required bool saved, required bool run}) {
      changed = saved;
      runNow = run;
    }

    _frame.messenger.clearSnackBars();
    await _frame.push(
      FrameRoute.item(
        section: () => journey ? FrameSection.journeys : FrameSection.tests,
        label: 'Edit ${test.name}',
        help: journey ? HelpTopic.journeyBuilder : HelpTopic.testBuilder,
        working: true,
        builder: (_) => journey
            ? JourneyBuilderScreen(
                project: _project,
                startUrl: test.start,
                edit: test,
                onEdited: done,
                pages: {for (final p in scan?.pages ?? const <ScannedPage>[]) p.url: p},
                onClose: _frame.close,
                onProjectUpdated: _contentUpdated,
              )
            : TestBuilderScreen(
                project: _project,
                edit: test,
                onEdited: done,
                onClose: _frame.close,
                onProjectUpdated: _contentUpdated,
              ),
      ),
    );
    if (!mounted) return false;
    _refreshNext();
    if (changed && !runNow) {
      _frame.messenger
        ..clearSnackBars()
        ..showSnackBar(SnackBar(
          content: Text('Saved the changes to ${test.name}.'),
          persist: false,
          duration: noticeTime,
          action: SnackBarAction(label: 'Undo', onPressed: () => unawaited(_undoEdit(test))),
        ));
    }
    return runNow;
  }

  /// Puts back the test as it was before its last edit.
  Future<void> _undoEdit(SavedTestFile test) async {
    try {
      final saved = await ref.read(apiProvider).saveTest(
            projectPath: _project.path,
            test: test.test,
            filename: test.path,
            force: true,
          );
      if (!mounted) return;
      _contentUpdated(saved.project);
      _showSnack('${test.name} is as it was before.');
    } catch (e) {
      _showSnack(plainError(e));
    }
  }

  /// Edits a test from a list, and opens its results when it is to run.
  Future<void> _editAndRun(String testPath) async {
    if (await _edit(testPath) && mounted) await _openResults(testPath, start: ResultsStart.run);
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
          .showSnackBar(SnackBar(content: Text(plainError(e))));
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
        ? 'None: requests to form services are blocked'
        : sandboxes.join('\n');
  }

  String _environmentText() {
    final env = _project.resolvedEnvironment;
    if (env == null) return 'Not known yet';
    final how = env.source == 'project' ? 'set on this project' : 'worked out from its address';
    return '${env.environment} · ${env.host} ($how)';
  }

  String _successText() {
    final parts = [
      if (_project.successSelector != null) 'element ${_project.successSelector}',
      if (_project.successText != null) 'text "${_project.successText}"',
    ];
    return parts.isEmpty ? 'None set: only the usual WordPress and Drupal signs count' : parts.join(' · ');
  }

  /// Opens the results of [testPath], as [start] says, or with [attach]
  /// following a run job already going.
  Future<void> _openResults(String testPath,
      {ResultsStart start = ResultsStart.ready, String? attach}) async {
    await _frame.push(
      FrameRoute.item(
        section: () => _sectionOf(testPath),
        label: testNameOf(testPath),
        help: HelpTopic.results,
        working: true,
        builder: (_) => ResultsScreen(
          project: _project,
          testPath: testPath,
          start: start,
          attachJobId: attach,
          onEdit: () => _edit(testPath),
        ),
      ),
    );
    _refreshNext();
  }

  /// Searches the project and opens what is chosen, in the section that
  /// lists it.
  Future<void> _jump() async {
    final target = await showDialog<JumpTarget>(
      context: context,
      builder: (_) => JumpDialog(targets: _jumpTargets),
    );
    if (target != null && mounted) target.open();
  }

  /// The frame's screens, then the project's pages, tests, journeys, and
  /// latest runs. Each opens as a click on it in its section does.
  List<JumpTarget> _jumpTargets(WidgetRef ref) {
    final facts = {
      for (final t in _allFacts(ref) ?? const <ProjectTestFacts>[]) t.path: t,
    };
    final pages = _project.scan == null
        ? const <ScannedPage>[]
        : ref.watch(savedScanProvider(_project.path)).valueOrNull?.pages ?? const <ScannedPage>[];
    final now = DateTime.now();
    JumpTarget test(String path, FrameSection section, String kind) => JumpTarget(
          id: '${section.name}-$path',
          kind: kind,
          icon: section.icon,
          label: facts[path]?.name ?? testNameOf(path),
          detail: switch (facts[path]) {
            final t? when section == FrameSection.runs => agoLabel(t.ranAt!, now),
            final t? => testKindLabel(t),
            null => '',
          },
          open: () {
            if (_frame.goTo(section)) _openLatest(path);
          },
        );
    bool journey(String path) => facts[path]?.journey ?? false;
    return [
      for (final s in FrameSection.values)
        JumpTarget(
          id: s.name,
          kind: 'Screen',
          icon: s.icon,
          label: s.label,
          open: () => _frame.goTo(s),
        ),
      for (final p in pages)
        JumpTarget(
          id: 'pages-${p.url}',
          kind: 'Page',
          icon: FrameSection.pages.icon,
          label: p.label,
          detail: p.label == p.path ? '' : p.path,
          addresses: [p.path, p.url],
          open: () {
            if (_frame.goTo(FrameSection.pages)) _openPage(p);
          },
        ),
      for (final t in _project.tests)
        if (!journey(t)) test(t, FrameSection.tests, 'Test'),
      for (final t in _project.tests)
        if (journey(t)) test(t, FrameSection.journeys, 'Journey'),
      for (final t in _latestRuns(ref)) test(t.path, FrameSection.runs, 'Run'),
    ];
  }

  /// Follows a run Claude started, on top of what is open.
  Future<void> watchRun(WatchedRun run) => _openResults(run.testPath, attach: run.jobId);

  @override
  Widget build(BuildContext context) {
    final path = _project.path;
    ref.listen<ScanState>(scanControllerProvider(path), _onScanState);
    final scanState = ref.watch(scanControllerProvider(path));
    final next = ref.watch(nextUpProvider(path)).valueOrNull;
    final facts = next?.tests ?? const <ProjectTestFacts>[];
    final journeys = facts.where((t) => t.journey).length;
    final scanned = _scanned(ref);
    final pageCount = !scanned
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
      wentWrong: facts.any((t) => t.attention && (t.result?.wentWrong ?? false)),
      onProjects: widget.onClose,
      onBack: widget.onBack ?? widget.onClose,
      onJump: _jump,
      scanBox: (shrunk) => ScanBox(
        shrunk: shrunk,
        state: scanState,
        hasScan: scanned,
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
            builder: (context, ref, _) => ReadingScroll(
              children: switch (section) {
                FrameSection.overview => _overview(context, ref),
                FrameSection.pages => _pages(context, ref),
                FrameSection.tests => _tests(ref),
                FrameSection.journeys => _journeys(ref),
                FrameSection.runs => _runs(ref),
                FrameSection.settings => _settings(context, ref),
              },
            ),
          ),
        ),
      );

  /// A button that is filled when it is what its screen is for.
  Widget _button(String label, IconData icon, VoidCallback? onPressed, {required bool filled}) {
    final child = Text(label);
    return filled
        ? FilledButton.icon(onPressed: onPressed, icon: Icon(icon, size: 18), label: child)
        : OutlinedButton.icon(onPressed: onPressed, icon: Icon(icon, size: 18), label: child);
  }

  Widget _newJourneyButton({required bool filled}) =>
      _button('New journey', Icons.route, _openJourneyBuilder, filled: filled);

  Widget _newTestButton(WidgetRef ref, {bool filled = true}) =>
      _button('New test', Icons.add, _scanned(ref) ? _openTestBuilder : null, filled: filled);

  /// What was left unsaved, of one [kind] or of both.
  Widget _drafts(WidgetRef ref, [DraftKind? kind]) => DraftsSection(
        drafts: ref.watch(draftsProvider).of(_project.path, kind),
        onOpen: (d) => switch (d) {
          Draft(:final test?) => _editAndRun(test),
          Draft(kind: DraftKind.journey) => _openJourneyBuilder(draft: d),
          _ => _openTestBuilder(draft: d),
        },
        onRemove: (d) {
          final drafts = ref.read(draftsProvider)..drop(d.id);
          _frame.messenger
            ..clearSnackBars()
            ..showSnackBar(SnackBar(
              content: Text(d.test == null
                  ? 'Threw away the draft of ${d.title}.'
                  : 'Threw away the changes to ${d.title}.'),
              persist: false,
              duration: noticeTime,
              action: SnackBarAction(label: 'Undo', onPressed: () => drafts.keep(d)),
            ));
        },
      );

  /// What the engine says of each test; null until it has answered.
  List<ProjectTestFacts>? _allFacts(WidgetRef ref) =>
      ref.watch(nextUpProvider(_project.path)).valueOrNull?.tests;

  /// The scan's pages by URL, for their pictures; none without a scan.
  PagesByUrl _pagesByUrl(WidgetRef ref) => {
        if (_project.scan != null)
          for (final p in ref.watch(savedScanProvider(_project.path)).valueOrNull?.pages ??
              const <ScannedPage>[])
            p.url: p,
      };

  Widget _head(String title, [List<Widget> actions = const []]) => Padding(
        padding: const EdgeInsets.only(bottom: FuzzSpace.lg),
        child: ScreenHeader(title: title, actions: actions),
      );

  /// Opens a test's results: its latest run, when it has one.
  void _openLatest(String testPath) => unawaited(_openResults(
        testPath,
        start: _facts(testPath)?.ranAt == null ? ResultsStart.ready : ResultsStart.latest,
      ));

  Widget _table(WidgetRef ref, List<String> tests, {bool run = true}) => TestTable(
        tests: tests,
        facts: _allFacts(ref),
        pages: _pagesByUrl(ref),
        onOpen: _openLatest,
        onRun: run ? _openResults : null,
        onEdit: run ? _editAndRun : null,
      );

  Widget _noTests({bool offered = false}) => FuzzStateCard(
        kind: FuzzStateKind.empty,
        title: 'No tests yet',
        message: offered
            ? '"Test it" above drafts one for a form. "New test" builds one from any page.'
            : 'Open a page under Pages, or use "New test", to build one.',
      );

  /// What needs the user, then every test, then the journey ideas.
  List<Widget> _overview(BuildContext context, WidgetRef ref) {
    final c = context.fuzz;
    final scanState = ref.watch(scanControllerProvider(_project.path));
    final next = ref.watch(nextUpProvider(_project.path));
    final scanned = _scanned(ref);
    // The quickest way to a first test is the starter test for a form.
    final first = _project.tests.isEmpty;
    final offered =
        first && (next.valueOrNull?.items.any((i) => i.action == 'test-form') ?? false);
    final waiting = first && ((next.isLoading && !next.hasValue) || scanState.isBusy);
    const gap = SizedBox(height: 28);
    return [
      ScreenHeader(title: 'Overview', actions: [
        _newJourneyButton(filled: false),
        const SizedBox(width: FuzzSpace.md),
        _newTestButton(ref, filled: scanned && !offered && !waiting),
      ]),
      SelectableText(
        _project.baseUrl,
        style: FuzzText.mono.copyWith(color: c.textSecondary),
      ),
      ..._scanError(ref, scanState),
      const SizedBox(height: FuzzSpace.xl),
      _drafts(ref),
      if (!scanned) ...[
        _noScan(scanState),
        const SizedBox(height: FuzzSpace.md),
        _loginPanel(scanState),
      ],
      if (scanned || (next.valueOrNull?.items.isNotEmpty ?? false)) ...[
        if (!scanned) gap,
        NextUpSection(
          next: next.valueOrNull,
          loading: next.isLoading,
          scanning: scanState.isBusy,
          pages: _pagesByUrl(ref),
          leadWithForm: offered,
          onRetry: _refreshNext,
          onAction: _doNext,
        ),
      ],
      if (scanned || _project.tests.isNotEmpty) ...[
        gap,
        Text('Tests', style: FuzzText.title.copyWith(color: c.textPrimary)),
        const SizedBox(height: FuzzSpace.sm),
        if (first) _noTests(offered: offered) else _table(ref, _project.tests),
      ],
      if (scanned) ..._ideas(ref, gap),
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
          message: 'Pages appear under Pages as they are found.',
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

  List<Widget> _tests(WidgetRef ref) {
    final journeys = {
      for (final t in _allFacts(ref) ?? const <ProjectTestFacts>[]) if (t.journey) t.path,
    };
    final tests = _project.tests.where((t) => !journeys.contains(t)).toList();
    return [
      _head('Tests', [_newTestButton(ref)]),
      _drafts(ref, DraftKind.test),
      if (tests.isEmpty) _noTests() else _table(ref, tests),
    ];
  }

  List<Widget> _journeys(WidgetRef ref) {
    final journeys = [
      for (final t in _allFacts(ref) ?? const <ProjectTestFacts>[]) if (t.journey) t.path,
    ];
    return [
      _head('Journeys', [_newJourneyButton(filled: true)]),
      _drafts(ref, DraftKind.journey),
      if (journeys.isEmpty)
        const FuzzStateCard(
          kind: FuzzStateKind.empty,
          title: 'No journeys yet',
          message: 'A journey is a test that moves through several pages. '
              '"New journey" builds one by walking the site.',
        )
      else
        _table(ref, journeys),
      if (_project.scan != null) ..._ideas(ref, const SizedBox(height: 28)),
    ];
  }

  /// The tests that have run, the newest run first.
  List<ProjectTestFacts> _latestRuns(WidgetRef ref) => [
        for (final t in _allFacts(ref) ?? const <ProjectTestFacts>[]) if (t.ranAt != null) t,
      ]..sort((a, b) => b.ranAt!.compareTo(a.ranAt!));

  /// Each test's latest run, the newest first.
  List<Widget> _runs(WidgetRef ref) {
    final runs = _latestRuns(ref);
    return [
      _head('Runs'),
      if (runs.isEmpty)
        const FuzzStateCard(
          kind: FuzzStateKind.empty,
          title: 'No runs yet',
          message: 'Each test\'s latest run is listed here.',
        )
      else
        _table(ref, [for (final t in runs) t.path], run: false),
    ];
  }

  /// Why the last scan failed, and what is kept. The sidebar says the rest.
  List<Widget> _scanError(WidgetRef ref, ScanState state) {
    if (state.phase != ScanPhase.error) return const [];
    final found = state.pagesFound.length;
    final kept = switch (found) {
      0 when _scanned(ref) => ' The pages from the last scan are kept.',
      0 => '',
      1 => ' The page it found is kept.',
      _ => ' The $found pages it found are kept.',
    };
    return [
      const SizedBox(height: FuzzSpace.md),
      FuzzErrorBanner(
        message: '${plainError(state.errorMessage ?? 'The scan failed.')}$kept',
        details: state.errorMessage,
      ),
    ];
  }

  /// What the saved scan says a login kept from it, or that it did not
  /// finish; null when there is nothing to say. [login] is whether logging
  /// in is what to do about it.
  ({String text, bool login})? _scanNote(SavedScan saved, ScanState state) {
    if (saved.loginExpired) {
      return (
        text: 'The saved login no longer works, so the scan saw only public '
            'pages. Log in again, then re-scan.',
        login: true,
      );
    }
    final n = saved.loginRequiredCount;
    if (n > 0) {
      final pages = n == 1 ? '1 page' : '$n pages';
      final them = n == 1 ? 'it' : 'them';
      if (!saved.loggedIn && _project.hasLogin) {
        return (
          text: '$pages asked for a login in the last scan. Re-scan with the '
              'saved login to see what is behind $them.',
          login: false,
        );
      }
      return saved.loggedIn
          ? (
              text: '$pages asked for a login even though the scan was logged in. The '
                  'account may not have access, or the site ended the session.',
              login: true,
            )
          : (
              text: '$pages asked for a login. Log in, then re-scan to see what '
                  'is behind $them.',
              login: true,
            );
    }
    if (saved.incomplete && state.phase == ScanPhase.idle) {
      return (
        text: 'The last scan stopped before it finished, so some pages may be '
            'missing. Re-scan for the rest.',
        login: false,
      );
    }
    return null;
  }

  Widget _noteCard(BuildContext context, ({String text, bool login}) note, ScanState scanState) {
    final c = context.fuzz;
    return Container(
      key: const Key('scan-note'),
      margin: const EdgeInsets.only(bottom: FuzzSpace.md),
      padding: const EdgeInsets.all(FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface1,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
      ),
      child: Row(children: [
        Icon(note.login ? Icons.lock_outline : Icons.info_outline,
            size: 18, color: c.textSecondary),
        const SizedBox(width: FuzzSpace.sm),
        Expanded(
          child: Text(note.text, style: FuzzText.body.copyWith(color: c.textPrimary)),
        ),
        if (note.login) ...[
          const SizedBox(width: FuzzSpace.sm),
          OutlinedButton(
            key: const Key('note-log-in'),
            onPressed: scanState.isBusy ? null : _logIn,
            child: Text(_project.hasLogin ? 'Log in again…' : 'Log in…'),
          ),
        ],
      ]),
    );
  }

  /// The scan's notes and the page tree, with the tests on each page.
  List<Widget> _pages(BuildContext context, WidgetRef ref) {
    final scanState = ref.watch(scanControllerProvider(_project.path));
    if (!_scanned(ref)) {
      return [
        _head('Pages'),
        ..._scanError(ref, scanState),
        if (scanState.phase == ScanPhase.error) const SizedBox(height: FuzzSpace.md),
        _noScan(scanState),
      ];
    }
    final provider = savedScanProvider(_project.path);
    return [
      ..._scanError(ref, scanState),
      if (scanState.phase == ScanPhase.error) const SizedBox(height: FuzzSpace.md),
      ...ref.watch(provider).when(
            loading: () => const [
              FuzzStateCard(
                kind: FuzzStateKind.loading,
                title: 'Loading pages…',
                message: 'Reading the saved scan.',
              ),
            ],
            error: (e, _) => [
              FuzzErrorBanner(message: rawError(e)),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => ref.invalidate(provider),
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Try again'),
                ),
              ),
            ],
            data: (saved) => [
              if (_scanNote(saved, scanState) case final note?)
                _noteCard(context, note, scanState),
              if (saved.pages.isEmpty && scanState.isBusy)
                const FuzzStateCard(
                  kind: FuzzStateKind.loading,
                  title: 'Scanning…',
                  message: 'Pages appear here as they are found.',
                )
              else
                PagesSection(
                  key: const Key('pages-section'),
                  pages: saved.pages,
                  onOpenPage: _openPage,
                  facts: _allFacts(ref),
                  onOpenTest: _openLatest,
                  onRunTest: _openResults,
                  onRemovePage: _removePage,
                  removedPages: saved.removedPages,
                  onRestorePages: _restorePages,
                  onAddPage: scanState.isBusy ? null : _addPage,
                  marks: ref.watch(nextUpProvider(_project.path)).valueOrNull?.marks ?? const {},
                ),
            ],
          ),
    ];
  }

  /// The scan's journey ideas after [gap], when it has any. Ideas that can't
  /// be read are left out: Pages says what is wrong with the scan.
  List<Widget> _ideas(WidgetRef ref, Widget gap) {
    final ideas = ref.watch(journeyIdeasProvider(_project.path)).valueOrNull ?? const [];
    if (ideas.isEmpty) return const [];
    return [
      gap,
      JourneyIdeasSection(
        ideas: ideas,
        pages: _pagesByUrl(ref),
        onOpenIdea: (idea) => _openJourneyBuilder(idea: idea),
      ),
    ];
  }

  List<Widget> _settings(BuildContext context, WidgetRef ref) {
    final scanState = ref.watch(scanControllerProvider(_project.path));
    const gap = SizedBox(height: FuzzSpace.md);
    return [
      _head('Settings'),
      _settingsCard(
        [
          _row(context, 'Name', _project.name),
          _row(context, 'Environment', _environmentText()),
          _row(context, 'Success signal', _successText()),
        ],
        _settingsButton('settings-edit', 'Edit', Icons.tune, _editSettings),
      ),
      gap,
      _loginPanel(scanState),
      gap,
      _settingsCard(
        [
          _row(context, 'Scan starts at', _project.baseUrl),
          _row(context, 'Scan settings', _scanText()),
        ],
        _settingsButton('settings-scan', 'Change and scan…', Icons.travel_explore,
            scanState.isBusy ? null : _scanSettings),
      ),
      gap,
      _settingsCard(
        [_row(context, 'Form service sandboxes', _sandboxesText())],
        _settingsButton('settings-sandboxes', 'Edit sandboxes', Icons.dns_outlined, _editSandboxes),
      ),
      gap,
      _settingsCard([
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Project file',
                style: FuzzText.label.copyWith(color: context.fuzz.textMuted)),
            const SizedBox(height: 2),
            RevealPath(
              key: const Key('reveal-project'),
              path: _project.path,
              label: _project.path.split('/').last,
            ),
          ],
        ),
        _row(context, 'Scan file', _project.scan ?? 'Not saved yet'),
      ]),
    ];
  }

  /// The limits the next scan starts with, in words.
  String _scanText() {
    final changes = scanSettingChanges(
      depth: _bounds.maxDepth,
      delay: _bounds.rateLimit,
      ignoreRobots: _bounds.ignoreRobots,
      otherHosts: _bounds.allowCrossOrigin,
      sitemap: _bounds.useSitemap,
      pictures: _bounds.pagePictures,
    );
    return [
      'at most ${pagesLabel(_bounds.maxPages)}',
      if (changes.isEmpty) 'the rest at their defaults' else ...changes,
    ].join(' · ');
  }

  Widget _settingsButton(String key, String label, IconData icon, VoidCallback? onPressed) =>
      OutlinedButton.icon(
        key: Key(key),
        onPressed: onPressed,
        icon: Icon(icon, size: 16),
        label: Text(label),
      );

  /// Settings with the [button] that changes them, beside them or, where
  /// there is no room, below.
  Widget _settingsCard(List<Widget> rows, [Widget? button]) => FuzzListCard(children: [
        Padding(
          padding: const EdgeInsets.all(FuzzSpace.lg),
          child: LayoutBuilder(builder: (context, box) {
            final below = box.maxWidth < 420;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final (i, row) in [...rows, if (below) ?button].indexed) ...[
                        if (i > 0) const SizedBox(height: FuzzSpace.md),
                        row,
                      ],
                    ],
                  ),
                ),
                if (!below && button != null) ...[const SizedBox(width: FuzzSpace.md), button],
              ],
            );
          }),
        ),
      ]);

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

class _SettingsDialogState extends State<_SettingsDialog> with EnterSubmits<_SettingsDialog> {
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
  VoidCallback? get onSubmit => () => Navigator.of(context).pop(_changes());

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final resolved = widget.project.resolvedEnvironment;
    final autoLabel = resolved != null && resolved.source != 'project'
        ? 'Auto: ${resolved.environment}, going by the address'
        : 'Auto: go by the address';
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
              isExpanded: true,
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
              'On production, the live site, Fuzzmark refuses to submit forms '
              'or send security values. Choose staging or local only for a '
              'test copy.',
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _selector,
              decoration: const InputDecoration(
                labelText: 'Element shown after a successful submit (optional)',
                hintText: '.contact-thanks',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _text,
              decoration: const InputDecoration(
                labelText: 'Text shown after a successful submit (optional)',
                hintText: 'Your message has been sent',
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Either one tells Fuzzmark that the site took a value. It knows '
              'the usual signs of WordPress and Drupal forms without them. '
              'The element is a CSS selector.',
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

class _SandboxesDialogState extends State<SandboxesDialog> with EnterSubmits<SandboxesDialog> {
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
        _error = plainError(e);
      });
    }
  }

  @override
  VoidCallback? get onSubmit => _saving ? null : _save;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return AlertDialog(
      title: const Text('Form service sandboxes'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'A form that sends to a service such as HubSpot or Marketo '
              'reaches your real account there from every copy of the site, '
              'so test runs block it. List the sandbox accounts that are safe '
              'to send test data to, one address pattern per line, without '
              'https://.',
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
              'portal id or a form id: most services share their hosts across '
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

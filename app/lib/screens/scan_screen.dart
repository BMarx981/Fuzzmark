import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../state/providers.dart';
import '../state/scan_controller.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';
import 'login_panel.dart';

class ScanScreen extends ConsumerStatefulWidget {
  const ScanScreen({
    super.key,
    required this.project,
    required this.onClose,
    required this.onProjectUpdated,
    required this.onSwitchProject,
    this.autoStart = false,
  });

  final FuzzmarkProject project;
  final VoidCallback onClose;
  final ValueChanged<FuzzmarkProject> onProjectUpdated;
  final Future<void> Function(FuzzmarkProject) onSwitchProject;

  /// Starts a scan with the default bounds as soon as the screen opens.
  final bool autoStart;

  @override
  ConsumerState<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends ConsumerState<ScanScreen> {
  final _maxDepth = TextEditingController(text: '3');
  final _maxPages = TextEditingController(text: '50');
  final _rateLimit = TextEditingController(text: '0.0');
  late final TextEditingController _baseUrl =
      TextEditingController(text: widget.project.baseUrl);
  late String _persistedBaseUrl = widget.project.baseUrl;
  late FuzzmarkProject _project = widget.project;
  bool _ignoreRobots = false;
  bool _allowCrossOrigin = false;
  bool _showBounds = false;

  bool _saving = false;
  String? _localError;
  final Set<String> _selected = <String>{};

  String get _projectPath => widget.project.path;

  ScanController get _controller =>
      ref.read(scanControllerProvider(_projectPath).notifier);

  @override
  void initState() {
    super.initState();
    if (widget.autoStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _runScan();
      });
    }
  }

  @override
  void dispose() {
    _maxDepth.dispose();
    _maxPages.dispose();
    _rateLimit.dispose();
    _baseUrl.dispose();
    super.dispose();
  }

  CrawlBoundsRequest? _readBounds() {
    final depth = int.tryParse(_maxDepth.text.trim());
    final pages = int.tryParse(_maxPages.text.trim());
    final rate = double.tryParse(_rateLimit.text.trim());
    if (depth == null || depth < 0) {
      _showError('Max depth must be a non-negative integer');
      return null;
    }
    if (pages == null || pages <= 0) {
      _showError('Max pages must be a positive integer');
      return null;
    }
    if (rate == null || rate < 0) {
      _showError('Rate limit must be a non-negative number');
      return null;
    }
    return CrawlBoundsRequest(
      maxDepth: depth,
      maxPages: pages,
      rateLimit: rate,
      ignoreRobots: _ignoreRobots,
      allowCrossOrigin: _allowCrossOrigin,
    );
  }

  void _projectUpdated(FuzzmarkProject updated) {
    widget.onProjectUpdated(updated);
    setState(() => _project = updated);
  }

  /// Saves an edited base URL to the project; false when that failed.
  Future<bool> _persistBaseUrl() async {
    final url = _baseUrl.text.trim();
    if (url.isEmpty) {
      _showError('Base URL must not be empty');
      return false;
    }
    if (url == _persistedBaseUrl) return true;
    try {
      final updated = await ref.read(apiProvider).setBaseUrl(
            projectPath: widget.project.path,
            baseUrl: url,
          );
      if (!mounted) return false;
      _projectUpdated(updated);
      setState(() => _persistedBaseUrl = updated.baseUrl);
      return true;
    } on EngineApiException catch (e) {
      _setLocalError(e.message);
    } catch (e) {
      _setLocalError(e.toString());
    }
    return false;
  }

  Future<void> _runScan() async {
    final bounds = _readBounds();
    if (bounds == null) return;
    setState(() {
      _localError = null;
      _selected.clear();
    });
    if (!await _persistBaseUrl()) return;
    _controller.reset();
    await _controller.start(bounds);
  }

  Future<void> _logIn() async {
    setState(() => _localError = null);
    if (!await _persistBaseUrl() || !mounted) return;
    final updated = await showDialog<FuzzmarkProject>(
      context: context,
      barrierDismissible: false,
      builder: (_) => LoginDialog(project: _project),
    );
    if (updated == null || !mounted) return;
    _projectUpdated(updated);
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Login saved. Scan to reach the pages behind it.')));
  }

  Future<void> _removeLogin() async {
    setState(() => _localError = null);
    try {
      final updated = await ref.read(apiProvider).clearLogin(_projectPath);
      if (mounted) _projectUpdated(updated);
    } on EngineApiException catch (e) {
      _setLocalError(e.message);
    } catch (e) {
      _setLocalError(e.toString());
    }
  }

  Future<void> _cancelScan() => _controller.cancel();

  /// Saves the selected pages to the project; false when that failed.
  Future<bool> _savePages() async {
    final result = ref.read(scanControllerProvider(_projectPath)).result;
    if (result == null) return false;
    if (_selected.isEmpty) {
      _showError('Select at least one page before saving');
      return false;
    }
    setState(() {
      _saving = true;
      _localError = null;
    });
    final filtered = _filteredSiteMap(result, _selected);
    try {
      final updated = await ref.read(apiProvider).saveScan(
            projectPath: widget.project.path,
            siteMap: filtered,
          );
      if (!mounted) return false;
      _projectUpdated(updated);
      return true;
    } on EngineApiException catch (e) {
      _setLocalError(e.message);
    } catch (e) {
      _setLocalError(e.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    return false;
  }

  Future<void> _saveSelection() async {
    if (!await _savePages() || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text('Saved ${_pageCount(_selected.length)}. '
              'Use "New test" to build a test for one.')),
    );
    widget.onClose();
  }

  /// Asks what to do with a finished scan that isn't saved; null to stay.
  /// Answers discard without asking when there is nothing to lose.
  Future<_LeaveChoice?> _askAboutUnsaved() async {
    final result = ref.read(scanControllerProvider(_projectPath)).result;
    if (result == null || !_hasUnsavedPages(result)) {
      return _LeaveChoice.discard;
    }
    return showDialog<_LeaveChoice>(
      context: context,
      builder: (_) => _LeaveDialog(
        pageCount: result.pages.length,
        selectedCount: _selected.length,
        hasSavedScan: _project.scan != null,
      ),
    );
  }

  /// Closes the screen, asking first when that would lose a finished scan.
  Future<void> _leave() async {
    final choice = await _askAboutUnsaved();
    if (!mounted) return;
    switch (choice) {
      case _LeaveChoice.save:
        await _saveSelection();
      case _LeaveChoice.discard:
        widget.onClose();
      case null:
        break;
    }
  }

  /// Creates a project for the edited URL and opens it in place of this one,
  /// which keeps its own URL and, if the user saves it, this scan.
  Future<void> _saveAsNewProject() async {
    final draft = await showDialog<_SaveAsDraft>(
      context: context,
      builder: (_) => _SaveAsDialog(
        initialName: widget.project.name,
        initialBaseUrl: _baseUrl.text.trim().isEmpty
            ? widget.project.baseUrl
            : _baseUrl.text.trim(),
      ),
    );
    if (draft == null || !mounted) return;
    final choice = await _askAboutUnsaved();
    if (choice == null || !mounted) return;
    if (choice == _LeaveChoice.save && !await _savePages()) return;
    if (!mounted) return;
    setState(() {
      _saving = true;
      _localError = null;
    });
    try {
      final created = await ref.read(apiProvider).initProject(
            path: draft.path,
            name: draft.name,
            baseUrl: draft.baseUrl,
          );
      if (!mounted) return;
      await widget.onSwitchProject(created);
    } on EngineApiException catch (e) {
      _setLocalError(e.message);
    } catch (e) {
      _setLocalError(e.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _setLocalError(String message) {
    if (!mounted) return;
    setState(() => _localError = message);
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  void _toggleAll(bool value) {
    final result = ref.read(scanControllerProvider(_projectPath)).result;
    if (result == null) return;
    setState(() {
      _selected.clear();
      if (value) {
        for (final p in result.pages) {
          if (p.isReachable) _selected.add(p.url);
        }
      }
    });
  }

  void _onControllerState(ScanState? prev, ScanState next) {
    final prevResult = prev?.result;
    final nextResult = next.result;
    if (nextResult != null && !identical(prevResult, nextResult)) {
      setState(() {
        _selected
          ..clear()
          ..addAll(
            nextResult.pages
                .where((p) => p.isReachable)
                .map((p) => p.url),
          );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<ScanState>(
      scanControllerProvider(_projectPath),
      _onControllerState,
    );
    final state = ref.watch(scanControllerProvider(_projectPath));
    final busy = state.isBusy || _saving;
    return PopScope(
      canPop: !busy && !_hasUnsavedPages(state.result),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !busy) _leave();
      },
      child: _scaffold(context, state, busy),
    );
  }

  Widget _scaffold(BuildContext context, ScanState state, bool busy) {
    final c = context.fuzz;
    final errorMessage = _localError ?? state.errorMessage;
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
          onPressed: busy ? null : _leave,
        ),
        title: Text('Scan — ${widget.project.name}',
            style: FuzzText.title.copyWith(color: c.textPrimary)),
        actions: [
          if (busy)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: c.accentFill),
              ),
            ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 840),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(context, state),
                const SizedBox(height: 12),
                LoginPanel(
                  project: _project,
                  enabled: !busy,
                  onLogIn: _logIn,
                  onRemove: _removeLogin,
                ),
                const SizedBox(height: 12),
                _boundsPanel(context, busy),
                const SizedBox(height: 12),
                if (errorMessage != null) ...[
                  FuzzErrorBanner(message: errorMessage),
                  const SizedBox(height: FuzzSpace.sm),
                ],
                if (state.phase == ScanPhase.cancelled) ...[
                  _statusBanner(context,
                      icon: Icons.stop_circle_outlined,
                      text: 'Scan cancelled'),
                  const SizedBox(height: FuzzSpace.sm),
                ],
                if (state.isBusy)
                  LinearProgressIndicator(
                    minHeight: 4,
                    backgroundColor: c.surface1,
                    valueColor: AlwaysStoppedAnimation(c.accentFill),
                  ),
                Expanded(child: _results(context, state)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, ScanState state) {
    final c = context.fuzz;
    final busy = state.isBusy || _saving;
    final result = state.result;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.all(8),
                child: TextField(
                  controller: _baseUrl,
                  enabled: !busy,
                  decoration: const InputDecoration(
                    labelText: 'Base URL',
                    isDense: true,
                  ),
                  style: FuzzText.mono.copyWith(color: c.textPrimary),
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _baseUrl.text.trim() == _persistedBaseUrl
                    ? 'Crawl the project base URL to discover pages.'
                    : 'URL will be saved to the project when you start the scan.',
                style: FuzzText.caption.copyWith(color: c.textMuted),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (state.isBusy)
                OutlinedButton.icon(
                  onPressed: state.handle == null ? null : _cancelScan,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('Cancel'),
                )
              else
                FilledButton.icon(
                  onPressed: _saving ? null : _runScan,
                  icon: const Icon(Icons.travel_explore),
                  label: Text(result == null ? 'Start scan' : 'Re-scan'),
                ),
              if (_baseUrl.text.trim() != _persistedBaseUrl) ...[
                const SizedBox(height: 6),
                TextButton.icon(
                  onPressed: busy ? null : _saveAsNewProject,
                  icon: const Icon(Icons.save_as, size: 18),
                  label: const Text('Save as new project…'),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _boundsPanel(BuildContext context, bool busy) {
    final c = context.fuzz;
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
          initiallyExpanded: _showBounds,
          onExpansionChanged: (v) => setState(() => _showBounds = v),
          tilePadding: const EdgeInsets.symmetric(horizontal: 16),
          collapsedIconColor: c.textSecondary,
          iconColor: c.textSecondary,
          title: Text('Crawl bounds',
              style: FuzzText.heading.copyWith(color: c.textPrimary)),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              'depth ${_maxDepth.text} · pages ${_maxPages.text}'
              '${_ignoreRobots ? " · ignore robots" : ""}'
              '${_allowCrossOrigin ? " · cross-origin" : ""}',
              style: FuzzText.caption.copyWith(color: c.textMuted),
            ),
          ),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: TextField(
                            controller: _maxDepth,
                            enabled: !busy,
                            decoration: const InputDecoration(labelText: 'Max depth'),
                            keyboardType: TextInputType.number,
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: TextField(
                            controller: _maxPages,
                            enabled: !busy,
                            decoration: const InputDecoration(labelText: 'Max pages'),
                            keyboardType: TextInputType.number,
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: TextField(
                            controller: _rateLimit,
                            enabled: !busy,
                            decoration:
                                const InputDecoration(labelText: 'Rate limit (s)'),
                            keyboardType: TextInputType.number,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    dense: true,
                    value: _ignoreRobots,
                    enabled: !busy,
                    title: Text('Ignore robots.txt',
                        style:
                            FuzzText.body.copyWith(color: c.textPrimary)),
                    onChanged: (v) => setState(() => _ignoreRobots = v ?? false),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    dense: true,
                    value: _allowCrossOrigin,
                    enabled: !busy,
                    title: Text('Allow cross-origin links',
                        style:
                            FuzzText.body.copyWith(color: c.textPrimary)),
                    onChanged: (v) =>
                        setState(() => _allowCrossOrigin = v ?? false),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _results(BuildContext context, ScanState state) {
    final c = context.fuzz;
    final result = state.result;
    if (result == null) {
      if (state.isBusy) {
        return _liveScanBody(context, state);
      }
      return FuzzStateCard(
        kind: FuzzStateKind.empty,
        title: 'No scan yet',
        message: 'Adjust crawl bounds and start a scan.',
        actionLabel: 'Start scan',
        actionIcon: Icons.travel_explore,
        onAction: _runScan,
      );
    }
    final allSelected = result.pages
        .where((p) => p.isReachable)
        .every((p) => _selected.contains(p.url));
    final anySelected = _selected.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Checkbox(
              tristate: true,
              value: allSelected
                  ? true
                  : anySelected
                      ? null
                      : false,
              onChanged: _saving ? null : (v) => _toggleAll(v ?? false),
            ),
            const SizedBox(width: 4),
            Text(
              '${_selected.length} of ${result.pages.length} pages selected'
              '${result.skipped.isNotEmpty ? " · ${result.skipped.length} skipped" : ""}',
              style: FuzzText.body.copyWith(color: c.textPrimary),
            ),
            const Spacer(),
            FilledButton.icon(
              onPressed: _saving || _selected.isEmpty ? null : _saveSelection,
              icon: const Icon(Icons.arrow_forward),
              label: const Text('Save pages and continue'),
            ),
          ],
        ),
        const SizedBox(height: FuzzSpace.md),
        if (_loginNotice(result) case final notice?) ...[
          _statusBanner(context, icon: Icons.lock_outline, text: notice),
          const SizedBox(height: FuzzSpace.md),
        ],
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: c.surface2,
              borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
              border: Border.all(color: c.border, width: 0.5),
            ),
            child: Material(
              type: MaterialType.transparency,
              clipBehavior: Clip.antiAlias,
              borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
              child: ListView.separated(
                itemCount: result.pages.length + result.skipped.length,
                separatorBuilder: (_, _) => Divider(height: 1, color: c.border),
                itemBuilder: (_, i) {
                  if (i < result.pages.length) {
                    return _pageTile(result.pages[i]);
                  }
                  return _skipRow(
                    result.skipped[i - result.pages.length].url,
                    result.skipped[i - result.pages.length].reason,
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// What a login kept this scan from reaching, or null when nothing did.
  String? _loginNotice(ScanResult result) {
    if (result.loginExpired) {
      return 'The saved login no longer works, so this scan saw only public '
          'pages. Log in again, then re-scan.';
    }
    final n = result.loginRequiredCount;
    if (n == 0) return null;
    final pages = _pageCount(n);
    return result.loggedIn
        ? '$pages asked for a login even though the scan was logged in. The '
            'account may not have access, or the site ended the session.'
        : '$pages asked for a login. Log in above, then re-scan to see what '
            'is behind it.';
  }

  Widget _liveScanBody(BuildContext context, ScanState state) {
    final c = context.fuzz;
    final foundCount = state.pagesFound.length;
    final skippedCount = state.pagesSkipped.length;
    final total = foundCount + skippedCount;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              state.phase == ScanPhase.starting
                  ? 'Starting scan job…'
                  : '$foundCount pages found'
                      '${skippedCount > 0 ? " · $skippedCount skipped" : ""}',
              style: FuzzText.body.copyWith(color: c.textPrimary),
            ),
          ],
        ),
        const SizedBox(height: FuzzSpace.md),
        Expanded(
          child: total == 0
              ? const FuzzStateCard(
                  kind: FuzzStateKind.loading,
                  title: 'Crawling…',
                  message: 'Discovering pages from the base URL.',
                )
              : Container(
                  decoration: BoxDecoration(
                    color: c.surface2,
                    borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
                    border: Border.all(color: c.border, width: 0.5),
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    clipBehavior: Clip.antiAlias,
                    borderRadius:
                        const BorderRadius.all(FuzzSpace.cardRadius),
                    child: ListView.separated(
                      itemCount: total,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: c.border),
                      itemBuilder: (_, i) {
                        if (i < foundCount) {
                          return _livePageTile(state.pagesFound[i]);
                        }
                        final skip = state.pagesSkipped[i - foundCount];
                        return _skipRow(skip.url, skip.reason);
                      },
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _livePageTile(ScanPageFound page) {
    final c = context.fuzz;
    final hasError = page.error != null;
    return ListTile(
      dense: true,
      title: Text(
        page.title?.isNotEmpty == true ? page.title! : page.url,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: FuzzText.body.copyWith(color: c.textPrimary),
      ),
      subtitle: Text(
        hasError ? 'error: ${page.error}' : _pageLine(page.url, page.access),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: FuzzText.mono
            .copyWith(color: hasError ? c.dangerText : c.textMuted),
      ),
      trailing: Text('d${page.depth}',
          style: FuzzText.caption.copyWith(color: c.textMuted)),
    );
  }

  Widget _pageTile(ScannedPage page) {
    final c = context.fuzz;
    final hasError = page.error != null;
    return CheckboxListTile(
      controlAffinity: ListTileControlAffinity.leading,
      dense: true,
      value: _selected.contains(page.url),
      onChanged: hasError || _saving
          ? null
          : (v) {
              setState(() {
                if (v == true) {
                  _selected.add(page.url);
                } else {
                  _selected.remove(page.url);
                }
              });
            },
      title: Text(
        page.title?.isNotEmpty == true ? page.title! : page.url,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: FuzzText.body.copyWith(color: c.textPrimary),
      ),
      subtitle: Text(
        hasError ? 'error: ${page.error}' : _pageLine(page.url, page.access),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: FuzzText.mono
            .copyWith(color: hasError ? c.dangerText : c.textMuted),
      ),
      secondary: Text(
        'd${page.depth}',
        style: FuzzText.caption.copyWith(color: c.textMuted),
      ),
    );
  }

  Widget _skipRow(String url, String reason) {
    final c = context.fuzz;
    return ListTile(
      dense: true,
      leading: Icon(Icons.block, size: 18, color: c.textMuted),
      title: Text(
        url,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: FuzzText.mono.copyWith(color: c.textSecondary),
      ),
      subtitle: Text(
        'skipped — $reason',
        style: FuzzText.caption.copyWith(color: c.textMuted),
      ),
    );
  }
}

String _pageCount(int n) => n == 1 ? '1 page' : '$n pages';

/// Whether a finished scan holds a page that could be saved. Saving closes
/// the screen, so a result still on it has not been saved.
bool _hasUnsavedPages(ScanResult? result) =>
    result != null && result.pages.any((p) => p.error == null);

String _pageLine(String url, String? access) => switch (access) {
      'login-required' => 'needs a login: $url',
      'access-denied' => 'access denied: $url',
      _ => url,
    };

Widget _statusBanner(BuildContext context,
    {required IconData icon, required String text}) {
  final c = context.fuzz;
  return Container(
    padding: const EdgeInsets.symmetric(
        horizontal: FuzzSpace.md, vertical: FuzzSpace.sm),
    decoration: BoxDecoration(
      color: c.surface2,
      borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
      border: Border.all(color: c.border, width: 0.5),
    ),
    child: Row(
      children: [
        Icon(icon, size: 18, color: c.textSecondary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text,
              style: FuzzText.body.copyWith(color: c.textPrimary)),
        ),
      ],
    ),
  );
}

enum _LeaveChoice { save, discard }

/// Asks what to do with a finished scan before the screen closes. Pops with
/// null to stay.
class _LeaveDialog extends StatelessWidget {
  const _LeaveDialog({
    required this.pageCount,
    required this.selectedCount,
    required this.hasSavedScan,
  });

  final int pageCount;
  final int selectedCount;
  final bool hasSavedScan;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Leave without saving this scan?'),
      content: SizedBox(
        width: 420,
        child: Text(
          'This scan found ${_pageCount(pageCount)}. '
          '${hasSavedScan ? 'If you leave without saving, the project keeps the pages from its last saved scan.' : 'If you leave without saving, you will need to scan again before you can build a test.'}',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Stay'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(_LeaveChoice.discard),
          child: const Text('Leave without saving'),
        ),
        if (selectedCount > 0)
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_LeaveChoice.save),
            child: Text('Save ${_pageCount(selectedCount)}'),
          ),
      ],
    );
  }
}

class _SaveAsDraft {
  _SaveAsDraft({required this.path, required this.name, required this.baseUrl});
  final String path;
  final String name;
  final String baseUrl;
}

class _SaveAsDialog extends StatefulWidget {
  const _SaveAsDialog({required this.initialName, required this.initialBaseUrl});

  final String initialName;
  final String initialBaseUrl;

  @override
  State<_SaveAsDialog> createState() => _SaveAsDialogState();
}

class _SaveAsDialogState extends State<_SaveAsDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.initialName);
  late final _baseUrl = TextEditingController(text: widget.initialBaseUrl);
  final _parentDir = TextEditingController();
  final _folderName = TextEditingController();
  final _filename = TextEditingController(text: 'project.json');

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _parentDir.dispose();
    _folderName.dispose();
    _filename.dispose();
    super.dispose();
  }

  Future<void> _chooseParent() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'Choose a parent folder',
    );
    if (dir == null) return;
    setState(() => _parentDir.text = dir);
  }

  String? _validateNotEmpty(String? v) =>
      (v == null || v.trim().isEmpty) ? 'Required' : null;

  String? _validateSegment(String? v) {
    if (v == null || v.trim().isEmpty) return 'Required';
    final t = v.trim();
    if (t.contains('/') || t.contains('\\')) return 'No slashes';
    return null;
  }

  String get _computedPath {
    final parent = _parentDir.text.trim();
    final folder = _folderName.text.trim();
    final file = _filename.text.trim();
    if (parent.isEmpty || folder.isEmpty || file.isEmpty) return '';
    final sep = parent.endsWith('/') || parent.endsWith('\\') ? '' : '/';
    return '$parent$sep$folder/$file';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return AlertDialog(
      title: const Text('Save as new project'),
      content: SizedBox(
        width: 520,
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Name'),
                validator: _validateNotEmpty,
                autofocus: true,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _baseUrl,
                decoration: const InputDecoration(labelText: 'Base URL'),
                validator: _validateNotEmpty,
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _parentDir,
                      decoration: const InputDecoration(
                        labelText: 'Parent folder',
                        hintText: '/path/to/parent',
                      ),
                      validator: _validateNotEmpty,
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    icon: const Icon(Icons.folder_open),
                    tooltip: 'Choose parent folder',
                    onPressed: _chooseParent,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _folderName,
                      decoration: const InputDecoration(
                        labelText: 'New folder name',
                        hintText: 'my-project',
                      ),
                      validator: _validateSegment,
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      controller: _filename,
                      decoration: const InputDecoration(labelText: 'File name'),
                      validator: _validateSegment,
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                _computedPath.isEmpty
                    ? 'The folder will be created if it does not exist.'
                    : _computedPath,
                style: FuzzText.mono.copyWith(color: c.textMuted),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            if (!_form.currentState!.validate()) return;
            Navigator.of(context).pop(_SaveAsDraft(
              path: _computedPath,
              name: _name.text.trim(),
              baseUrl: _baseUrl.text.trim(),
            ));
          },
          child: const Text('Create'),
        ),
      ],
    );
  }
}

Map<String, dynamic> _filteredSiteMap(ScanResult result, Set<String> keep) {
  final raw = Map<String, dynamic>.from(result.raw);
  final pages = (raw['pages'] as List? ?? [])
      .whereType<Map>()
      .where((p) => keep.contains(p['url']))
      .map((p) => Map<String, dynamic>.from(p))
      .toList();
  raw['pages'] = pages;
  raw['page_count'] = pages.length;
  return raw;
}

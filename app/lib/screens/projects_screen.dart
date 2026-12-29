import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../state/appearance.dart';
import '../state/providers.dart';
import '../help/help.dart';
import '../help/help_panel.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';
import 'page_thumb.dart';
import 'paths.dart';

/// Where "Start" makes projects; empty means the engine's `~/Fuzzmark`.
const projectsRootOverride = String.fromEnvironment('FUZZMARK_PROJECTS_ROOT');

/// Where "Start" makes projects: [projectsRootOverride] unless overridden.
/// Integration tests point it at a scratch folder.
final projectsRootProvider = Provider<String>((ref) => projectsRootOverride);

/// The folder "Start" names after the host in [typed], as the engine
/// does, or null while nothing usable is typed. The engine adds `-2` and
/// so on when the folder is taken.
String? startFolderFor(String typed) {
  var t = typed.trim();
  if (t.isEmpty) return null;
  t = t.replaceFirst(RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://'), '');
  var host = t.split(RegExp(r'[/?#]')).first.toLowerCase();
  final at = host.lastIndexOf('@');
  if (at >= 0) host = host.substring(at + 1);
  host = host.replaceFirst(RegExp(r':(80|443)$'), '');
  final name = host
      .replaceAll(':', '-')
      .replaceAll(RegExp(r'[^a-z0-9.-]+'), '-')
      .replaceAll(RegExp(r'^[-.]+|[-.]+$'), '');
  return name.isEmpty ? null : name;
}

class ProjectsScreen extends ConsumerStatefulWidget {
  const ProjectsScreen({
    super.key,
    required this.onOpen,
    this.onStart,
  });

  final void Function(FuzzmarkProject) onOpen;

  /// A project reached through "Start"; `created` is true when it is new
  /// and needs its first scan. Falls back to [onOpen].
  final void Function(FuzzmarkProject project, bool created)? onStart;

  @override
  ConsumerState<ProjectsScreen> createState() => _ProjectsScreenState();
}

class _ProjectsScreenState extends ConsumerState<ProjectsScreen> {
  final _url = TextEditingController();
  bool _busy = false;
  Map<String, ProjectSummary> _summaries = const {};

  @override
  void initState() {
    super.initState();
    _url.addListener(() => setState(() {}));
    _loadSummaries();
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _loadSummaries() async {
    final paths = ref.read(recentsProvider).paths;
    if (paths.isEmpty) return;
    try {
      final rows = await ref.read(apiProvider).projectSummaries(paths);
      if (!mounted) return;
      setState(() => _summaries = {for (final r in rows) r.path: r});
    } catch (_) {
      // The list still shows each project's path.
    }
  }

  Future<void> _withBusy(Future<void> Function() body) async {
    setState(() => _busy = true);
    try {
      await body();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _start() async {
    final typed = _url.text.trim();
    if (typed.isEmpty || _busy) return;
    await _withBusy(() async {
      try {
        final (project, created) = await ref.read(apiProvider).startProject(
              url: typed,
              recent: ref.read(recentsProvider).paths,
              root: ref.read(projectsRootProvider),
            );
        await ref.read(recentsProvider).add(project.path);
        if (!mounted) return;
        if (!created) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(
                  'Opened "${project.name}", which already tests this site.')));
        }
        final onStart = widget.onStart;
        if (onStart != null) {
          onStart(project, created);
        } else {
          widget.onOpen(project);
        }
      } on EngineApiException catch (e) {
        _showError(_sentence(e.message));
      } catch (e) {
        _showError(e.toString());
      }
    });
  }

  Future<void> _openExisting() => _withBusy(() async {
        final result = await FilePicker.platform.pickFiles(
          dialogTitle: 'Open Fuzzmark project',
          type: FileType.custom,
          allowedExtensions: ['json'],
        );
        final path = result?.files.single.path;
        if (path == null) return;
        await _load(path);
      });

  Future<void> _load(String path) async {
    try {
      final project = await ref.read(apiProvider).loadProject(path);
      await ref.read(recentsProvider).add(project.path);
      if (!mounted) return;
      widget.onOpen(project);
    } on EngineApiException catch (e) {
      _showError(e.message);
    } catch (e) {
      _showError(e.toString());
    }
  }

  Future<void> _forget(String path) async {
    final recents = ref.read(recentsProvider);
    final before = List.of(recents.paths);
    await recents.remove(path);
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: Text('Took ${_summaries[path]?.name ?? path} off the list. Its folder is untouched.'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            await recents.restore(before);
            if (mounted) setState(() {});
          },
        ),
      ));
  }

  Future<void> _createNew() async {
    final draft = await showDialog<_NewProjectDraft>(
      context: context,
      builder: (_) => const _NewProjectDialog(),
    );
    if (draft == null) return;
    await _withBusy(() async {
      try {
        final project = await ref.read(apiProvider).initProject(
              path: draft.path,
              name: draft.name,
              baseUrl: draft.baseUrl,
            );
        await ref.read(recentsProvider).add(project.path);
        if (!mounted) return;
        widget.onOpen(project);
      } on EngineApiException catch (e) {
        _showError(e.message);
      }
    });
  }

  void _showError(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _startCaption() {
    final override = ref.watch(projectsRootProvider);
    final root = override.isEmpty ? '~/Fuzzmark' : middleShort(homeShort(override), max: 40);
    final folder = startFolderFor(_url.text);
    if (folder == null) {
      return 'Type the address of a site you can test, such as '
          'http://localhost:8000. Fuzzmark makes a project for it in '
          '$root and scans it.';
    }
    return 'Creates $root/$folder and scans it, or opens your project for '
        'this site if there is one. Name and folder can be changed later.';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final paths = ref.read(recentsProvider).paths;
    return Scaffold(
      backgroundColor: c.surface0,
      appBar: AppBar(
        backgroundColor: c.surface2,
        foregroundColor: c.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: Border(bottom: BorderSide(color: c.border, width: 0.5)),
        title: Row(
          key: const Key('home-brand'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.asset('assets/logo.png',
                width: 28, height: 28, semanticLabel: 'Fuzzmark logo'),
            const SizedBox(width: 10),
            Text('Fuzzmark',
                style: FuzzText.title.copyWith(
                    color: c.textPrimary, fontSize: 18, fontWeight: FontWeight.w700)),
          ],
        ),
        actions: [
          if (_busy)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: c.accentFill),
              ),
            ),
          const AppearanceMenu(),
          const HelpButton(HelpTopic.projects),
          const SizedBox(width: 8),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: readingWidth + 64),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Test a site',
                    style: FuzzText.title
                        .copyWith(color: c.textPrimary, fontSize: 20)),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('start-url'),
                        controller: _url,
                        autofocus: true,
                        enabled: !_busy,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                          hintText: 'http://localhost:8000',
                          isDense: true,
                        ),
                        onSubmitted: (_) => _start(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    FilledButton(
                      key: const Key('start-go'),
                      onPressed: _busy || _url.text.trim().isEmpty ? null : _start,
                      child: const Text('Start'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: ref.watch(projectsRootProvider).isEmpty
                            ? '~/Fuzzmark'
                            : ref.watch(projectsRootProvider),
                        child: Text(
                          _startCaption(),
                          key: const Key('start-caption'),
                          style: FuzzText.caption.copyWith(color: c.textSecondary),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    TextButton(
                      key: const Key('more-options'),
                      onPressed: _busy ? null : _createNew,
                      child: const Text('More options'),
                    ),
                  ],
                ),
                const SizedBox(height: 32),
                Row(
                  children: [
                    Expanded(
                      child: Text('Recent projects',
                          style: FuzzText.title.copyWith(color: c.textPrimary)),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _openExisting,
                      icon: const Icon(Icons.folder_open, size: 16),
                      label: const Text('Open project file'),
                    ),
                  ],
                ),
                const SizedBox(height: FuzzSpace.sm),
                if (paths.isEmpty)
                  const FuzzStateCard(
                    kind: FuzzStateKind.empty,
                    title: 'No recent projects',
                    message:
                        'Type a site\'s address above to start, or open an '
                        'existing project.json.',
                  )
                else
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: c.surface2,
                        borderRadius:
                            const BorderRadius.all(FuzzSpace.cardRadius),
                        border: Border.all(color: c.border, width: 0.5),
                      ),
                      child: ClipRRect(
                        borderRadius:
                            const BorderRadius.all(FuzzSpace.cardRadius),
                        child: ListView.separated(
                          itemCount: paths.length,
                          separatorBuilder: (_, _) =>
                              Divider(height: 1, color: c.border),
                          itemBuilder: (_, i) => _recentRow(paths[i]),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _recentRow(String path) {
    final c = context.fuzz;
    final s = _summaries[path];
    final facts = <String>[
      if (s?.environment != null) s!.environment!,
      if (s != null && s.name != null) '${s.tests} ${s.tests == 1 ? 'test' : 'tests'}',
    ];
    final subtitle = s == null || s.name != null
        ? path
        : s.missing
            ? 'Not found: $path'
            : 'Could not read: $path';
    return Material(
      type: MaterialType.transparency,
      child: ListTile(
        key: ValueKey('recent-$path'),
        leading: PageThumb(
          picture: s?.picture,
          icon: Icons.description_outlined,
          width: 64,
        ),
        title: Text(
          s?.name ?? _folderOf(path),
          style: FuzzText.body.copyWith(color: c.textPrimary),
        ),
        subtitle: Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: FuzzText.mono.copyWith(color: c.textMuted),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (facts.isNotEmpty)
              Text(facts.join('   '),
                  style: FuzzText.caption.copyWith(color: c.textSecondary)),
            IconButton(
              icon: Icon(Icons.close, color: c.textMuted),
              tooltip: 'Forget',
              onPressed: _busy ? null : () => _forget(path),
            ),
          ],
        ),
        onTap: _busy ? null : () => _load(path),
      ),
    );
  }
}

String _sentence(String message) =>
    message.isEmpty ? message : message[0].toUpperCase() + message.substring(1);

/// The project's folder name, for a row whose file could not be read.
String _folderOf(String path) {
  final parts = path.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty).toList();
  if (parts.length >= 2 && parts.last == 'project.json') return parts[parts.length - 2];
  return parts.isEmpty ? path : parts.last;
}


class _NewProjectDraft {
  _NewProjectDraft({required this.path, required this.name, required this.baseUrl});
  final String path;
  final String name;
  final String baseUrl;
}

class _NewProjectDialog extends StatefulWidget {
  const _NewProjectDialog();

  @override
  State<_NewProjectDialog> createState() => _NewProjectDialogState();
}

class _NewProjectDialogState extends State<_NewProjectDialog> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _baseUrl = TextEditingController();
  String? _parentDir;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    super.dispose();
  }

  Future<void> _chooseParent() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'Choose a parent folder (use "New Folder" to create one)',
    );
    if (dir == null) return;
    setState(() => _parentDir = dir);
  }

  String _slug(String name) {
    final lower = name.trim().toLowerCase();
    final replaced = lower.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
    final trimmed = replaced.replaceAll(RegExp(r'^-+|-+$'), '');
    return trimmed.isEmpty ? 'project' : trimmed;
  }

  String? _projectPath() {
    final parent = _parentDir;
    final name = _name.text.trim();
    if (parent == null || name.isEmpty) return null;
    return '$parent/${_slug(name)}/project.json';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final preview = _projectPath();
    return AlertDialog(
      title: const Text('New project'),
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
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Required' : null,
                autofocus: true,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _baseUrl,
                decoration: const InputDecoration(
                  labelText: 'Base URL',
                  hintText: 'http://localhost:8000/',
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Required' : null,
              ),
              const SizedBox(height: 16),
              Text('Location',
                  style: FuzzText.label.copyWith(color: c.textMuted)),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _parentDir ?? 'No folder chosen',
                      style: FuzzText.mono.copyWith(
                        color: _parentDir == null ? c.textMuted : c.textPrimary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: _chooseParent,
                    icon: const Icon(Icons.folder_open, size: 16),
                    label: Text(_parentDir == null
                        ? 'Choose folder'
                        : 'Change folder'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (preview != null)
                Text(
                  'Will create: $preview',
                  style: FuzzText.caption.copyWith(color: c.textMuted),
                )
              else
                Text(
                  'Pick a parent folder — a subfolder named after the project will be created inside it. Use the folder picker\'s "New Folder" button to create a fresh parent.',
                  style: FuzzText.caption.copyWith(color: c.textMuted),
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
            final path = _projectPath();
            if (path == null) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Choose a parent folder first.')),
              );
              return;
            }
            Navigator.of(context).pop(_NewProjectDraft(
              path: path,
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

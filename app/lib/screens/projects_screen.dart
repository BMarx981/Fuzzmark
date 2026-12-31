import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/errors.dart';
import '../state/appearance.dart';
import '../state/providers.dart';
import '../help/help.dart';
import '../help/help_panel.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';
import 'enter_submits.dart';
import 'page_thumb.dart';
import 'paths.dart';
import 'project_sidebar.dart' show agoLabel;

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

  /// A project reached through "Start" or made with "More options"; `scan`
  /// is true when no scan has found its pages yet, so it needs its first.
  /// Falls back to [onOpen].
  final void Function(FuzzmarkProject project, bool scan)? onStart;

  @override
  ConsumerState<ProjectsScreen> createState() => _ProjectsScreenState();
}

class _ProjectsScreenState extends ConsumerState<ProjectsScreen> {
  final _url = TextEditingController();
  final _urlFocus = FocusNode();
  bool _busy = false;

  /// Why Start refused what is typed; gone at the next change to it.
  String? _refusal;

  /// Whether the engine has answered for the recent projects, or failed to.
  bool _answered = false;
  Map<String, ProjectSummary> _summaries = const {};

  @override
  void initState() {
    super.initState();
    var typed = _url.text;
    _url.addListener(() {
      if (_url.text == typed) return;
      typed = _url.text;
      setState(() => _refusal = null);
    });
    _loadSummaries();
  }

  @override
  void dispose() {
    _url.dispose();
    _urlFocus.dispose();
    super.dispose();
  }

  Future<void> _loadSummaries() async {
    final paths = ref.read(recentsProvider).paths;
    if (paths.isEmpty) return;
    try {
      final rows = await ref.read(apiProvider).projectSummaries(paths);
      if (!mounted) return;
      setState(() {
        _answered = true;
        _summaries = {for (final r in rows) r.path: r};
      });
    } catch (_) {
      if (mounted) setState(() => _answered = true);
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
    setState(() => _refusal = null);
    await _withBusy(() async {
      try {
        final (:project, :created, :scanned) = await ref.read(apiProvider).startProject(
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
        _begin(project, scan: !scanned);
      } catch (e) {
        if (mounted) setState(() => _refusal = plainError(e));
      }
    });
    if (!mounted || _refusal == null) return;
    // The field was off while the engine looked, which took its focus.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _urlFocus.requestFocus();
    });
  }

  void _begin(FuzzmarkProject project, {required bool scan}) {
    final onStart = widget.onStart;
    if (onStart != null) {
      onStart(project, scan);
    } else {
      widget.onOpen(project);
    }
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
    } catch (e) {
      _showError(plainError(e));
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
        persist: false,
        duration: noticeTime,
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
    final root = ref.read(projectsRootProvider);
    final project = await showDialog<FuzzmarkProject>(
      context: context,
      builder: (_) => _NewProjectDialog(
        folder: root.isEmpty ? '~/Fuzzmark' : root,
        address: _url.text.trim(),
        create: ref.read(apiProvider).initProject,
      ),
    );
    if (project == null) return;
    await ref.read(recentsProvider).add(project.path);
    if (mounted) _begin(project, scan: true);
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
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('start-url'),
                        controller: _url,
                        focusNode: _urlFocus,
                        autofocus: true,
                        enabled: !_busy,
                        keyboardType: TextInputType.url,
                        decoration: InputDecoration(
                          hintText: 'http://localhost:8000',
                          isDense: true,
                          errorText: _refusal,
                          errorMaxLines: 3,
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
    final site = s?.baseUrl;
    final facts = <String>[
      if (s?.environment != null) s!.environment!,
      if (s != null && s.name != null) '${s.tests} ${s.tests == 1 ? 'test' : 'tests'}',
    ];
    final subtitle = switch (s) {
      null => _answered ? path : '',
      ProjectSummary(missing: true) => 'Not found: $path',
      ProjectSummary(name: null) => 'Could not read: $path',
      _ => site ?? path,
    };
    final scanned = switch (s) {
      ProjectSummary(name: _?, scannedAt: final at?) => 'scanned ${agoLabel(at, DateTime.now())}',
      ProjectSummary(name: _?) => 'not scanned yet',
      _ => null,
    };
    return Material(
      type: MaterialType.transparency,
      child: ListTile(
        key: ValueKey('recent-$path'),
        leading: PageThumb(
          picture: s?.picture,
          icon: Icons.description_outlined,
          width: 64,
        ),
        title: Align(
          alignment: Alignment.centerLeft,
          child: Tooltip(
            message: homeShort(path),
            waitDuration: const Duration(milliseconds: 600),
            child: Text(
              s?.name ?? _folderOf(path),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: FuzzText.body.copyWith(color: c.textPrimary),
            ),
          ),
        ),
        subtitle: Row(children: [
          Flexible(
            child: Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: FuzzText.mono.copyWith(color: c.textMuted),
            ),
          ),
          if (scanned != null)
            Text(' · $scanned', style: FuzzText.caption.copyWith(color: c.textMuted)),
        ]),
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

/// The project's folder name, for a row whose file could not be read.
String _folderOf(String path) {
  final parts = path.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty).toList();
  if (parts.length >= 2 && parts.last == 'project.json') return parts[parts.length - 2];
  return parts.isEmpty ? path : parts.last;
}

/// Makes a project with a name and folder of the user's own. It stays open
/// to show why the engine refused one, and pops with the project.
class _NewProjectDialog extends StatefulWidget {
  const _NewProjectDialog({required this.folder, required this.address, required this.create});

  /// The folder to make the project's own in, until the user picks another.
  final String folder;

  /// What was typed beside Start, to begin with.
  final String address;
  final Future<FuzzmarkProject> Function({
    required String path,
    required String name,
    required String baseUrl,
  }) create;

  @override
  State<_NewProjectDialog> createState() => _NewProjectDialogState();
}

class _NewProjectDialogState extends State<_NewProjectDialog> with EnterSubmits<_NewProjectDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: startFolderFor(widget.address) ?? '');
  late final _baseUrl = TextEditingController(text: widget.address);
  late String _parentDir = widget.folder;
  String? _error;
  bool _busy = false;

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
      dialogTitle: 'Choose a folder for the project\'s own folder',
    );
    if (dir == null || !mounted) return;
    setState(() {
      _parentDir = dir;
      _error = null;
    });
  }

  String _slug(String name) {
    final lower = name.trim().toLowerCase();
    final replaced = lower.replaceAll(RegExp(r'[^a-z0-9.]+'), '-');
    final trimmed = replaced.replaceAll(RegExp(r'^[-.]+|[-.]+$'), '');
    return trimmed.isEmpty ? 'project' : trimmed;
  }

  String get _folder => '$_parentDir/${_slug(_name.text)}';

  Future<void> _create() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final project = await widget.create(
        path: '$_folder/project.json',
        name: _name.text.trim(),
        baseUrl: _baseUrl.text.trim(),
      );
      if (mounted) Navigator.of(context).pop(project);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = plainError(e);
      });
    }
  }

  String? _required(String? v) => (v == null || v.trim().isEmpty) ? 'Required' : null;

  @override
  VoidCallback? get onSubmit => _busy ? null : _create;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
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
                key: const Key('new-name'),
                controller: _name,
                decoration: const InputDecoration(labelText: 'Name'),
                validator: _required,
                onFieldSubmitted: (_) => _create(),
                autofocus: true,
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const Key('new-address'),
                controller: _baseUrl,
                decoration: const InputDecoration(
                  labelText: 'Address of the site',
                  hintText: 'http://localhost:8000',
                ),
                validator: _required,
                onFieldSubmitted: (_) => _create(),
              ),
              const SizedBox(height: 16),
              Text('Folder',
                  style: FuzzText.label.copyWith(color: c.textMuted)),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Tooltip(
                      message: homeShort(_parentDir),
                      child: Text(
                        middleShort(homeShort(_parentDir)),
                        style: FuzzText.mono.copyWith(color: c.textPrimary),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _chooseParent,
                    icon: const Icon(Icons.folder_open, size: 16),
                    label: const Text('Change folder'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Creates ${middleShort(homeShort(_folder))} and scans the site.',
                key: const Key('new-caption'),
                style: FuzzText.caption.copyWith(color: c.textMuted),
              ),
              if (_error case final error?) ...[
                const SizedBox(height: 12),
                Text(
                  error,
                  key: const Key('new-error'),
                  style: FuzzText.caption.copyWith(color: c.dangerText),
                ),
              ],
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
          key: const Key('new-create'),
          onPressed: _busy ? null : _create,
          child: const Text('Create'),
        ),
      ],
    );
  }
}

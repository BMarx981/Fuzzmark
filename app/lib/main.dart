import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api/client.dart';
import 'api/errors.dart';
import 'help/help_panel.dart';
import 'screens/agent_jobs_banner.dart';
import 'screens/project_screen.dart';
import 'screens/projects_screen.dart';
import 'state/appearance.dart';
import 'state/providers.dart';
import 'state/recents.dart';
import 'theme.dart';
import 'theme/fuzzmark_tokens.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final recents = await RecentProjects.load();
  runApp(
    ProviderScope(
      overrides: [recentsProvider.overrideWithValue(recents)],
      child: const FuzzmarkApp(),
    ),
  );
}

class FuzzmarkApp extends ConsumerStatefulWidget {
  const FuzzmarkApp({super.key});

  @override
  ConsumerState<FuzzmarkApp> createState() => _FuzzmarkAppState();
}

class _FuzzmarkAppState extends ConsumerState<FuzzmarkApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  final _messengerKey = GlobalKey<ScaffoldMessengerState>();
  FuzzmarkProject? _open;
  bool _scanOnOpen = false;
  WatchedRun? _watchOnOpen;

  /// New for each project opened, so its screens start afresh.
  var _projectKey = GlobalKey<ProjectScreenState>();

  /// How many projects are open over the first, each to watch a run.
  int _over = 0;

  /// Open the results of a run Claude started, live: in the open project
  /// when the run is one of its tests, else in its own project on top, so
  /// what is open stays as it is.
  Future<void> _watchAgentJob(JobSnapshot job) async {
    final projectPath = job.project;
    final testPath = job.test;
    if (projectPath == null || testPath == null) return;
    final FuzzmarkProject project;
    try {
      project = await ref.read(apiProvider).loadProject(projectPath);
    } catch (e) {
      _messengerKey.currentState?.showSnackBar(
        SnackBar(content: Text('The project didn\'t open. ${plainError(e)}')),
      );
      return;
    }
    final run = (testPath: testPath, jobId: job.jobId);
    final open = _open;
    if (open == null) {
      _openProject(project, watch: run);
      return;
    }
    if (_over == 0 && open.path == project.path) {
      await _projectKey.currentState?.watchRun(run);
      return;
    }
    _over++;
    await _navigatorKey.currentState?.push(
      MaterialPageRoute<void>(
        builder: (ctx) => ProjectScreen(
          project: project,
          watch: run,
          onBack: () => Navigator.of(ctx).pop(),
          onClose: () {
            Navigator.of(ctx).popUntil((r) => r.isFirst);
            _closeProject();
          },
        ),
      ),
    );
    _over--;
  }

  void _openProject(FuzzmarkProject project, {bool startScan = false, WatchedRun? watch}) {
    setState(() {
      _open = project;
      _projectKey = GlobalKey();
      _scanOnOpen = startScan;
      _watchOnOpen = watch;
    });
  }

  void _closeProject() {
    setState(() => _open = null);
  }

  @override
  Widget build(BuildContext context) {
    final boot = ref.watch(engineBootProvider);
    return MaterialApp(
      title: 'Fuzzmark',
      debugShowCheckedModeBanner: false,
      navigatorKey: _navigatorKey,
      scaffoldMessengerKey: _messengerKey,
      builder: (context, child) {
        final content = child ?? const SizedBox.shrink();
        if (!boot.hasValue) return content;
        return HelpLayout(
          child: Column(
            children: [
              AgentJobsBanner(onWatch: _watchAgentJob),
              Expanded(child: content),
            ],
          ),
        );
      },
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeModeOverride() ?? ref.watch(appearanceProvider),
      home: boot.when(
        loading: () =>
            const _BootScreen(message: 'Starting Fuzzmark…'),
        error: (err, _) => _BootScreen(
          message: 'Fuzzmark didn\'t start',
          error: err,
          onRetry: () => ref.invalidate(engineBootProvider),
        ),
        data: (_) => _open == null
            ? ProjectsScreen(
                onOpen: _openProject,
                onStart: (project, created) =>
                    _openProject(project, startScan: created),
              )
            : ProjectScreen(
                key: _projectKey,
                project: _open!,
                startScan: _scanOnOpen,
                watch: _watchOnOpen,
                onClose: _closeProject,
              ),
      ),
    );
  }
}

class _BootScreen extends StatelessWidget {
  const _BootScreen({
    required this.message,
    this.error,
    this.onRetry,
  });

  final String message;
  final Object? error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (error == null)
                const CircularProgressIndicator()
              else
                Icon(Icons.error_outline,
                    size: 48, color: theme.colorScheme.error),
              const SizedBox(height: 16),
              Text(message, style: theme.textTheme.titleMedium),
              if (error != null) ...[
                const SizedBox(height: 12),
                SelectableText(
                  plainError(error!),
                  style: theme.textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                SelectableText(
                  rawError(error!),
                  style: FuzzText.mono.copyWith(color: context.fuzz.textMuted, fontSize: 11),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: onRetry,
                  child: const Text('Retry'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

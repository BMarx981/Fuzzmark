import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api/client.dart';
import 'screens/agent_jobs_banner.dart';
import 'screens/project_screen.dart';
import 'screens/projects_screen.dart';
import 'screens/run_screen.dart';
import 'state/providers.dart';
import 'state/recents.dart';
import 'theme.dart';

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

  /// Open a live run screen on a run Claude started.
  Future<void> _watchAgentJob(JobSnapshot job) async {
    final projectPath = job.project;
    final testPath = job.test;
    if (projectPath == null || testPath == null) return;
    final FuzzmarkProject project;
    try {
      project = await ref.read(apiProvider).loadProject(projectPath);
    } catch (e) {
      _messengerKey.currentState?.showSnackBar(
        SnackBar(content: Text('Could not open the project: $e')),
      );
      return;
    }
    await _navigatorKey.currentState?.push(
      MaterialPageRoute(
        builder: (ctx) => RunScreen(
          project: project,
          testPath: testPath,
          attachJobId: job.jobId,
          onClose: () => Navigator.of(ctx).pop(),
        ),
      ),
    );
  }

  void _openProject(FuzzmarkProject project, {bool startScan = false}) {
    setState(() {
      _open = project;
      _scanOnOpen = startScan;
    });
  }

  /// Open a project just created from another one's scan screen, closing the
  /// screens that still belong to the old project.
  Future<void> _switchProject(FuzzmarkProject project) async {
    await ref.read(recentsProvider).add(project.path);
    if (!mounted) return;
    setState(() {
      _open = project;
      _scanOnOpen = false;
    });
    _navigatorKey.currentState?.popUntil((route) => route.isFirst);
    _messengerKey.currentState?.showSnackBar(
      SnackBar(
          content: Text('Created "${project.name}". '
              'Run a scan to find its pages.')),
    );
  }

  void _closeProject() {
    setState(() => _open = null);
  }

  @override
  Widget build(BuildContext context) {
    final boot = ref.watch(engineBootProvider);
    return MaterialApp(
      title: 'Fuzzmark',
      navigatorKey: _navigatorKey,
      scaffoldMessengerKey: _messengerKey,
      builder: (context, child) {
        final content = child ?? const SizedBox.shrink();
        if (!boot.hasValue) return content;
        return Column(
          children: [
            AgentJobsBanner(onWatch: _watchAgentJob),
            Expanded(child: content),
          ],
        );
      },
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: ThemeMode.system,
      home: boot.when(
        loading: () =>
            const _BootScreen(message: 'Starting fuzzmark engine…'),
        error: (err, _) => _BootScreen(
          message: 'Engine failed to start',
          error: err.toString(),
          onRetry: () => ref.invalidate(engineBootProvider),
        ),
        data: (_) => _open == null
            ? ProjectsScreen(
                onOpen: _openProject,
                onStart: (project, created) =>
                    _openProject(project, startScan: created),
              )
            : ProjectScreen(
                key: ObjectKey(_open),
                project: _open!,
                startScan: _scanOnOpen,
                onClose: _closeProject,
                onSwitchProject: _switchProject,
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
  final String? error;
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
                  error!,
                  style: theme.textTheme.bodySmall,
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

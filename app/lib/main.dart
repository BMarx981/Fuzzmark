import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api/client.dart';
import 'help/help_panel.dart';
import 'screens/agent_jobs_banner.dart';
import 'screens/project_screen.dart';
import 'screens/projects_screen.dart';
import 'screens/run_screen.dart';
import 'state/appearance.dart';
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

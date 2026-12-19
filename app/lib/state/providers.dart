import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/client.dart';
import '../engine/engine_process.dart';
import 'recents.dart';

final apiProvider = Provider<FuzzmarkApi>((ref) {
  final engine = ref.watch(engineProvider);
  final api = FuzzmarkApi(baseUri: engine.baseUri, token: engine.token);
  ref.onDispose(api.close);
  return api;
});

final engineProvider = Provider<EngineProcess>((ref) {
  final engine = EngineProcess();
  ref.onDispose(engine.stop);
  return engine;
});

final engineBootProvider = FutureProvider<void>((ref) async {
  await ref.read(engineProvider).start();
});

/// The pages of a project's saved scan, by project path. Invalidate it when a
/// scan or a test is saved. Only read it for a project that has a scan.
final scannedPagesProvider =
    FutureProvider.autoDispose.family<List<ScannedPage>, String>(
  (ref, projectPath) => ref.watch(apiProvider).listScannedPages(projectPath),
);

/// A project's saved scan with its scan-wide facts, by project path. The
/// project screen refreshes it as a scan saves pages.
final savedScanProvider = FutureProvider.autoDispose.family<SavedScan, String>(
  (ref, projectPath) => ref.watch(apiProvider).savedScan(projectPath),
);

/// What to do next in a project, by project path. Invalidate it after a
/// scan, run, review, save, or login.
final nextUpProvider = FutureProvider.autoDispose.family<NextUp, String>(
  (ref, projectPath) => ref.watch(apiProvider).nextUp(projectPath),
);

/// Journeys a project's saved scan suggests, by project path. Invalidate it
/// with [scannedPagesProvider]. Only read it for a project that has a scan.
final journeyIdeasProvider =
    FutureProvider.autoDispose.family<List<JourneyIdea>, String>(
  (ref, projectPath) => ref.watch(apiProvider).journeyIdeas(projectPath),
);

/// Opens a URL in the user's own browser; false when nothing could open it.
final openUrlProvider = Provider<Future<bool> Function(Uri)>(
  (ref) => (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
);

/// Resolved on app boot in `main` and injected via `ProviderScope` overrides;
/// reading without an override is a programming error.
final recentsProvider = Provider<RecentProjects>((ref) {
  throw UnimplementedError(
    'recentsProvider must be overridden by ProviderScope before use',
  );
});

import 'package:flutter_riverpod/flutter_riverpod.dart';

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

/// Resolved on app boot in `main` and injected via `ProviderScope` overrides;
/// reading without an override is a programming error.
final recentsProvider = Provider<RecentProjects>((ref) {
  throw UnimplementedError(
    'recentsProvider must be overridden by ProviderScope before use',
  );
});

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import 'providers.dart';

/// How often the app asks the engine for jobs Claude has started.
final agentJobsPollIntervalProvider =
    Provider<Duration>((ref) => const Duration(seconds: 2));

/// Unfinished jobs started by the agent (Claude), across every project,
/// refreshed on a poll. A failed poll yields an empty list, so the banner
/// hides while the engine is unreachable.
final agentJobsProvider =
    StreamProvider.autoDispose<List<JobSnapshot>>((ref) async* {
  final api = ref.watch(apiProvider);
  final interval = ref.watch(agentJobsPollIntervalProvider);
  while (true) {
    List<JobSnapshot> jobs;
    try {
      jobs = await api.listJobs(origin: 'agent', activeOnly: true);
    } catch (_) {
      jobs = const [];
    }
    yield jobs;
    await Future<void>.delayed(interval);
  }
});

/// One line describing what Claude is doing in `job`.
String describeAgentJob(JobSnapshot job) {
  final label = job.label;
  switch (job.kind) {
    case 'run':
      return 'Claude is running ${label ?? job.test ?? 'a test'}';
    case 'scan':
      return label == null ? 'Claude is scanning a site' : 'Claude is scanning $label';
    case 'extract':
      return label == null
          ? 'Claude is reading form fields'
          : 'Claude is reading form fields on $label';
    case 'ctas':
      return label == null
          ? 'Claude is reading buttons and links'
          : 'Claude is reading buttons and links on $label';
    case 'suggest':
      return 'Claude is suggesting fuzz values';
    default:
      return 'Claude is running a ${job.kind} job';
  }
}

/// Whether the app can open a live view of `job`: runs whose project and
/// test are known.
bool canWatchAgentJob(JobSnapshot job) =>
    job.kind == 'run' && job.project != null && job.test != null;

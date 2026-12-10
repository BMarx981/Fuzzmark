import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../state/agent_jobs.dart';
import '../theme/fuzzmark_tokens.dart';

/// A strip above every screen listing what Claude is doing on the engine,
/// with a Watch button for runs. Hidden when Claude has nothing running.
class AgentJobsBanner extends ConsumerWidget {
  const AgentJobsBanner({super.key, required this.onWatch});

  final void Function(JobSnapshot job) onWatch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final jobs = ref.watch(agentJobsProvider).valueOrNull ?? const [];
    if (jobs.isEmpty) return const SizedBox.shrink();
    final c = context.fuzz;
    return Material(
      color: c.accentBg,
      child: SafeArea(
        bottom: false,
        child: Container(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: c.border, width: 0.5)),
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: FuzzSpace.lg,
            vertical: FuzzSpace.xs,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final job in jobs)
                Row(
                  key: ValueKey('agent-job-${job.jobId}'),
                  children: [
                    Icon(Icons.smart_toy_outlined, size: 16, color: c.accentText),
                    const SizedBox(width: FuzzSpace.sm),
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: c.accentText,
                      ),
                    ),
                    const SizedBox(width: FuzzSpace.sm),
                    Expanded(
                      child: Text(
                        describeAgentJob(job),
                        overflow: TextOverflow.ellipsis,
                        style: FuzzText.label.copyWith(color: c.accentText),
                      ),
                    ),
                    if (canWatchAgentJob(job))
                      TextButton.icon(
                        onPressed: () => onWatch(job),
                        icon: const Icon(Icons.visibility_outlined, size: 16),
                        label: const Text('Watch'),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

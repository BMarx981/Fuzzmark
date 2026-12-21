import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/fuzzmark_tokens.dart';

/// Shows a file or folder in Finder, selected.
final revealProvider = Provider<Future<void> Function(String path)>(
  (ref) => (path) async {
    await Process.run('open', ['-R', path]);
  },
);

/// A saved test's name: its file name without `.json`.
String testNameOf(String path) {
  final name = path.split('/').where((s) => s.isNotEmpty).lastOrNull ?? path;
  return name.endsWith('.json') ? name.substring(0, name.length - 5) : name;
}

/// [path] resolved against the folder of [projectFile], as the engine
/// resolves a project's relative paths.
String resolveInProject(String projectFile, String path) =>
    path.startsWith('/') ? path : '${File(projectFile).parent.path}/$path';

/// [path] with the home folder written `~`.
String homeShort(String path, {String? home}) {
  final h = home ?? Platform.environment['HOME'];
  if (h == null || h.isEmpty) return path;
  if (path == h) return '~';
  return path.startsWith('$h/') ? '~${path.substring(h.length)}' : path;
}

/// A long path cut in the middle so its start and its last folders both
/// show: `/private/var/…/fuzzmark-it-6u8w5Y`.
String middleShort(String path, {int max = 48}) {
  if (path.length <= max) return path;
  final parts = path.split('/');
  var tail = parts.last;
  for (var i = parts.length - 2; i > 0; i--) {
    final next = '${parts[i]}/$tail';
    if (next.length > max * 2 ~/ 3) break;
    tail = next;
  }
  final room = max - tail.length - 2;
  final head = room > 0 ? path.substring(0, room.clamp(0, path.length)) : '';
  return '$head…/$tail';
}

/// A small "Show in Finder" button for a path the user rarely needs to
/// read: the full path is in its tooltip.
class RevealPath extends ConsumerWidget {
  const RevealPath({super.key, required this.path, this.label = 'Show in Finder'});

  final String path;
  final String label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.fuzz;
    return Tooltip(
      message: path,
      child: TextButton.icon(
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          visualDensity: VisualDensity.compact,
          foregroundColor: c.textSecondary,
          textStyle: FuzzText.caption.copyWith(fontWeight: FontWeight.w500),
        ),
        onPressed: () => ref.read(revealProvider)(path),
        icon: const Icon(Icons.folder_open_outlined, size: 14),
        label: Text(label),
      ),
    );
  }
}

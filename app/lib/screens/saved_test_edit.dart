import 'package:flutter/material.dart';

import '../api/client.dart';

/// Saves [test] over the file [opened] came from. When that file changed
/// since [version], asks before replacing what someone else wrote; null when
/// the user keeps it.
Future<SavedTest?> saveOver(
  BuildContext context,
  FuzzmarkApi api, {
  required String projectPath,
  required SavedTestFile opened,
  required String? version,
  required Map<String, dynamic> test,
}) async {
  Future<SavedTest> save({String? version}) => api.saveTest(
        projectPath: projectPath,
        test: test,
        filename: opened.path,
        force: true,
        version: version,
      );
  try {
    return await save(version: version);
  } on EngineApiException catch (e) {
    if (e.statusCode != 412 || !context.mounted) rethrow;
  }
  final replace = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('"${opened.name}" changed while you were editing'),
      content: const SizedBox(
        width: 420,
        child: Text('Its file was changed somewhere else, by Claude or in an editor. '
            'Saving yours replaces that version. Your changes stay here either way.'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Don\'t save'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Replace it with mine'),
        ),
      ],
    ),
  );
  return replace == true ? save() : null;
}

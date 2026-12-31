import 'package:flutter/material.dart';

import '../api/client.dart';
import '../theme/fuzzmark_tokens.dart';

/// Asks which of a page's forms to test. Pops the chosen form, or null on
/// Cancel.
Future<StarterFormChoice?> chooseForm(BuildContext context, List<StarterFormChoice> forms) =>
    showDialog<StarterFormChoice>(
      context: context,
      builder: (_) => FormChoiceDialog(forms: forms),
    );

class FormChoiceDialog extends StatelessWidget {
  const FormChoiceDialog({super.key, required this.forms});

  final List<StarterFormChoice> forms;

  static String _fields(StarterFormChoice f) {
    final shown = f.fields.take(4).join(', ');
    final more = f.fields.length - 4;
    return more > 0 ? '$shown, and $more more' : shown;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return AlertDialog(
      title: const Text('Which form?'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('This page has ${forms.length} forms.',
                style: FuzzText.body.copyWith(color: c.textSecondary)),
            const SizedBox(height: FuzzSpace.sm),
            for (final (i, f) in forms.indexed)
              ListTile(
                key: Key('form-choice-$i'),
                autofocus: i == 0,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.edit_note),
                title: Text(
                  f.submit != null ? 'The form sent with "${f.submit}"' : 'Fields in no form',
                  style: FuzzText.body.copyWith(color: c.textPrimary),
                ),
                subtitle: Text(_fields(f), style: FuzzText.caption.copyWith(color: c.textMuted)),
                onTap: () => Navigator.of(context).pop(f),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
      ],
    );
  }
}

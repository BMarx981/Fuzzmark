import 'package:flutter/material.dart';

import '../theme/fuzzmark_tokens.dart';

/// Asks for the address of a page no link reaches and adds it to the
/// project. [add] gets the full address and returns null when the page was
/// added, or why the engine refused it; the dialog pops with true once
/// [add] succeeds.
class AddPageDialog extends StatefulWidget {
  const AddPageDialog({super.key, required this.baseUrl, required this.add});

  final String baseUrl;
  final Future<String?> Function(String url) add;

  /// [input] as a full address: a path is read from the root of [baseUrl]'s
  /// site.
  static String resolve(String baseUrl, String input) {
    final text = input.trim();
    if (RegExp(r'^[a-z][a-z0-9+.-]*:', caseSensitive: false).hasMatch(text)) return text;
    final base = Uri.tryParse(baseUrl);
    if (base == null || !base.hasAuthority) return text;
    return base.resolve(text.startsWith('/') ? text : '/$text').toString();
  }

  @override
  State<AddPageDialog> createState() => _AddPageDialogState();
}

class _AddPageDialogState extends State<AddPageDialog> {
  late final _url = TextEditingController(text: _origin());
  String? _error;
  bool _busy = false;

  String _origin() {
    final base = Uri.tryParse(widget.baseUrl);
    if (base == null || !base.hasAuthority) return '';
    return '${base.scheme}://${base.authority}/';
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final text = _url.text.trim();
    if (text.isEmpty || text == _origin()) {
      setState(() => _error = 'Type the page\'s address or its path on the site.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.add(AddPageDialog.resolve(widget.baseUrl, text));
    if (!mounted) return;
    if (error == null) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _busy = false;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return AlertDialog(
      title: const Text('Add a page'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'For a page no link reaches, like an email landing page or a form '
              'in a hidden menu. Fuzzmark scans it now, and every later scan '
              'visits it too.',
              style: FuzzText.body.copyWith(color: c.textSecondary),
            ),
            const SizedBox(height: FuzzSpace.md),
            TextField(
              key: const Key('add-page-url'),
              controller: _url,
              autofocus: true,
              enabled: !_busy,
              decoration: const InputDecoration(labelText: 'Page address', isDense: true),
              keyboardType: TextInputType.url,
              autocorrect: false,
              style: FuzzText.mono.copyWith(color: c.textPrimary),
              onSubmitted: (_) => _submit(),
            ),
            if (_error case final error?) ...[
              const SizedBox(height: FuzzSpace.sm),
              Text(error,
                  key: const Key('add-page-error'),
                  style: FuzzText.caption.copyWith(color: c.dangerText)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          key: const Key('add-page-go'),
          onPressed: _busy ? null : _submit,
          icon: _busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.add_link, size: 18),
          label: const Text('Add'),
        ),
      ],
    );
  }
}

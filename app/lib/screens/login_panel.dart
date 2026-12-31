import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/errors.dart';
import '../state/providers.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';
import 'enter_submits.dart';

/// Shows whether the project has a saved login, and lets the user log in,
/// log in again, or remove it.
class LoginPanel extends StatelessWidget {
  const LoginPanel({
    super.key,
    required this.project,
    required this.enabled,
    required this.onLogIn,
    required this.onRemove,
  });

  final FuzzmarkProject project;
  final bool enabled;
  final VoidCallback onLogIn;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final saved = project.hasLogin;
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: FuzzSpace.lg, vertical: FuzzSpace.sm),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Row(
        children: [
          Icon(saved ? Icons.lock_open : Icons.lock_outline,
              size: 18, color: saved ? c.successText : c.textSecondary),
          const SizedBox(width: FuzzSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(saved ? 'Login saved' : 'Not logged in',
                    style: FuzzText.heading.copyWith(color: c.textPrimary)),
                const SizedBox(height: 2),
                Text(
                  saved
                      ? 'Scans and tests open the site logged in.'
                      : 'Log in to scan pages that need an account.',
                  style: FuzzText.caption.copyWith(color: c.textMuted),
                ),
              ],
            ),
          ),
          if (saved)
            TextButton(
              onPressed: enabled ? onRemove : null,
              child: const Text('Remove'),
            ),
          const SizedBox(width: FuzzSpace.sm),
          OutlinedButton(
            onPressed: enabled ? onLogIn : null,
            child: Text(saved ? 'Log in again…' : 'Log in…'),
          ),
        ],
      ),
    );
  }
}

enum _LoginStep { address, opening, waiting, checking }

/// Runs one login: the engine opens a browser window, the user logs in there
/// and confirms here. Pops with the updated project once the login is saved.
class LoginDialog extends ConsumerStatefulWidget {
  const LoginDialog({super.key, required this.project});

  final FuzzmarkProject project;

  @override
  ConsumerState<LoginDialog> createState() => _LoginDialogState();
}

class _LoginDialogState extends ConsumerState<LoginDialog> with EnterSubmits<LoginDialog> {
  late final FuzzmarkApi _api = ref.read(apiProvider);
  late final _url = TextEditingController(
      text: widget.project.loginUrl ?? widget.project.baseUrl);
  _LoginStep _step = _LoginStep.address;
  String? _error;
  JobHandle? _job;
  StreamSubscription<LoginEvent>? _sub;

  @override
  void dispose() {
    _sub?.cancel();
    final job = _job;
    if (job != null) unawaited(_api.cancelJob(job.jobId).catchError((_) {}));
    _url.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    setState(() {
      _step = _LoginStep.opening;
      _error = null;
    });
    try {
      final job = await _api.startLogin(
        projectPath: widget.project.path,
        loginUrl: _url.text.trim(),
      );
      if (!mounted) {
        unawaited(_api.cancelJob(job.jobId).catchError((_) {}));
        return;
      }
      _job = job;
      _sub = _api.streamLoginEvents(job).listen(
            _onEvent,
            onError: (Object e) => _fail(rawError(e)),
            onDone: () {
              if (_job != null) _fail('The engine stopped before the login was saved.');
            },
          );
    } catch (e) {
      _fail(rawError(e));
    }
  }

  Future<void> _confirm() async {
    final job = _job;
    if (job == null) return;
    setState(() => _step = _LoginStep.checking);
    try {
      await _api.finishLogin(job.jobId);
    } catch (e) {
      _fail(rawError(e));
    }
  }

  void _onEvent(LoginEvent event) {
    if (!mounted) return;
    switch (event) {
      case LoginWindowOpened():
        setState(() => _step = _LoginStep.waiting);
      case LoginSaved(:final project):
        _job = null;
        Navigator.of(context).pop(project);
      case LoginFailed(:final message):
        _job = null;
        _fail(message);
      case LoginProgress():
        break;
    }
  }

  void _fail(String message) {
    final job = _job;
    if (job != null) unawaited(_api.cancelJob(job.jobId).catchError((_) {}));
    _job = null;
    if (!mounted) return;
    setState(() {
      _step = _LoginStep.address;
      _error = message;
    });
  }

  @override
  VoidCallback? get onSubmit => switch (_step) {
        _LoginStep.address => _open,
        _LoginStep.waiting => _confirm,
        _ => null,
      };

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final body = FuzzText.body.copyWith(color: c.textPrimary);
    final caption = FuzzText.caption.copyWith(color: c.textSecondary);
    return AlertDialog(
      title: const Text('Log in to the site'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_error != null) ...[
              FuzzErrorBanner(message: _error!),
              const SizedBox(height: FuzzSpace.md),
            ],
            if (_step == _LoginStep.address) ...[
              TextField(
                controller: _url,
                autofocus: true,
                autocorrect: false,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(labelText: 'Login page'),
                onSubmitted: (_) => _open(),
              ),
              const SizedBox(height: FuzzSpace.md),
              Text(
                'A browser window opens for you to log in. Fuzzmark doesn\'t ask '
                'for or save your password; it keeps the site\'s cookies in a '
                'private file that git ignores.',
                style: caption,
              ),
              const SizedBox(height: FuzzSpace.sm),
              Text(
                'Use a test account with few permissions. A scan follows links, '
                'and tests submit forms, as that account.',
                style: caption,
              ),
            ] else ...[
              Text(
                switch (_step) {
                  _LoginStep.waiting =>
                    'Log in in the browser window, including any two-factor '
                        'step. When you can see your account, leave the window '
                        'open and confirm here.',
                  _LoginStep.checking => 'Checking that the login works…',
                  _ => 'Opening a browser window…',
                },
                style: body,
              ),
              const SizedBox(height: FuzzSpace.lg),
              LinearProgressIndicator(
                minHeight: 4,
                backgroundColor: c.surface1,
                valueColor: AlwaysStoppedAnimation(c.accentFill),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        if (_step == _LoginStep.address)
          FilledButton(onPressed: _open, child: const Text('Open browser'))
        else
          FilledButton(
            onPressed: _step == _LoginStep.waiting ? _confirm : null,
            child: const Text('I\'m logged in'),
          ),
      ],
    );
  }
}

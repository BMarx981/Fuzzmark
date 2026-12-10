import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

const _tokenEnv = 'FUZZMARK_ENGINE_TOKEN';

class EngineStartupException implements Exception {
  EngineStartupException(this.message);
  final String message;
  @override
  String toString() => 'EngineStartupException: $message';
}

class EngineProcess {
  EngineProcess({
    this.host = '127.0.0.1',
    this.bootTimeout = const Duration(seconds: 15),
  });

  final String host;
  final Duration bootTimeout;

  Process? _proc;
  bool _ownsProcess = false;
  Uri? _baseUri;
  String? _token;

  /// Bearer token the engine requires on every route except `/api/health`.
  /// Null only for an externally started engine whose token couldn't be found.
  String? get token => _token;

  Uri get baseUri {
    final b = _baseUri;
    if (b == null) {
      throw StateError('EngineProcess.baseUri read before start() completed');
    }
    return b;
  }

  Future<void> start() async {
    final override = Platform.environment['FUZZMARK_ENGINE_URL'];
    if (override != null && override.isNotEmpty) {
      final uri = Uri.parse(override);
      if (!await _pingHealth(uri)) {
        throw EngineStartupException(
          'FUZZMARK_ENGINE_URL=$override is set but no engine responded to '
          '${uri.replace(path: '/api/health')}.',
        );
      }
      _baseUri = uri;
      _token = _externalToken(uri);
      _ownsProcess = false;
      return;
    }

    final bin = _findBinary();
    if (bin == null) {
      throw EngineStartupException(
        'Could not locate fuzzmark binary. '
        'Set FUZZMARK_BIN or ensure engine/.venv/bin/fuzzmark exists.',
      );
    }

    final port = await _pickFreePort();
    final uri = Uri.parse('http://$host:$port');
    final token = _generateToken();

    _proc = await Process.start(
      bin,
      ['serve', '--host', host, '--port', '$port'],
      environment: {_tokenEnv: token},
      mode: ProcessStartMode.normal,
    );
    _ownsProcess = true;
    _baseUri = uri;
    _token = token;
    _proc!.stdout.listen(stdout.add);
    _proc!.stderr.listen(stderr.add);

    final deadline = DateTime.now().add(bootTimeout);
    while (DateTime.now().isBefore(deadline)) {
      if (await _pingHealth(uri)) return;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }

    await stop();
    throw EngineStartupException(
      'fuzzmark serve did not become ready within ${bootTimeout.inSeconds}s '
      '(checked ${uri.replace(path: '/api/health')}).',
    );
  }

  Future<void> stop() async {
    final p = _proc;
    if (p != null && _ownsProcess) {
      p.kill(ProcessSignal.sigterm);
      try {
        await p.exitCode.timeout(const Duration(seconds: 3));
      } on TimeoutException {
        p.kill(ProcessSignal.sigkill);
      }
    }
    _proc = null;
    _ownsProcess = false;
    _baseUri = null;
    _token = null;
  }

  String _generateToken() {
    final rng = Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Token for an engine started outside the app: `FUZZMARK_ENGINE_TOKEN` if
  /// set, else the discovery file the engine wrote, if it advertises [uri].
  String? _externalToken(Uri uri) {
    final fromEnv = Platform.environment[_tokenEnv];
    if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
    try {
      final raw = jsonDecode(File(_discoveryPath()).readAsStringSync());
      if (raw is Map<String, dynamic> &&
          raw['port'] == uri.port &&
          raw['token'] is String) {
        return raw['token'] as String;
      }
    } catch (_) {}
    return null;
  }

  String _discoveryPath() {
    final override = Platform.environment['FUZZMARK_DISCOVERY_FILE'];
    if (override != null && override.isNotEmpty) return override;
    final home = Platform.environment['HOME'] ?? '';
    if (Platform.isMacOS) {
      return '$home/Library/Application Support/fuzzmark/engine.json';
    }
    final state = Platform.environment['XDG_STATE_HOME'];
    final base = (state != null && state.isNotEmpty) ? state : '$home/.local/state';
    return '$base/fuzzmark/engine.json';
  }

  Future<int> _pickFreePort() async {
    final socket = await ServerSocket.bind(host, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }

  Future<bool> _pingHealth(Uri base) async {
    try {
      final res = await http
          .get(base.replace(path: '/api/health'))
          .timeout(const Duration(milliseconds: 500));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  String? _findBinary() {
    final override = Platform.environment['FUZZMARK_BIN'];
    if (override != null && override.isNotEmpty) {
      if (File(override).existsSync()) return override;
    }

    var dir = Directory.current;
    for (var i = 0; i < 6; i++) {
      final candidate = File('${dir.path}/engine/.venv/bin/fuzzmark');
      if (candidate.existsSync()) return candidate.path;
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
    return null;
  }
}

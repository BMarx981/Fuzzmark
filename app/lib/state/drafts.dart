import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum DraftKind { test, journey }

/// A test or journey left before it was saved, as its builder can open it
/// again.
class Draft {
  const Draft({
    required this.id,
    required this.kind,
    required this.projectPath,
    required this.title,
    required this.page,
    required this.data,
    required this.at,
    this.form,
    this.test,
    this.secrets = const [],
  });

  final String id;
  final DraftKind kind;
  final String projectPath;
  final String title;

  /// The page it tests, or where the journey starts.
  final String page;

  /// The selector of the form a test was started from, if it was.
  final String? form;

  /// The project path of the saved test it changes; null for a new one.
  final String? test;

  /// What the builder held, in its own terms.
  final Map<String, dynamic> data;
  final DateTime at;

  /// Fields whose values stay in memory and are never written to disk.
  final List<String> secrets;

  /// As written to disk: the values of [secrets] are left out.
  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind.name,
        'project': projectPath,
        'title': title,
        'page': page,
        'form': ?form,
        'test': ?test,
        'at': at.toIso8601String(),
        'data': _withoutSecrets(data),
      };

  Map<String, dynamic> _withoutSecrets(Map<String, dynamic> data) => secrets.isEmpty
      ? data
      : {
          for (final e in data.entries)
            e.key: switch (e.value) {
              final Map<String, dynamic> values when e.key == 'values' => {
                  for (final v in values.entries)
                    if (!secrets.contains(v.key)) v.key: v.value,
                },
              final Map<String, dynamic> nested when e.key == 'from' => _withoutSecrets(nested),
              final other => other,
            },
        };

  static Draft? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final kind = DraftKind.values.where((k) => k.name == json['kind']).firstOrNull;
    final at = DateTime.tryParse('${json['at']}');
    final data = json['data'];
    if (kind == null || at == null || data is! Map<String, dynamic>) return null;
    if (json case {
      'id': final String id,
      'project': final String project,
      'title': final String title,
      'page': final String page,
    }) {
      return Draft(
        id: id,
        kind: kind,
        projectPath: project,
        title: title,
        page: page,
        form: json['form'] as String?,
        test: json['test'] as String?,
        data: data,
        at: at,
      );
    }
    return null;
  }
}

/// Unsaved tests and journeys, kept as they are built so leaving a builder,
/// or quitting, never has to ask. They live with the app's preferences, not
/// in the project's folder, which is often under version control.
class Drafts extends ChangeNotifier {
  Drafts() {
    _load();
  }

  static const prefsKey = 'drafts';
  static const _max = 20;

  /// The newest first.
  final List<Draft> _all = [];

  /// Drafts dropped before the saved ones were read.
  final Set<String> _dropped = {};
  bool _disposed = false;
  bool _writing = false;
  bool _dirty = false;

  List<Draft> of(String projectPath, [DraftKind? kind]) => [
        for (final d in _all)
          if (d.projectPath == projectPath && (kind == null || d.kind == kind)) d,
      ];

  /// The id of the draft of changes to the saved test at [testPath].
  static String editId(String projectPath, String testPath) => 'edit-$projectPath-$testPath';

  /// The changes to the saved test at [testPath] left before they were saved.
  Draft? editOf(String projectPath, String testPath) =>
      of(projectPath).where((d) => d.id == editId(projectPath, testPath)).firstOrNull;

  /// The latest draft of a new test on [page]: the one started from [form],
  /// or with [anyForm] one started from any form.
  Draft? testOn(String projectPath, String page, {String? form, bool anyForm = false}) =>
      of(projectPath, DraftKind.test)
          .where((d) =>
              d.test == null &&
              d.page == page &&
              (form != null ? d.form == form : !anyForm || d.form != null))
          .firstOrNull;

  void keep(Draft draft) {
    _all
      ..removeWhere((d) => d.id == draft.id)
      ..insert(0, draft);
    if (_all.length > _max) _all.removeRange(_max, _all.length);
    _changed();
  }

  void drop(String id) {
    _dropped.add(id);
    final before = _all.length;
    _all.removeWhere((d) => d.id == id);
    if (_all.length != before) _changed();
  }

  void _changed() {
    notifyListeners();
    _write();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(prefsKey);
      if (_disposed || raw == null) return;
      final saved = (jsonDecode(raw) as List).map(Draft.fromJson).nonNulls;
      final known = {..._dropped, for (final d in _all) d.id};
      _all.addAll(saved.where((d) => !known.contains(d.id)));
      notifyListeners();
    } catch (_) {
      return;
    }
  }

  /// Writes the drafts as they are now; changes made while it writes are
  /// written once it is done.
  Future<void> _write() async {
    _dirty = true;
    if (_writing) return;
    _writing = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      while (_dirty) {
        _dirty = false;
        await prefs.setString(prefsKey, jsonEncode([for (final d in _all) d.toJson()]));
      }
    } catch (_) {
      return;
    } finally {
      _writing = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

final draftsProvider = ChangeNotifierProvider<Drafts>((ref) => Drafts());

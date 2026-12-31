import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether a run opens a browser window to follow along in. Kept with the
/// app's other preferences.
class WatchRun extends StateNotifier<bool> {
  WatchRun() : super(true) {
    _load();
  }

  static const key = 'watch_run';

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (mounted) state = prefs.getBool(key) ?? state;
    } catch (_) {
      return;
    }
  }

  Future<void> set(bool watch) async {
    state = watch;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(key, watch);
    } catch (_) {
      return;
    }
  }
}

final watchRunProvider = StateNotifierProvider<WatchRun, bool>((ref) => WatchRun());

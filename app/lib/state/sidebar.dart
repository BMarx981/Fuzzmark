import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether the project sidebar is shrunk to icons, on the screens that need
/// the room (the builders and results) and on the others. Each kind keeps
/// its own choice, so widening it in a builder leaves the rest alone.
class SidebarShrunk {
  const SidebarShrunk({this.reading = false, this.working = true});

  /// On the project's own screens and a page's.
  final bool reading;

  /// On the test builder, the journey builder, and results.
  final bool working;

  bool on({required bool working}) => working ? this.working : reading;
}

/// The user's choice, kept with the app's other preferences.
class SidebarController extends StateNotifier<SidebarShrunk> {
  SidebarController() : super(const SidebarShrunk()) {
    _load();
  }

  static const readingKey = 'sidebar_shrunk';
  static const workingKey = 'sidebar_shrunk_in_builders';

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      state = SidebarShrunk(
        reading: prefs.getBool(readingKey) ?? state.reading,
        working: prefs.getBool(workingKey) ?? state.working,
      );
    } catch (_) {
      return;
    }
  }

  Future<void> set(bool shrunk, {required bool working}) async {
    state = SidebarShrunk(
      reading: working ? state.reading : shrunk,
      working: working ? shrunk : state.working,
    );
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(working ? workingKey : readingKey, shrunk);
    } catch (_) {
      return;
    }
  }
}

final sidebarProvider =
    StateNotifierProvider<SidebarController, SidebarShrunk>((ref) => SidebarController());

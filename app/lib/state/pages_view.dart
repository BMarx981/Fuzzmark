import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How Pages shows the scan: as a tree, or as a grid of pictures.
enum PagesView { tree, grid }

/// The user's choice, kept with the app's other preferences.
class PagesViewController extends StateNotifier<PagesView> {
  PagesViewController() : super(PagesView.tree) {
    _load();
  }

  static const key = 'pages_view';

  bool _chosen = false;

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = PagesView.values.asNameMap()[prefs.getString(key)];
      if (mounted && !_chosen && saved != null) state = saved;
    } catch (_) {
      return;
    }
  }

  Future<void> set(PagesView view) async {
    _chosen = true;
    state = view;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, view.name);
    } catch (_) {
      return;
    }
  }
}

final pagesViewProvider =
    StateNotifierProvider<PagesViewController, PagesView>((ref) => PagesViewController());

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether the app follows macOS, or stays light or dark. Kept with the
/// app's other preferences, so it holds from one launch to the next.
class Appearance extends StateNotifier<ThemeMode> {
  Appearance() : super(ThemeMode.system) {
    _load();
  }

  static const key = 'appearance';

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = _parse(prefs.getString(key));
      if (mounted && saved != null) state = saved;
    } catch (_) {
      return;
    }
  }

  static ThemeMode? _parse(String? name) => switch (name) {
        'system' => ThemeMode.system,
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => null,
      };

  Future<void> set(ThemeMode mode) async {
    state = mode;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, mode.name);
    } catch (_) {
      return;
    }
  }
}

final appearanceProvider =
    StateNotifierProvider<Appearance, ThemeMode>((ref) => Appearance());

/// The menu that picks System, Light, or Dark.
class AppearanceMenu extends ConsumerWidget {
  const AppearanceMenu({super.key});

  static const _labels = {
    ThemeMode.system: 'Match macOS',
    ThemeMode.light: 'Light',
    ThemeMode.dark: 'Dark',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(appearanceProvider);
    return PopupMenuButton<ThemeMode>(
      key: const Key('appearance'),
      tooltip: 'Appearance: ${_labels[mode]}',
      icon: Icon(switch (mode) {
        ThemeMode.light => Icons.light_mode_outlined,
        ThemeMode.dark => Icons.dark_mode_outlined,
        ThemeMode.system => Icons.brightness_auto_outlined,
      }),
      onSelected: (m) => ref.read(appearanceProvider.notifier).set(m),
      itemBuilder: (_) => [
        for (final MapEntry(key: m, value: label) in _labels.entries)
          CheckedPopupMenuItem(
            key: Key('appearance-${m.name}'),
            value: m,
            checked: m == mode,
            child: Text(label),
          ),
      ],
    );
  }
}

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class ThemeModeNotifier extends Notifier<ThemeMode> {
  bool _changed = false;
  Future<void> _writes = Future.value();
  ThemeMode _saved = ThemeMode.system;
  int _version = 0;

  @override
  ThemeMode build() {
    _loadSavedTheme();
    return ThemeMode.system;
  }

  Future<File?> _themeFile() async {
    if (kIsWeb) return null;
    final dir = await getApplicationDocumentsDirectory();
    return File(p.join(dir.path, 'theme_mode.txt'));
  }

  Future<void> _loadSavedTheme() async {
    try {
      final file = await _themeFile();
      if (file == null || !await file.exists()) return;
      final value = (await file.readAsString()).trim();
      if (!ref.mounted || _changed) return;
      state = _saved = switch (value) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
    } catch (_) {}
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _changed = true;
    final ticket = ++_version;
    state = mode;
    final write = _writes.then((_) async {
      final file = await _themeFile();
      if (file != null) await file.writeAsString(mode.name, flush: true);
      _saved = mode;
    });
    _writes = write.catchError((Object _) {});
    try {
      await write;
    } catch (_) {
      if (ref.mounted && ticket == _version) state = _saved;
      rethrow;
    }
  }
}

final themeModeProvider =
    NotifierProvider<ThemeModeNotifier, ThemeMode>(ThemeModeNotifier.new);

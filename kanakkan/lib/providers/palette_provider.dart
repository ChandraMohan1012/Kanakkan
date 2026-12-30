import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

enum AppPalette { teal, amber }

class PaletteNotifier extends Notifier<AppPalette> {
  bool _changed = false;
  Future<void> _writes = Future.value();
  AppPalette _saved = AppPalette.teal;
  int _version = 0;

  @override
  AppPalette build() {
    _loadSavedTheme();
    return AppPalette.teal;
  }

  Future<File?> _themeFile() async {
    if (kIsWeb) return null;
    final dir = await getApplicationDocumentsDirectory();
    return File(p.join(dir.path, 'kanakkan_palette.txt'));
  }

  Future<void> _loadSavedTheme() async {
    try {
      final file = await _themeFile();
      if (file == null || !await file.exists()) return;
      final value = (await file.readAsString()).trim();
      if (!ref.mounted || _changed) return;
      state = _saved = switch (value) {
        'amber' => AppPalette.amber,
        _ => AppPalette.teal,
      };
    } catch (_) {}
  }

  Future<void> setPalette(AppPalette mode) async {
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

final paletteProvider = NotifierProvider<PaletteNotifier, AppPalette>(
  PaletteNotifier.new,
);

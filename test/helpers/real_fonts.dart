// Loads real fonts into widget tests so text has its true width.
//
// Flutter tests draw text in a placeholder font whose letters are all full
// width, which makes text look far wider than on a phone. This loads the
// Roboto files that ship with the Flutter SDK, under the names google_fonts
// asks for, so layout checks match a real device more closely. The app's
// theme uses Inter; Roboto stands in for it, and the layout test also runs at
// 1.3x text, which covers the small width difference.
import 'dart:io';

import 'package:flutter/services.dart';

Future<bool> loadRealFonts() async {
  final root = _flutterRoot();
  if (root == null) return false;
  final dir = Directory('$root/bin/cache/artifacts/material_fonts');
  if (!dir.existsSync()) return false;

  // google_fonts weight -> Roboto file. Roboto has no 600 weight; Medium is
  // the closer match on width.
  const files = {
    100: 'Roboto-Thin',
    200: 'Roboto-Light',
    300: 'Roboto-Light',
    400: 'Roboto-Regular',
    500: 'Roboto-Medium',
    600: 'Roboto-Medium',
    700: 'Roboto-Bold',
    800: 'Roboto-Black',
    900: 'Roboto-Black',
  };

  ByteData? read(String name) {
    final file = File('${dir.path}/$name.ttf');
    if (!file.existsSync()) return null;
    return ByteData.view(Uint8List.fromList(file.readAsBytesSync()).buffer);
  }

  // Plain family names, for theme text without a google_fonts name.
  for (final family in ['Roboto', 'Inter']) {
    final loader = FontLoader(family);
    for (final name in files.values.toSet()) {
      final data = read(name);
      if (data != null) loader.addFont(Future.value(data));
    }
    await loader.load();
  }

  // google_fonts family names, such as Roboto_700 or Inter_regular.
  for (final family in ['Roboto', 'Inter']) {
    for (final entry in files.entries) {
      for (final italic in [false, true]) {
        final weight = entry.key == 400 ? '' : '${entry.key}';
        final style = italic ? 'italic' : (entry.key == 400 ? 'regular' : '');
        final italicName = entry.value == 'Roboto-Regular'
            ? 'Roboto-Italic'
            : '${entry.value}Italic';
        final data =
            read(italic ? italicName : entry.value) ?? read(entry.value);
        if (data == null) continue;
        final loader = FontLoader('${family}_$weight$style')
          ..addFont(Future.value(data));
        await loader.load();
      }
    }
  }
  return true;
}

String? _flutterRoot() {
  final fromEnv = Platform.environment['FLUTTER_ROOT'];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
  // The test runner is <root>/bin/cache/dart-sdk/bin/dart.
  final exe = File(Platform.resolvedExecutable);
  final candidate = exe.parent.parent.parent.parent.parent;
  if (Directory('${candidate.path}/bin/cache/artifacts').existsSync()) {
    return candidate.path;
  }
  return null;
}

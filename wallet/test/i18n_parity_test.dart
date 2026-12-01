import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Every language file has every English key, with the same {placeholders},
/// so no screen falls back to a key name or loses a number.
void main() {
  final dir = Directory('assets/i18n');
  final placeholder = RegExp(r'\{(\w+)\}');
  Map<String, dynamic> load(File f) =>
      jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  Set<String> names(String v) =>
      placeholder.allMatches(v).map((m) => m.group(1)!).toSet();

  final en = load(File('assets/i18n/en.json'));
  final files = dir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.json'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  test('there are 17 languages', () => expect(files.length, 17));

  for (final file in files) {
    final lang = file.uri.pathSegments.last;
    test('$lang has every English key with the same placeholders', () {
      final map = load(file);
      final missing = en.keys.where((k) => !map.containsKey(k)).toList();
      expect(missing, isEmpty, reason: '$lang is missing keys');
      final wrong = en.keys
          .where((k) =>
              names('${en[k]}').length != names('${map[k]}').length ||
              !names('${en[k]}').containsAll(names('${map[k]}')))
          .toList();
      expect(wrong, isEmpty, reason: '$lang has different placeholders');
    });
  }
}

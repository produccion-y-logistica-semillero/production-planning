// lib/shared/tutorial/tutorial_progress.dart
//
// Which tutorials of the path the user has finished, so the map can show how
// far along they are. One tutorial id per line in tutorial_progress.txt, next
// to workspace.txt (it belongs to the app, not to a workspace). Reading or
// writing it never blocks or breaks the tutorial: a failure just means the
// progress is not remembered.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Ids of the finished tutorials.
final ValueNotifier<Set<String>> completedTutorials =
    ValueNotifier<Set<String>>(<String>{});

Future<File> _progressFile() async {
  final dir = await getApplicationSupportDirectory();
  return File(p.join(dir.path, 'tutorial_progress.txt'));
}

/// Reads the saved progress into [completedTutorials].
Future<void> loadTutorialProgress() async {
  try {
    final file = await _progressFile();
    if (!await file.exists()) return;
    final ids = (await file.readAsLines())
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toSet();
    completedTutorials.value = {...completedTutorials.value, ...ids};
  } catch (_) {
    // Progress is a convenience; ignore an unreadable file.
  }
}

/// Remembers that tutorial [id] was finished.
Future<void> markTutorialDone(String id) async {
  if (completedTutorials.value.contains(id)) return;
  completedTutorials.value = {...completedTutorials.value, id};
  try {
    final file = await _progressFile();
    await file.writeAsString(completedTutorials.value.join('\n'));
  } catch (_) {
    // Kept in memory for this session at least.
  }
}

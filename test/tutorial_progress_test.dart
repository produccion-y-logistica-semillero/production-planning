// The path remembers which tutorials were finished, between sessions.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:production_planning/shared/tutorial/tutorial_progress.dart';

class _FakePathProvider extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  final String path;
  _FakePathProvider(this.path);
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pp_progress_');
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
    completedTutorials.value = <String>{};
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  test('a finished tutorial is saved and read back in a new session', () async {
    await markTutorialDone('m1_una_maquina');
    await markTutorialDone('m2_crear_estacion');
    await markTutorialDone('m1_una_maquina'); // twice: still once

    final saved = await File(p.join(dir.path, 'tutorial_progress.txt'))
        .readAsLines();
    expect(saved.toSet(), {'m1_una_maquina', 'm2_crear_estacion'});
    expect(saved.length, 2);

    // A new session starts with nothing in memory and reads the file.
    completedTutorials.value = <String>{};
    await loadTutorialProgress();
    expect(completedTutorials.value,
        {'m1_una_maquina', 'm2_crear_estacion'});
  });

  test('without a saved file the progress is empty', () async {
    await loadTutorialProgress();
    expect(completedTutorials.value, isEmpty);
  });
}

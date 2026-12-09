// The guided tutorial opens its workspace without example data: stations,
// machines, routes and programs start empty, but the catalogs the app needs
// (status, environments, dispatch rules) are there. A normal workspace keeps
// its examples.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:production_planning/core/data/db/sqllite_database_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakePathProvider extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  final String path;
  _FakePathProvider(this.path);
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

Future<int> _count(Database db, String table) async {
  final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM $table');
  return rows.first['c'] as int;
}

void main() {
  late Directory dir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pp_clean_ws_');
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
    await SQLLiteDatabaseProvider.closeDatabaseConnection();
  });

  tearDown(() async {
    await SQLLiteDatabaseProvider.closeDatabaseConnection();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  test('a workspace opened without examples has no stations, machines, '
      'routes or programs, only the catalogs', () async {
    final db =
        await SQLLiteDatabaseProvider.open('Tutorial', seedExamples: false);
    for (final table in [
      'MACHINE_TYPES',
      'MACHINES',
      'sequences',
      'tasks',
      'TaskDependency',
      'setup_times',
      'MACHINE_INACTIVITIES',
      'orders',
      'jobs',
      'job_preemption',
      'job_task_machine_times',
    ]) {
      expect(await _count(db, table), 0, reason: table);
    }
    for (final table in [
      'STATUS',
      'environments',
      'dispatch_rules',
      'types_x_rules',
    ]) {
      expect(await _count(db, table), greaterThan(0), reason: table);
    }
  });

  test('the examples of a normal workspace have neutral names', () async {
    final db = await SQLLiteDatabaseProvider.open('default');
    Future<List<String>> names(String sql) async =>
        [for (final r in await db.rawQuery(sql)) r.values.first as String];

    final sequences = await names('SELECT name FROM sequences');
    final stations = await names('SELECT name FROM MACHINE_TYPES');
    final machines = await names('SELECT machine_name FROM MACHINES');
    final jobs = await names('SELECT job_name FROM jobs');

    expect(sequences, everyElement(matches(RegExp(r'^Secuencia \d+$'))));
    expect(stations, everyElement(matches(RegExp(r'^Estación \d+$'))));
    expect(machines, everyElement(matches(RegExp(r'^Máquina \d+$'))));
    expect(jobs, everyElement(matches(RegExp(r'^Trabajo \d+$'))));
    // The names stay different from each other (the ids are kept).
    expect(machines.toSet().length, machines.length);
    expect(sequences.toSet().length, sequences.length);
  });

  test('a normal workspace keeps its examples', () async {
    final db = await SQLLiteDatabaseProvider.open('default');
    expect(await _count(db, 'MACHINES'), greaterThan(0));
    expect(await _count(db, 'sequences'), greaterThan(0));
    expect(await _count(db, 'jobs'), greaterThan(0));
    expect(p.basename(db.path), SQLLiteDatabaseProvider.fileNameFor('default'));
  });
}

// The tutorial starting data and the exercise checks: each check names what is
// wrong and passes once the user's work is right.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:production_planning/core/data/db/sqllite_database_provider.dart';
import 'package:production_planning/shared/tutorial/tutorial_exercises.dart';
import 'package:production_planning/shared/tutorial/tutorial_path.dart';
import 'package:production_planning/shared/tutorial/tutorial_seeds.dart';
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

const _stations = [
  SeedStation('Mezcla', ['Mezcladora']),
  SeedStation('Horno', ['Horno A']),
  SeedStation('Empaque', ['Empacadora']),
];

Future<int> _count(String table) async {
  final rows = await SQLLiteDatabaseProvider.current!
      .rawQuery('SELECT COUNT(*) AS c FROM $table');
  return rows.first['c'] as int;
}

/// A program with one job per route id in [routeIds].
Future<void> _program(List<int> routeIds) async {
  final db = SQLLiteDatabaseProvider.current!;
  final order = await db.insert('orders', {'reg_date': '2025-01-01'});
  for (var i = 0; i < routeIds.length; i++) {
    await db.insert('jobs', {
      'sequence_id': routeIds[i],
      'order_id': order,
      'job_name': 'Trabajo ${i + 1}',
      'due_date': '2025-01-02',
      'available_date': '2025-01-01 07:00:00',
      'priority': 1,
    });
  }
}

void main() {
  late Directory dir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pp_exercises_');
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
    await SQLLiteDatabaseProvider.closeDatabaseConnection();
    await SQLLiteDatabaseProvider.open('Tutorial', seedExamples: false);
  });

  tearDown(() async {
    await SQLLiteDatabaseProvider.closeDatabaseConnection();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  test('the starting data creates stations, machines and routes', () async {
    await seedWorkspace(stations: _stations, routes: const [
      SeedRoute('Pan', ['Mezcla', 'Horno', 'Empaque']),
      SeedRoute('Libre', ['Horno', 'Empaque'], connected: false),
    ]);
    expect(await _count('MACHINE_TYPES'), 3);
    expect(await _count('MACHINES'), 3);
    expect(await _count('sequences'), 2);
    expect(await _count('tasks'), 5);
    expect(await _count('TaskDependency'), 2); // only the connected route
  });

  test('the starting data can leave a program with its times', () async {
    await seedWorkspace(stations: _stations, routes: const [
      SeedRoute('Pan', ['Mezcla', 'Horno', 'Empaque']),
    ], programs: const [
      SeedProgram('Pan', [
        SeedJob('Lote 1', 2, [30, 45, 15]),
        SeedJob('Lote 2', 1, [20, 50, 10]),
      ]),
    ]);
    expect(await _count('orders'), 1);
    expect(await _count('jobs'), 2);
    expect(await _count('job_task_machine_times'), 6); // 2 jobs x 3 stations
    final times = await SQLLiteDatabaseProvider.current!.rawQuery(
        'SELECT processing_minutes FROM job_task_machine_times '
        'ORDER BY id LIMIT 3');
    expect(times.map((r) => r['processing_minutes']), [30, 45, 15]);
  });

  test('every tutorial of the path seeds its starting data without errors',
      () async {
    for (final tour in kPathTours.where((t) => t.setup != null)) {
      await SQLLiteDatabaseProvider.closeDatabaseConnection();
      await SQLLiteDatabaseProvider.open('Tutorial${tour.id}',
          seedExamples: false);
      await tour.setup!();
      expect(await _count('MACHINE_TYPES'), greaterThan(0), reason: tour.id);
    }
  });

  test('the modules list only tutorials that exist, each exactly once', () {
    final ids = kPathTours.map((t) => t.id).toList();
    expect(ids.toSet().length, ids.length);
    final inModules = [for (final m in kModules) ...m.tourIds];
    expect(inModules.toSet(), ids.toSet());
    for (final tour in kPathTours) {
      for (final needed in tour.requires) {
        expect(ids.indexOf(needed), lessThan(ids.indexOf(tour.id)),
            reason: '${tour.id} needs $needed first');
      }
    }
  });

  test('a seed route over an unknown station fails loudly', () async {
    expect(
        () => seedWorkspace(
            stations: _stations, routes: const [SeedRoute('X', ['Nada'])]),
        throwsStateError);
  });

  test('stations and machines: pending, then right', () async {
    expect(await checkStationPintura(), isNotEmpty);
    await seedWorkspace(stations: const [SeedStation('Pintura', [])]);
    expect(await checkStationPintura(), isEmpty);
    expect(await checkMachineInPintura(), isNotEmpty);
    expect(await checkParallelPintura(), contains(contains('0')));

    final db = SQLLiteDatabaseProvider.current!;
    final id = (await db.query('MACHINE_TYPES')).first['machine_type_id'];
    for (var i = 1; i <= 3; i++) {
      await db.insert('MACHINES', {
        'machine_type_id': id,
        'machine_name': 'Pintora $i',
        'status_id': 1,
        'availability_time': '2025-01-01 07:00:00',
      });
      if (i == 1) expect(await checkMachineInPintura(), isEmpty);
      expect(await checkParallelPintura(), i == 3 ? isEmpty : isNotEmpty);
    }
  });

  test('chained route: needs a second route with all arrows', () async {
    // The example's route alone is not enough.
    await seedWorkspace(stations: _stations, routes: const [
      SeedRoute('Ejemplo', ['Mezcla', 'Horno', 'Empaque']),
      SeedRoute('Sin flechas', ['Mezcla', 'Empaque', 'Horno'], connected: false),
    ]);
    final errors = await checkChainedRoute();
    expect(errors.single, contains('flechas'));

    await seedWorkspace(stations: const [], routes: const []);
    final db = SQLLiteDatabaseProvider.current!;
    // Join the second route in a chain.
    final seq = (await db.query('sequences', where: "name = 'Sin flechas'"))
        .first['sequence_id'];
    final tasks = await db.query('tasks',
        where: 'sequence_id = ?', whereArgs: [seq], orderBy: 'task_id');
    for (var i = 0; i + 1 < tasks.length; i++) {
      await db.insert('TaskDependency', {
        'predecessor_id': tasks[i]['task_id'],
        'successor_id': tasks[i + 1]['task_id'],
        'sequence_id': seq,
      });
    }
    expect(await checkChainedRoute(), isEmpty);
  });

  test('free route: arrows are a mistake, a second free route passes',
      () async {
    await seedWorkspace(stations: _stations, routes: const [
      SeedRoute('Ejemplo', ['Mezcla', 'Horno', 'Empaque'], connected: false),
      SeedRoute('Mía', ['Horno', 'Empaque']), // connected: wrong
    ]);
    expect(await checkFreeRoute(), contains(contains('flechas')));

    final db = SQLLiteDatabaseProvider.current!;
    await db.delete('TaskDependency');
    expect(await checkFreeRoute(), isEmpty);
  });

  test('single machine program: three jobs on a one-station route', () async {
    await seedWorkspace(
        stations: const [SeedStation('Corte', ['Cortadora'])],
        routes: const [SeedRoute('Corte simple', ['Corte'])]);
    final route = (await SQLLiteDatabaseProvider.current!.query('sequences'))
        .first['sequence_id'] as int;

    expect(await checkSingleMachineProgram(), isNotEmpty); // no program yet
    await _program([route, route]); // the example's program
    expect(await checkSingleMachineProgram(), isNotEmpty);
    await _program([route, route]); // the user's, but only two jobs
    expect(await checkSingleMachineProgram(), contains(contains('3')));
    await _program([route, route, route]);
    expect(await checkSingleMachineProgram(), isEmpty);
  });
}

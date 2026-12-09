// lib/shared/tutorial/tutorial_seeds.dart
//
// A short tutorial teaches one thing and skips what the user already learned
// in the earlier ones. Its workspace starts empty, so each tutorial declares
// here what the earlier ones would have left behind (stations, machines and
// routes) and it is created before the first step.
import 'package:production_planning/core/data/db/sqllite_database_provider.dart';

/// A station and the machines it already has.
class SeedStation {
  final String name;
  final String description;
  final List<String> machines;
  const SeedStation(this.name, this.machines, {this.description = ''});
}

/// A route over stations already seeded. [connected] draws the arrows
/// (precedences) between consecutive stations; without them the order of the
/// stations is free.
class SeedRoute {
  final String name;
  final List<String> stations;
  final bool connected;
  const SeedRoute(this.name, this.stations, {this.connected = true});
}

/// Creates [stations] (with their machines) and [routes] in the open
/// workspace. Does nothing when no workspace is open.
Future<void> seedWorkspace({
  List<SeedStation> stations = const [],
  List<SeedRoute> routes = const [],
}) async {
  final db = SQLLiteDatabaseProvider.current;
  if (db == null) return;
  final now = DateTime.now().toString();
  final stationIds = <String, int>{};

  for (final s in stations) {
    final id = await db.insert(
        'MACHINE_TYPES', {'name': s.name, 'description': s.description});
    stationIds[s.name] = id;
    for (final machine in s.machines) {
      await db.insert('MACHINES', {
        'machine_type_id': id,
        'machine_name': machine,
        'status_id': 1, // Active
        'processing_percentage': 100.0,
        'preparation_percentage': 100.0,
        'rest_percentage': 100.0,
        'continue_capacity': 0,
        'availability_time': now,
        'start_mode': 0, // MachineStartMode.now
      });
    }
  }

  for (final r in routes) {
    final sequenceId = await db.insert('sequences', {'name': r.name});
    int? previousTask;
    for (final station in r.stations) {
      final stationId = stationIds[station];
      if (stationId == null) {
        throw StateError('Tutorial seed: route "${r.name}" uses the unknown '
            'station "$station".');
      }
      final taskId = await db.insert('tasks', {
        'n_proc_units': '2024-01-01 01:00:00',
        'description': '',
        'sequence_id': sequenceId,
        'machine_type_id': stationId,
        'allow_preemption': 0,
      });
      if (r.connected && previousTask != null) {
        await db.insert('TaskDependency', {
          'predecessor_id': previousTask,
          'successor_id': taskId,
          'sequence_id': sequenceId,
        });
      }
      previousTask = taskId;
    }
  }
}

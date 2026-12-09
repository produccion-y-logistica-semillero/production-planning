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

/// A job of a seeded program: [minutes] is the processing time at each
/// station of its route, in route order.
class SeedJob {
  final String name;
  final int priority;
  final List<int> minutes;
  const SeedJob(this.name, this.priority, this.minutes);
}

/// A program already created, with [jobs] on the seeded route [route] (they
/// are due the next day; the first machine of each station processes them).
class SeedProgram {
  final String route;
  final List<SeedJob> jobs;
  const SeedProgram(this.route, this.jobs);
}

String _two(int n) => n.toString().padLeft(2, '0');
String _day(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';

/// Creates [stations] (with their machines), [routes] and [programs] in the
/// open workspace. Does nothing when no workspace is open.
Future<void> seedWorkspace({
  List<SeedStation> stations = const [],
  List<SeedRoute> routes = const [],
  List<SeedProgram> programs = const [],
}) async {
  final db = SQLLiteDatabaseProvider.current;
  if (db == null) return;
  final now = DateTime.now().toString();
  final stationIds = <String, int>{};
  final firstMachine = <String, int>{};
  final routeIds = <String, int>{};
  final routeTasks = <String, List<int>>{};

  for (final s in stations) {
    final id = await db.insert(
        'MACHINE_TYPES', {'name': s.name, 'description': s.description});
    stationIds[s.name] = id;
    for (final machine in s.machines) {
      final machineId = await db.insert('MACHINES', {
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
      firstMachine.putIfAbsent(s.name, () => machineId);
    }
  }

  for (final r in routes) {
    final sequenceId = await db.insert('sequences', {'name': r.name});
    routeIds[r.name] = sequenceId;
    routeTasks[r.name] = [];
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
      routeTasks[r.name]!.add(taskId);
    }
  }

  final today = DateTime.now();
  for (final p in programs) {
    final sequenceId = routeIds[p.route];
    final tasks = routeTasks[p.route];
    if (sequenceId == null || tasks == null) {
      throw StateError('Tutorial seed: the program uses the unknown route '
          '"${p.route}".');
    }
    final stationOfTask = [
      for (final r in routes)
        if (r.name == p.route) ...r.stations
    ];
    final orderId = await db.insert('orders', {'reg_date': _day(today)});
    for (final j in p.jobs) {
      final jobId = await db.insert('jobs', {
        'sequence_id': sequenceId,
        'order_id': orderId,
        'job_name': j.name,
        'due_date': _day(today.add(const Duration(days: 1))),
        'available_date': '${_day(today)} 07:00:00',
        'priority': j.priority,
      });
      for (var i = 0; i < tasks.length; i++) {
        await db.insert('job_task_machine_times', {
          'job_id': jobId,
          'task_id': tasks[i],
          'machine_id': firstMachine[stationOfTask[i]],
          'processing_minutes': j.minutes[i],
          'preparation_minutes': 0,
          'rest_minutes': 0,
        });
      }
    }
  }
}

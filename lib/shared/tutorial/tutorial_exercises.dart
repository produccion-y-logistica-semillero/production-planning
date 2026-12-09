// lib/shared/tutorial/tutorial_exercises.dart
//
// The practice exercise that closes each short tutorial. Every check reads
// what the user built in the Tutorial workspace and returns what is still
// wrong, in plain words (empty when the exercise is right), so the tutorial
// can tell them exactly what to fix.
import 'package:production_planning/core/data/db/sqllite_database_provider.dart';
import 'package:production_planning/shared/tutorial/tutorial_controller.dart';

Future<List<Map<String, Object?>>> _query(String sql,
    [List<Object?> args = const []]) async {
  final db = SQLLiteDatabaseProvider.current;
  if (db == null) return const [];
  return db.rawQuery(sql, args);
}

Future<int> _count(String sql, [List<Object?> args = const []]) async {
  final rows = await _query(sql, args);
  if (rows.isEmpty) return 0;
  return (rows.first.values.first as num?)?.toInt() ?? 0;
}

/// Shape of a route: how many stations it has and how many arrows join them.
class _Shape {
  final int tasks;
  final int arrows;
  final int stations;
  const _Shape(this.tasks, this.arrows, this.stations);
  bool get chained => tasks >= 2 && arrows == tasks - 1;
  bool get free => tasks >= 2 && arrows == 0;
}

Future<_Shape> _shapeOf(int sequenceId) async {
  final tasks =
      await _count('SELECT COUNT(*) FROM tasks WHERE sequence_id = ?', [sequenceId]);
  final arrows = await _count(
      'SELECT COUNT(*) FROM TaskDependency WHERE sequence_id = ?', [sequenceId]);
  final stations = await _count(
      'SELECT COUNT(DISTINCT machine_type_id) FROM tasks WHERE sequence_id = ?',
      [sequenceId]);
  return _Shape(tasks, arrows, stations);
}

/// Route ids of the jobs of the newest program, one entry per job.
Future<List<int>> _newestProgramRoutes() async {
  final rows = await _query(
      'SELECT sequence_id FROM jobs WHERE order_id = (SELECT MAX(order_id) FROM orders)');
  return [for (final r in rows) (r['sequence_id'] as num).toInt()];
}

Future<int> _programCount() => _count('SELECT COUNT(*) FROM orders');

Future<int> _machinesOfStation(String station) => _count(
    'SELECT COUNT(*) FROM MACHINES m JOIN MACHINE_TYPES t '
    'ON t.machine_type_id = m.machine_type_id WHERE LOWER(t.name) = LOWER(?)',
    [station]);

Future<bool> _stationExists(String station) async =>
    await _count('SELECT COUNT(*) FROM MACHINE_TYPES WHERE LOWER(name) = LOWER(?)',
        [station]) >
    0;

// ── Module 1 ────────────────────────────────────────────────────────────────

/// 1.1: a second program with three jobs on the single-station route.
Future<List<String>> checkSingleMachineProgram() async {
  final errors = <String>[];
  if (await _programCount() < 2) {
    errors.add('Crea un programa nuevo (distinto del que hicimos juntos).');
    return errors;
  }
  final routes = await _newestProgramRoutes();
  if (routes.length < 3) {
    errors.add('El programa nuevo debe tener 3 trabajos; tiene ${routes.length}.');
  }
  for (final id in routes.toSet()) {
    final shape = await _shapeOf(id);
    if (shape.tasks != 1) {
      errors.add('Todos los trabajos deben usar la ruta de una sola estación.');
      break;
    }
  }
  return errors;
}

Future<List<_Shape>> _allRouteShapes() async {
  final rows = await _query('SELECT sequence_id FROM sequences');
  return [
    for (final r in rows) await _shapeOf((r['sequence_id'] as num).toInt())
  ];
}

/// 1.2: a second route through the three stations, each one waiting for the
/// previous (the tutorial's own example is the first).
Future<List<String>> checkChainedRoute() async {
  final shapes = await _allRouteShapes();
  if (shapes.where((s) => s.chained && s.tasks >= 3).length >= 2) {
    return const [];
  }
  final yours = shapes.length < 2 ? null : shapes.last;
  if (yours == null) {
    return const ['Crea una ruta nueva, distinta de la del ejemplo.'];
  }
  if (yours.tasks < 3) {
    return ['Tu ruta nueva debe tener las 3 estaciones y tiene ${yours.tasks}.'];
  }
  return [
    'Conecta las estaciones en cadena: la ruta debe tener '
        '${yours.tasks - 1} flechas y tiene ${yours.arrows}.'
  ];
}

/// 1.3: a second route over two or more stations with no arrows.
Future<List<String>> checkFreeRoute() async {
  final shapes = await _allRouteShapes();
  if (shapes.where((s) => s.free).length >= 2) return const [];
  final yours = shapes.length < 2 ? null : shapes.last;
  if (yours == null) {
    return const ['Crea una ruta nueva, distinta de la del ejemplo.'];
  }
  if (yours.tasks < 2) {
    return const ['Tu ruta nueva debe tener al menos 2 estaciones.'];
  }
  return const [
    'La ruta no debe tener flechas: quita las conexiones entre estaciones '
        'para que el orden sea libre.'
  ];
}

// ── Module 2 ────────────────────────────────────────────────────────────────

/// 2.1: the station "Pintura".
Future<List<String>> checkStationPintura() async => await _stationExists('Pintura')
    ? const []
    : const ['Falta la estación "Pintura". Escribe el nombre exactamente así.'];

/// 2.2: a machine in "Pintura".
Future<List<String>> checkMachineInPintura() async {
  if (!await _stationExists('Pintura')) {
    return const ['No existe la estación "Pintura".'];
  }
  return await _machinesOfStation('Pintura') >= 1
      ? const []
      : const ['La estación "Pintura" todavía no tiene ninguna máquina.'];
}

/// 2.3: three parallel machines in "Pintura".
Future<List<String>> checkParallelPintura() async {
  if (!await _stationExists('Pintura')) {
    return const ['No existe la estación "Pintura".'];
  }
  final n = await _machinesOfStation('Pintura');
  return n >= 3
      ? const []
      : ['"Pintura" debe tener 3 máquinas en paralelo y tiene $n.'];
}

// ── Modules 3 to 5 ──────────────────────────────────────────────────────────

/// 3: a second program (the example's is the first) whose jobs follow two
/// different routes.
Future<List<String>> checkTwoRoutesProgram() async {
  if (await _programCount() < 2) {
    return const ['Crea un programa nuevo, distinto del del ejemplo.'];
  }
  final routes = (await _newestProgramRoutes()).toSet();
  return routes.length >= 2
      ? const []
      : const ['Los trabajos del programa deben usar 2 rutas distintas.'];
}

/// 4: the genetic algorithm configured and saved during the exercise.
Future<List<String>> checkGeneticConfigured() async =>
    tutorial.sawEvent('geneticConfigured')
        ? const []
        : const [
            'Abre el ajuste del genético, cambia un parámetro y pulsa '
                '"Guardar Configuracion".'
          ];

/// 5: a Gantt chart open on screen.
Future<List<String>> checkGanttOpen() async =>
    tutorial.anchor('gantt.chart') != null
        ? const []
        : const [
            'Abre el diagrama de Gantt del algoritmo pedido y déjalo en '
                'pantalla antes de revisar.'
          ];

// ── Module 6 ────────────────────────────────────────────────────────────────

const _needNewProgram = [
  'Crea un programa nuevo, distinto del que hicimos juntos.'
];

/// 6.1: every job in the newest program uses the same one-station route.
Future<List<String>> checkSingleMachineSystem() async {
  if (await _programCount() < 2) return _needNewProgram;
  final routes = await _newestProgramRoutes();
  if (routes.length < 2) return const ['Crea un programa con al menos 2 trabajos.'];
  for (final id in routes.toSet()) {
    final shape = await _shapeOf(id);
    if (shape.tasks != 1) {
      return const ['Single machine: la ruta debe tener una sola estación.'];
    }
  }
  final stations = await _count(
      'SELECT COUNT(DISTINCT machine_type_id) FROM tasks WHERE sequence_id IN '
      '(SELECT sequence_id FROM jobs WHERE order_id = (SELECT MAX(order_id) FROM orders))');
  return stations == 1
      ? const []
      : const ['Todos los trabajos deben usar la misma estación.'];
}

/// 6.2: every job follows the same chained route.
Future<List<String>> checkFlowShopSystem() async {
  if (await _programCount() < 2) return _needNewProgram;
  final routes = await _newestProgramRoutes();
  if (routes.length < 3) return const ['Crea un programa con al menos 3 trabajos.'];
  if (routes.toSet().length != 1) {
    return const ['Flow shop: todos los trabajos deben seguir la misma ruta.'];
  }
  final shape = await _shapeOf(routes.first);
  return shape.chained
      ? const []
      : const ['La ruta debe tener 2 o más estaciones conectadas en cadena.'];
}

/// 6.3: jobs follow different chained routes.
Future<List<String>> checkJobShopSystem() async {
  if (await _programCount() < 2) return _needNewProgram;
  final routes = (await _newestProgramRoutes()).toSet();
  if (routes.length < 2) {
    return const ['Job shop: los trabajos deben seguir rutas distintas.'];
  }
  for (final id in routes) {
    if (!(await _shapeOf(id)).chained) {
      return const [
        'Cada ruta debe tener 2 o más estaciones conectadas en cadena.'
      ];
    }
  }
  return const [];
}

/// 6.4: jobs whose route has several stations and no arrows.
Future<List<String>> checkOpenShopSystem() async {
  if (await _programCount() < 2) return _needNewProgram;
  final routes = await _newestProgramRoutes();
  if (routes.length < 2) return const ['Crea un programa con al menos 2 trabajos.'];
  for (final id in routes.toSet()) {
    if (!(await _shapeOf(id)).free) {
      return const [
        'Open shop: la ruta debe tener 2 o más estaciones sin flechas entre '
            'ellas.'
      ];
    }
  }
  return const [];
}

/// All the exercises, by name, so the tours can reference them as constants.
const TutorialExercise exSingleMachineProgram =
    TutorialExercise(checkSingleMachineProgram);
const TutorialExercise exChainedRoute = TutorialExercise(checkChainedRoute);
const TutorialExercise exFreeRoute = TutorialExercise(checkFreeRoute);
const TutorialExercise exStationPintura = TutorialExercise(checkStationPintura);
const TutorialExercise exMachineInPintura =
    TutorialExercise(checkMachineInPintura);
const TutorialExercise exParallelPintura =
    TutorialExercise(checkParallelPintura);
const TutorialExercise exTwoRoutesProgram =
    TutorialExercise(checkTwoRoutesProgram);
const TutorialExercise exGeneticConfigured =
    TutorialExercise(checkGeneticConfigured);
const TutorialExercise exGanttOpen = TutorialExercise(checkGanttOpen);
const TutorialExercise exSingleMachineSystem =
    TutorialExercise(checkSingleMachineSystem);
const TutorialExercise exFlowShopSystem = TutorialExercise(checkFlowShopSystem);
const TutorialExercise exJobShopSystem = TutorialExercise(checkJobShopSystem);
const TutorialExercise exOpenShopSystem = TutorialExercise(checkOpenShopSystem);

// Pruebas del TABU en Single Machine, Flow Shop, Open Shop y Job Shop.
//
// Va en test/tabu_search_test.dart (carpeta test/ en la raíz del proyecto,
// al lado de lib/). Se corre con:
//
//   flutter test test/tabu_search_test.dart
//
// Qué revisa, para cada ambiente:
//   * Factibilidad del horario: todos los trabajos/operaciones programados
//     una vez, sin cruces en una máquina, dentro del horario laboral, con la
//     duración completa y sin empezar antes de la fecha de llegada.
//   * Orden de ruta (Flow y Job Shop) y misma permutación en todas las
//     máquinas (Flow Shop).
//   * Alineación: el valor que reporta tabuStats.bestValue es el mismo que
//     se recalcula sobre el horario que quedó en output (lo que se evaluó es
//     lo que se programó).
//   * bestValue ≤ initialValue, y en Single y Flow (que tienen red de
//     seguridad) el TABU nunca queda peor que ninguna regla semilla.
//   * Determinismo: misma semilla → mismo horario.
//   * Casos borde (0 y 1 trabajo), arranque aleatorio, Flow Shop y Job Shop
//     por el isolate (lo que corren FlowShopAdapter y JobShopAdapter con
//     compute) y los helpers del diálogo.
//   * La orden 9 del seed (Flow Shop, 2 trabajos, descanso cada 8 min) con
//     todas las reglas de Flow, por compute como en la app.
//   * Instancias difíciles (Single 20 trabajos, Flow 12 × 4) con llegadas
//     escalonadas, entregas apretadas, prioridades, alistamientos entre
//     familias A/B/C y un mantenimiento de 12:00 a 13:00. Ahí se imprime una
//     tabla mejor regla vs. TABU y se verifica que los checkpoints de Flow
//     dan lo mismo que decodificar desde cero.
//
// Todas las fechas y duraciones son minutos exactos, así que los valores en
// minutos se pueden comparar con igualdad.

import 'package:dartz/dartz.dart' show Tuple2;
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart' show TimeOfDay;
import 'package:flutter_test/flutter_test.dart';
import 'package:production_planning/entities/machine_inactivity_entity.dart';
import 'package:production_planning/entities/tabu_objective.dart';
import 'package:production_planning/entities/tabu_params.dart';
import 'package:production_planning/entities/tabu_run_stats.dart';
import 'package:production_planning/presentation/2_orders/widgets/low_order/tabu_params_dialog.dart';
import 'package:production_planning/services/algorithms/flexible_job_shop.dart';
import 'package:production_planning/services/algorithms/flow_shop.dart';
import 'package:production_planning/services/algorithms/open_shop.dart';
import 'package:production_planning/services/algorithms/single_machine.dart';
import 'package:production_planning/services/scheduling/preemption_engine.dart'
    show ProcessingSegment;
import 'package:production_planning/shared/types/rnage.dart' show Range;

// ═══════════════════════════════════════════════════════════════════════════
// Datos comunes
// ═══════════════════════════════════════════════════════════════════════════

/// Lunes 7 de diciembre de 2026, 8:00: inicio de la orden.
final DateTime kStart = DateTime(2026, 12, 7, 8);

/// Día [day] después de kStart, a la hora [hour]:[minute].
DateTime _at(int day, int hour, [int minute = 0]) =>
    DateTime(2026, 12, 7 + day, hour, minute);

/// Jornada de 8:00 a 17:00, igual que START_SCHEDULE–END_SCHEDULE en
/// dependency_injection.dart.
const Tuple2<TimeOfDay, TimeOfDay> kWork = Tuple2(
  TimeOfDay(hour: 8, minute: 0),
  TimeOfDay(hour: 17, minute: 0),
);

Duration mins(int m) => Duration(minutes: m);

/// Parámetros cortos para que las pruebas corran rápido. El presupuesto de
/// tiempo es amplio a propósito: así la corrida termina por iteraciones y es
/// determinista.
TabuParams tabuFor(
  TabuObjective objective, {
  int maxIterations = 25,
  bool randomStart = false,
  int seed = 7,
}) =>
    TabuParams(
      maxIterations: maxIterations,
      intraAttempts: 15,
      interJobSamples: 4,
      maxDestinations: 2,
      timeBudgetMs: 60000,
      seed: seed,
      randomStart: randomStart,
      objective: objective,
    );

// ═══════════════════════════════════════════════════════════════════════════
// Recalcular el objetivo desde el horario (independiente del algoritmo)
// ═══════════════════════════════════════════════════════════════════════════

/// Un trabajo ya programado: lo que hace falta para cualquier objetivo.
class JobResult {
  final int jobId;
  final DateTime release;
  final DateTime end;
  final DateTime due;
  final int priority;

  const JobResult(this.jobId, this.release, this.end, this.due, this.priority);
}

/// Valor del objetivo con las mismas fórmulas que _tabuCost / _seedCost de
/// los algoritmos. Tardanza promedio sale como Σ Tj (sin dividir), igual que
/// lo busca el TABU; [reportedValue] la divide entre n.
int rawObjectiveValue(
  TabuObjective objective,
  List<JobResult> jobs, {
  required DateTime startDate,
  required Duration busy,
  required int machineCount,
}) {
  Duration flow = Duration.zero;
  Duration tardiness = Duration.zero;
  Duration weightedTardiness = Duration.zero;
  Duration earliness = Duration.zero;
  int tardyJobs = 0;
  int? maxLateness;
  DateTime lastEnd = startDate;

  for (final job in jobs) {
    flow += job.end.difference(job.release);
    if (job.end.isAfter(job.due)) {
      final Duration late = job.end.difference(job.due);
      tardiness += late;
      weightedTardiness += late * job.priority;
      tardyJobs++;
    } else {
      earliness += job.due.difference(job.end);
    }
    final int lateness = job.end.difference(job.due).inMinutes;
    if (maxLateness == null || lateness > maxLateness) maxLateness = lateness;
    if (job.end.isAfter(lastEnd)) lastEnd = job.end;
  }

  final int cmax = lastEnd.difference(startDate).inMinutes;
  return switch (objective) {
    TabuObjective.totalFlow => flow.inMinutes,
    TabuObjective.makespan => cmax,
    TabuObjective.totalTardiness => tardiness.inMinutes,
    TabuObjective.tardyJobs => tardyJobs,
    TabuObjective.totalEarliness => earliness.inMinutes,
    TabuObjective.totalWeightedTardiness => weightedTardiness.inMinutes,
    TabuObjective.averageTardiness => tardiness.inMinutes,
    TabuObjective.maxLateness => maxLateness ?? 0,
    TabuObjective.idle => machineCount * cmax - busy.inMinutes,
  };
}

/// Lo que muestra TabuRunStats: igual que el valor crudo, salvo tardanza
/// promedio, que se divide entre n.
int reportedValue(TabuObjective objective, int raw, int jobCount) =>
    objective == TabuObjective.averageTardiness && jobCount > 0
        ? (raw / jobCount).round()
        : raw;

// ═══════════════════════════════════════════════════════════════════════════
// Revisiones de factibilidad
// ═══════════════════════════════════════════════════════════════════════════

class BusySpan {
  final DateTime start;
  final DateTime end;
  final String label;

  const BusySpan(this.start, this.end, this.label);
}

/// Ningún par de intervalos se cruza (tocarse en un extremo sí vale).
void expectNoOverlap(List<BusySpan> intervals, String where) {
  final List<BusySpan> sorted = [...intervals]
    ..sort((a, b) => a.start.compareTo(b.start));
  for (int i = 1; i < sorted.length; i++) {
    final BusySpan prev = sorted[i - 1];
    final BusySpan next = sorted[i];
    expect(next.start.isBefore(prev.end), isFalse,
        reason: '$where: ${prev.label} (${prev.start} → ${prev.end}) se '
            'cruza con ${next.label} (${next.start} → ${next.end})');
  }
}

/// Cada segmento cae dentro de la jornada 8:00–17:00 de un mismo día.
void expectInWorkingHours(List<ProcessingSegment> segments, String where) {
  final int open = kWork.value1.hour * 60 + kWork.value1.minute;
  final int close = kWork.value2.hour * 60 + kWork.value2.minute;
  for (final ProcessingSegment s in segments) {
    final bool sameDay = s.start.year == s.end.year &&
        s.start.month == s.end.month &&
        s.start.day == s.end.day;
    final int startMinute = s.start.hour * 60 + s.start.minute;
    final int endMinute = s.end.hour * 60 + s.end.minute;
    expect(sameDay && startMinute >= open && endMinute <= close, isTrue,
        reason: '$where: segmento ${s.start} → ${s.end} fuera de la jornada');
  }
}

Duration totalOf(List<ProcessingSegment> segments) =>
    segments.fold(Duration.zero, (sum, s) => sum + s.duration);

DateTime earliestOf(Iterable<ProcessingSegment> segments) => segments
    .map((s) => s.start)
    .reduce((a, b) => a.isBefore(b) ? a : b);

DateTime latestOf(Iterable<ProcessingSegment> segments) =>
    segments.map((s) => s.end).reduce((a, b) => a.isAfter(b) ? a : b);

void expectStatsAligned(
  TabuRunStats? stats,
  TabuObjective objective,
  int recomputedRaw,
  int jobCount,
  String where,
) {
  expect(stats, isNotNull, reason: '$where: TABU sin tabuStats');
  expect(stats!.objective, objective, reason: '$where: objetivo cambiado');
  expect(stats.bestValue, reportedValue(objective, recomputedRaw, jobCount),
      reason: '$where: tabuStats.bestValue no coincide con el valor '
          'recalculado sobre el horario final (evaluación ≠ programación)');
  expect(stats.bestValue <= stats.initialValue, isTrue,
      reason: '$where: el TABU empeoró el punto de partida '
          '(${stats.initialValue} → ${stats.bestValue})');
}

// ═══════════════════════════════════════════════════════════════════════════
// Single Machine
// ═══════════════════════════════════════════════════════════════════════════

/// 7 trabajos con llegadas distintas, fechas de entrega cortas y largas y
/// prioridades 1–3. Unas 11 h de trabajo: ocupa dos jornadas.
List<SingleMachineInput> singleJobs() => [
      SingleMachineInput(1, mins(120), _at(0, 12), 2, _at(0, 8)),
      SingleMachineInput(2, mins(60), _at(0, 10), 1, _at(0, 8)),
      SingleMachineInput(3, mins(180), _at(1, 10), 3, _at(0, 9)),
      SingleMachineInput(4, mins(90), _at(0, 16), 1, _at(0, 13)),
      SingleMachineInput(5, mins(45), _at(1, 9), 2, _at(0, 8)),
      SingleMachineInput(6, mins(150), _at(1, 15), 3, _at(1, 8)),
      SingleMachineInput(7, mins(30), _at(0, 17), 1, _at(0, 15)),
    ];

const List<String> kSingleSeedRules = [
  'SPT', 'LPT', 'EDD', 'FIFO', 'WSPT', 'MS', 'CR', 'ATCS', //
];

SingleMachine runSingle(
  String rule, {
  List<SingleMachineInput>? jobs,
  TabuParams tabu = const TabuParams(),
}) =>
    SingleMachine(1, kStart, kWork, jobs ?? singleJobs(), rule,
        tabuParams: tabu);

int singleRaw(TabuObjective objective, SingleMachine sm,
    List<SingleMachineInput> jobs) {
  final Map<int, SingleMachineInput> byId = {
    for (final j in jobs) j.jobId: j,
  };
  Duration busy = Duration.zero;
  final List<JobResult> results = [];
  for (final out in sm.output) {
    final SingleMachineInput job = byId[out.jobId]!;
    busy += totalOf(out.segments) + totalOf(out.setupSegments);
    results.add(JobResult(
        out.jobId, job.availableDate, out.endDate, job.dueDate, job.priority));
  }
  return rawObjectiveValue(objective, results,
      startDate: kStart, busy: busy, machineCount: 1);
}

void expectFeasibleSingle(
    SingleMachine sm, List<SingleMachineInput> jobs, String where) {
  final Map<int, SingleMachineInput> byId = {
    for (final j in jobs) j.jobId: j,
  };
  expect(sm.output.map((o) => o.jobId).toList()..sort(),
      byId.keys.toList()..sort(),
      reason: '$where: no están todos los trabajos exactamente una vez');

  final List<BusySpan> intervals = [];
  for (final out in sm.output) {
    final SingleMachineInput job = byId[out.jobId]!;
    final List<ProcessingSegment> all = [...out.setupSegments, ...out.segments];
    for (final s in all) {
      intervals.add(BusySpan(s.start, s.end, 'trabajo ${out.jobId}'));
    }
    expect(earliestOf(all).isBefore(job.availableDate), isFalse,
        reason: '$where: el trabajo ${out.jobId} empieza ${earliestOf(all)}, '
            'antes de llegar (${job.availableDate})');
    expect(totalOf(out.segments), job.machineDuration,
        reason: '$where: el trabajo ${out.jobId} no tiene su duración completa');
    expectInWorkingHours(all, '$where, trabajo ${out.jobId}');
  }
  expectNoOverlap(intervals, '$where (máquina 1)');
}

// ═══════════════════════════════════════════════════════════════════════════
// Flow Shop (3 estaciones, una máquina cada una)
// ═══════════════════════════════════════════════════════════════════════════

const List<int> kFlowMachines = [1, 2, 3];

FlowShopInput flowJob(int id, List<int> minutes, DateTime release,
        DateTime due, int priority) =>
    FlowShopInput(
      id,
      1,
      due,
      priority,
      release,
      [const Tuple2(101, 1), const Tuple2(102, 2), const Tuple2(103, 3)],
      {101: mins(minutes[0]), 102: mins(minutes[1]), 103: mins(minutes[2])},
    );

List<FlowShopInput> flowJobs() => [
      flowJob(1, [60, 90, 30], _at(0, 8), _at(0, 14), 2),
      flowJob(2, [120, 30, 60], _at(0, 8), _at(0, 17), 1),
      flowJob(3, [30, 60, 120], _at(0, 10), _at(1, 10), 3),
      flowJob(4, [90, 90, 90], _at(0, 8), _at(1, 12), 1),
      flowJob(5, [45, 30, 60], _at(0, 13), _at(0, 17), 2),
      flowJob(6, [60, 120, 30], _at(1, 8), _at(1, 16), 1),
    ];

const List<String> kFlowSeedRules = [
  'SPT', 'LPT', 'EDD', 'FIFO', 'WSPT', 'LWR', 'MWR', 'CDS', 'MS', 'CR', //
  'ATCS',
];

Map<int, DateTime> freshAvailability(List<int> machineIds) =>
    {for (final id in machineIds) id: kStart};

FlowShop runFlow(
  String rule, {
  List<FlowShopInput>? jobs,
  TabuParams tabu = const TabuParams(),
}) =>
    FlowShop(kStart, kWork, jobs ?? flowJobs(),
        freshAvailability(kFlowMachines), rule,
        tabuParams: tabu);

int flowRaw(
    TabuObjective objective, FlowShop fs, List<FlowShopInput> jobs) {
  final Map<int, FlowShopInput> byId = {for (final j in jobs) j.jobId: j};
  Duration busy = Duration.zero;
  final List<JobResult> results = [];
  for (final out in fs.output) {
    final FlowShopInput job = byId[out.jobId]!;
    for (final segs in out.segmentsByMachine.values) {
      busy += totalOf(segs);
    }
    for (final segs in out.setupSegmentsByMachine.values) {
      busy += totalOf(segs);
    }
    results.add(JobResult(
        out.jobId, job.availableDate, out.endTime, job.dueDate, job.priority));
  }
  return rawObjectiveValue(objective, results,
      startDate: kStart,
      busy: busy,
      machineCount: fs.machinesAvailability.length);
}

void expectFeasibleFlow(FlowShop fs, List<FlowShopInput> jobs, String where) =>
    expectFeasibleFlowOutput(fs.output, jobs, where);

/// Igual que [expectFeasibleFlow], sobre la salida ya armada (la de la
/// corrida directa o la reconstruida del isolate). Con [permutation] false
/// no exige el mismo orden en todas las máquinas.
void expectFeasibleFlowOutput(
    List<FlowShopOutput> output, List<FlowShopInput> jobs, String where,
    {bool permutation = true}) {
  final Map<int, FlowShopInput> byId = {for (final j in jobs) j.jobId: j};
  // Máquinas de la ruta (todas las rutas son iguales en un Flow Shop).
  final List<int> machineIds =
      jobs.first.taskSequence.map((step) => step.value2).toList();
  expect(output.map((o) => o.jobId).toList()..sort(),
      byId.keys.toList()..sort(),
      reason: '$where: no están todos los trabajos exactamente una vez');

  final Map<int, List<BusySpan>> byMachine = {};
  // Orden de los trabajos en cada máquina (por inicio de proceso).
  final Map<int, List<MapEntry<DateTime, int>>> orderByMachine = {};

  for (final out in output) {
    final FlowShopInput job = byId[out.jobId]!;
    DateTime? previousEnd;
    for (final Tuple2<int, int> step in job.taskSequence) {
      final int taskId = step.value1;
      final int machineId = step.value2;
      final List<ProcessingSegment> segs =
          out.segmentsByMachine[machineId] ?? const [];
      final List<ProcessingSegment> setups =
          out.setupSegmentsByMachine[machineId] ?? const [];
      final String label = 'trabajo ${out.jobId} en M$machineId';

      expect(segs, isNotEmpty, reason: '$where: falta $label');
      expect(totalOf(segs), job.taskTimesInMachines[taskId],
          reason: '$where: $label no tiene su duración completa');
      final List<ProcessingSegment> all = [...setups, ...segs];
      expectInWorkingHours(all, '$where, $label');

      expect(earliestOf(all).isBefore(job.availableDate), isFalse,
          reason: '$where: $label empieza antes de que el trabajo llegue');
      if (previousEnd != null) {
        expect(earliestOf(segs).isBefore(previousEnd), isFalse,
            reason: '$where: $label empieza antes de terminar la estación '
                'anterior (ruta)');
      }
      previousEnd = latestOf(segs);

      for (final s in all) {
        (byMachine[machineId] ??= []).add(BusySpan(s.start, s.end, label));
      }
      (orderByMachine[machineId] ??= [])
          .add(MapEntry(earliestOf(segs), out.jobId));
    }
  }

  for (final entry in byMachine.entries) {
    expectNoOverlap(entry.value, '$where (M${entry.key})');
  }

  if (!permutation) return;

  // Flow Shop de permutación: el mismo orden de trabajos en todas las
  // máquinas.
  List<int> orderOn(int machineId) {
    final List<MapEntry<DateTime, int>> list = [
      ...orderByMachine[machineId]!,
    ]..sort((a, b) => a.key.compareTo(b.key));
    return list.map((e) => e.value).toList();
  }

  final List<int> firstOrder = orderOn(machineIds.first);
  for (final int machineId in machineIds.skip(1)) {
    expect(orderOn(machineId), firstOrder,
        reason: '$where: el orden en M$machineId no es el mismo que en '
            'M${machineIds.first} (debe ser una permutación)');
  }
}

/// Payload de flowShopSchedule, el mismo que arma FlowShopAdapter (sin
/// inactividades, alistamientos ni secuencia de usuario).
Map<String, dynamic> flowPayload(
  String rule,
  List<FlowShopInput> jobs,
  Map<int, DateTime> availability, {
  required DateTime start,
  TabuParams tabu = const TabuParams(),
  Map<int, int> continueCapacity = const {},
  Map<int, Duration?> restTime = const {},
}) =>
    {
      'startDate': start.millisecondsSinceEpoch,
      'workingStartHour': kWork.value1.hour,
      'workingStartMinute': kWork.value1.minute,
      'workingEndHour': kWork.value2.hour,
      'workingEndMinute': kWork.value2.minute,
      'rule': rule,
      'inputJobs': [
        for (final job in jobs)
          {
            'jobId': job.jobId,
            'sequenceId': job.sequenceId,
            'dueDate': job.dueDate.millisecondsSinceEpoch,
            'priority': job.priority,
            'availableDate': job.availableDate.millisecondsSinceEpoch,
            'taskSequence': [
              for (final task in job.taskSequence)
                {'taskId': task.value1, 'machineId': task.value2},
            ],
            'taskTimes': job.taskTimesInMachines.map((taskId, duration) =>
                MapEntry(taskId, duration.inMilliseconds)),
            'interruptibleByTask': job.interruptibleByTask,
          },
      ],
      'machinesAvailability': availability.map(
          (machineId, date) => MapEntry(machineId, date.millisecondsSinceEpoch)),
      'machineInactivities': <int, List<Map<String, dynamic>>>{},
      'machineContinueCapacity': continueCapacity,
      'machineRestTime': restTime.map((machineId, duration) =>
          MapEntry(machineId, duration?.inMilliseconds)),
      'stateSetupMatrix': null,
      'jobStates': null,
      'initialMachineState': <int, String>{},
      'geneticParams': null,
      'userSequence': null,
      'tabuParams': {
        'maxIterations': tabu.maxIterations,
        'intraAttempts': tabu.intraAttempts,
        'interJobSamples': tabu.interJobSamples,
        'maxDestinations': tabu.maxDestinations,
        'timeBudgetMs': tabu.timeBudgetMs,
        'seed': tabu.seed,
        'randomStart': tabu.randomStart,
        'objective': tabu.objective.name,
      },
    };

/// Reconstruye la salida de flowShopSchedule igual que FlowShopAdapter.
List<FlowShopOutput> flowOutputFromRaw(Map<String, dynamic> raw) {
  List<ProcessingSegment> segments(dynamic list) {
    final List<ProcessingSegment> result = [];
    for (final dynamic item in list as List) {
      final Map segment = item as Map;
      result.add(ProcessingSegment(
        DateTime.fromMillisecondsSinceEpoch(segment['start'] as int),
        DateTime.fromMillisecondsSinceEpoch(segment['end'] as int),
      ));
    }
    return result;
  }

  final List<FlowShopOutput> output = [];
  for (final dynamic item in raw['output'] as List) {
    final Map out = item as Map;
    final Map<int, Tuple2<int, Range>> scheduling = {};
    (out['machinesScheduling'] as Map).forEach((key, value) {
      final Map entry = value as Map;
      scheduling[int.parse(key as String)] = Tuple2(
        entry['taskId'] as int,
        Range(
          DateTime.fromMillisecondsSinceEpoch(entry['start'] as int),
          DateTime.fromMillisecondsSinceEpoch(entry['end'] as int),
        ),
      );
    });
    output.add(FlowShopOutput(
      out['jobId'] as int,
      DateTime.fromMillisecondsSinceEpoch(out['startDate'] as int),
      DateTime.fromMillisecondsSinceEpoch(out['dueDate'] as int),
      DateTime.fromMillisecondsSinceEpoch(out['endTime'] as int),
      scheduling,
      segmentsByMachine: {
        for (final MapEntry e in (out['segmentsByMachine'] as Map).entries)
          int.parse(e.key as String): segments(e.value),
      },
      setupSegmentsByMachine: {
        for (final MapEntry e
            in (out['setupSegmentsByMachine'] as Map).entries)
          int.parse(e.key as String): segments(e.value),
      },
    ));
  }
  return output;
}

/// La orden 9 del seed de sqllite_database_provider.dart (Flow Shop, "Ciclo
/// Tintura-Enjuague-Prensado"): registrada el 22/10/2024, dos trabajos que
/// llegan a las 6:00 y 6:30 y se entregan el 26/10. Tintura 60 min en M24,
/// Enjuague 30 min en M25 y Prensado 45 min en M26; ninguna tarea se puede
/// interrumpir.
final DateTime kOrder9Start = DateTime(2024, 10, 22);

FlowShopInput order9Job(int id, DateTime release) => FlowShopInput(
      id,
      12,
      DateTime(2024, 10, 26),
      1,
      release,
      [const Tuple2(30, 24), const Tuple2(31, 25), const Tuple2(32, 26)],
      {30: mins(60), 31: mins(30), 32: mins(45)},
      interruptibleByTask: const {30: false, 31: false, 32: false},
    );

List<FlowShopInput> order9Jobs() => [
      order9Job(13, DateTime(2024, 10, 22, 6)),
      order9Job(14, DateTime(2024, 10, 22, 6, 30)),
    ];

/// Lo que arma FlowShopAdapter para la orden 9: las máquinas descansan
/// 60 min cada 8 (M24, M25) o 10 (M26) min de uso (continue_capacity y
/// rest_percentage del seed) y el TABU y el genético van con sus valores por
/// defecto.
Map<String, dynamic> order9Payload(String rule) => flowPayload(
      rule,
      order9Jobs(),
      {24: kOrder9Start, 25: kOrder9Start, 26: kOrder9Start},
      start: kOrder9Start,
      continueCapacity: const {24: 8, 25: 8, 26: 10},
      restTime: {24: mins(60), 25: mins(60), 26: mins(60)},
    );

/// Las 18 reglas que la app ofrece para Flow Shop.
const List<String> kOrder9Rules = [
  'EDD', 'SPT', 'LPT', 'FIFO', 'WSPT', //
  'EDD_ADAPTADO', 'SPT_ADAPTADO', 'LPT_ADAPTADO', 'FIFO_ADAPTADO', //
  'WSPT_ADAPTADO', 'MINSLACK', 'CR', 'ATCS', 'JOHNSON', 'GENETICS', //
  'LWR', 'MWR', 'TABU',
];

// ═══════════════════════════════════════════════════════════════════════════
// Open Shop y Job Shop (3 máquinas, una por estación)
// ═══════════════════════════════════════════════════════════════════════════

const List<int> kShopMachines = [1, 2, 3];

/// Open Shop: cada trabajo pasa por las 3 máquinas en el orden que quiera.
/// taskId = jobId·10 + máquina.
OpenShopInput openJob(int id, List<int> minutes, DateTime release,
        DateTime due, int priority) =>
    OpenShopInput(
      id,
      id,
      1,
      due,
      priority,
      release,
      [
        for (int k = 0; k < 3; k++)
          Tuple2(id * 10 + k + 1, {kShopMachines[k]: mins(minutes[k])}),
      ],
    );

List<OpenShopInput> openJobs() => [
      openJob(1, [60, 45, 30], _at(0, 8), _at(0, 13), 2),
      openJob(2, [30, 90, 60], _at(0, 8), _at(0, 16), 1),
      openJob(3, [90, 30, 45], _at(0, 9), _at(1, 10), 3),
      openJob(4, [45, 60, 90], _at(0, 12), _at(1, 9), 1),
      openJob(5, [30, 30, 30], _at(0, 8), _at(0, 11), 2),
    ];

OpenShop runOpen(String rule, {TabuParams tabu = const TabuParams()}) =>
    OpenShop(kStart, kWork, openJobs(), freshAvailability(kShopMachines), rule,
        tabuParams: tabu);

/// Job Shop: cada trabajo tiene su propia ruta fija (sin dependencies, la
/// ruta es el orden de taskSequence). taskId = jobId·10 + posición.
FlexibleJobInput jobShopJob(int id, List<Tuple2<int, int>> route,
        DateTime release, DateTime due, int priority) =>
    FlexibleJobInput(
      id,
      id,
      1,
      due,
      priority,
      release,
      [
        for (int k = 0; k < route.length; k++)
          Tuple2(id * 10 + k + 1, {route[k].value1: mins(route[k].value2)}),
      ],
    );

/// Rutas (máquina, minutos).
List<FlexibleJobInput> jobShopJobs() => [
      jobShopJob(1, const [Tuple2(1, 60), Tuple2(2, 45), Tuple2(3, 30)],
          _at(0, 8), _at(0, 13), 2),
      jobShopJob(2, const [Tuple2(2, 30), Tuple2(1, 90), Tuple2(3, 60)],
          _at(0, 8), _at(0, 16), 1),
      jobShopJob(3, const [Tuple2(3, 90), Tuple2(2, 30), Tuple2(1, 45)],
          _at(0, 9), _at(1, 10), 3),
      jobShopJob(4, const [Tuple2(1, 45), Tuple2(3, 60), Tuple2(2, 90)],
          _at(0, 12), _at(1, 9), 1),
      jobShopJob(5, const [Tuple2(2, 30), Tuple2(3, 30), Tuple2(1, 30)],
          _at(0, 8), _at(0, 11), 2),
    ];

FlexibleJobShop runJobShop(String rule,
        {TabuParams tabu = const TabuParams()}) =>
    FlexibleJobShop(kStart, kWork, jobShopJobs(),
        freshAvailability(kShopMachines), rule,
        jobStates: {}, tabuParams: tabu);

/// Datos de un trabajo de Open/Job Shop, para revisar y recalcular.
class ShopJob {
  final int jobId;
  final DateTime release;
  final DateTime due;
  final int priority;

  /// taskId → (máquina, duración), en el orden de la ruta.
  final List<MapEntry<int, MapEntry<int, Duration>>> tasks;

  const ShopJob(this.jobId, this.release, this.due, this.priority, this.tasks);
}

List<ShopJob> shopJobsFromOpen(List<OpenShopInput> jobs) => [
      for (final j in jobs)
        ShopJob(j.jobId, j.availableDate, j.dueDate, j.priority, [
          for (final op in j.operations)
            MapEntry(op.value1,
                MapEntry(op.value2.keys.single, op.value2.values.single)),
        ]),
    ];

List<ShopJob> shopJobsFromJobShop(List<FlexibleJobInput> jobs) => [
      for (final j in jobs)
        ShopJob(j.jobId, j.availableDate, j.dueDate, j.priority, [
          for (final op in j.taskSequence)
            MapEntry(op.value1,
                MapEntry(op.value2.keys.single, op.value2.values.single)),
        ]),
    ];

/// Lo común de OpenShopOutput y FlexibleJobOutput.
class ShopOut {
  final int jobId;
  final DateTime endTime;

  /// taskId → máquina asignada.
  final Map<int, int> machineByTask;
  final Map<int, List<ProcessingSegment>> segmentsByTask;
  final Map<int, List<ProcessingSegment>> setupSegmentsByTask;

  const ShopOut(this.jobId, this.endTime, this.machineByTask,
      this.segmentsByTask, this.setupSegmentsByTask);
}

List<ShopOut> shopOutFromOpen(List<OpenShopOutput> output) => [
      for (final o in output)
        ShopOut(
          o.jobId,
          o.endTime,
          o.scheduling.map((taskId, entry) => MapEntry(taskId, entry.value1)),
          o.segmentsByTask,
          o.setupSegmentsByTask,
        ),
    ];

List<ShopOut> shopOutFromJobShop(List<FlexibleJobOutput> output) => [
      for (final o in output)
        ShopOut(
          o.jobId,
          o.endTime,
          o.scheduling.map((taskId, entry) => MapEntry(taskId, entry.value1)),
          o.segmentsByTask,
          o.setupSegmentsByTask,
        ),
    ];

int shopRaw(TabuObjective objective, List<ShopOut> output,
    List<ShopJob> jobs) {
  final Map<int, ShopJob> byId = {for (final j in jobs) j.jobId: j};
  Duration busy = Duration.zero;
  final List<JobResult> results = [];
  for (final out in output) {
    final ShopJob job = byId[out.jobId]!;
    for (final segs in out.segmentsByTask.values) {
      busy += totalOf(segs);
    }
    for (final segs in out.setupSegmentsByTask.values) {
      busy += totalOf(segs);
    }
    results.add(
        JobResult(out.jobId, job.release, out.endTime, job.due, job.priority));
  }
  return rawObjectiveValue(objective, results,
      startDate: kStart, busy: busy, machineCount: kShopMachines.length);
}

/// [fixedRoute]: Job Shop (cada tarea empieza cuando termina la anterior de
/// su ruta). Sin ruta fija (Open Shop): las operaciones de un mismo trabajo
/// no se pueden cruzar en el tiempo.
void expectFeasibleShop(List<ShopOut> output, List<ShopJob> jobs,
    {required bool fixedRoute, required String where}) {
  final Map<int, ShopJob> byId = {for (final j in jobs) j.jobId: j};
  expect(output.map((o) => o.jobId).toList()..sort(),
      byId.keys.toList()..sort(),
      reason: '$where: no están todos los trabajos exactamente una vez');

  final Map<int, List<BusySpan>> byMachine = {};
  for (final out in output) {
    final ShopJob job = byId[out.jobId]!;
    expect(out.machineByTask.keys.toSet(), job.tasks.map((t) => t.key).toSet(),
        reason: '$where: al trabajo ${out.jobId} le faltan operaciones');

    final List<BusySpan> jobIntervals = [];
    DateTime? previousEnd;
    for (final task in job.tasks) {
      final int taskId = task.key;
      final int machineId = task.value.key;
      final Duration duration = task.value.value;
      final String label = 'trabajo ${out.jobId}, tarea $taskId';

      expect(out.machineByTask[taskId], machineId,
          reason: '$where: $label quedó en otra máquina');
      final List<ProcessingSegment> segs =
          out.segmentsByTask[taskId] ?? const [];
      final List<ProcessingSegment> setups =
          out.setupSegmentsByTask[taskId] ?? const [];
      expect(segs, isNotEmpty, reason: '$where: $label sin segmentos');
      expect(totalOf(segs), duration,
          reason: '$where: $label no tiene su duración completa');
      expectInWorkingHours(segs, '$where, $label');
      expect(earliestOf(segs).isBefore(job.release), isFalse,
          reason: '$where: $label empieza antes de que el trabajo llegue');

      if (fixedRoute && previousEnd != null) {
        expect(earliestOf(segs).isBefore(previousEnd), isFalse,
            reason: '$where: $label empieza antes de terminar la tarea '
                'anterior de su ruta');
      }
      previousEnd = latestOf(segs);

      for (final s in segs) {
        jobIntervals.add(BusySpan(s.start, s.end, label));
      }
      for (final s in [...setups, ...segs]) {
        (byMachine[machineId] ??= []).add(BusySpan(s.start, s.end, label));
      }
    }
    if (!fixedRoute) {
      // Un trabajo no puede estar en dos máquinas a la vez.
      expectNoOverlap(jobIntervals, '$where (trabajo ${out.jobId})');
    }
  }
  for (final entry in byMachine.entries) {
    expectNoOverlap(entry.value, '$where (M${entry.key})');
  }
}

/// Firma de un horario para comparar dos corridas: (trabajo, tarea,
/// máquina, inicio, fin) ordenado.
List<String> shopSignature(List<ShopOut> output) {
  final List<String> rows = [];
  for (final out in output) {
    for (final entry in out.segmentsByTask.entries) {
      for (final s in entry.value) {
        rows.add('${out.jobId}|${entry.key}|${out.machineByTask[entry.key]}|'
            '${s.start.toIso8601String()}|${s.end.toIso8601String()}');
      }
    }
  }
  return rows..sort();
}

// ═══════════════════════════════════════════════════════════════════════════
// Instancias difíciles
// ═══════════════════════════════════════════════════════════════════════════

/// Alistamiento en minutos entre familias (de → a), igual en todas las
/// máquinas.
const Map<String, Map<String, int>> kSetupMinutes = {
  'A': {'A': 0, 'B': 20, 'C': 30},
  'B': {'A': 15, 'B': 0, 'C': 25},
  'C': {'A': 30, 'B': 20, 'C': 0},
};

Map<int, Map<String, Map<String, int>>> setupMatrixFor(List<int> ids) =>
    {for (final id in ids) id: kSetupMinutes};

/// Mantenimiento de 12:00 a 13:00, de lunes a viernes.
MachineInactivityEntity lunchOn(int machineId) => MachineInactivityEntity(
      machineId: machineId,
      name: 'Almuerzo',
      weekdays: const {
        Weekday.monday,
        Weekday.tuesday,
        Weekday.wednesday,
        Weekday.thursday,
        Weekday.friday,
      },
      startTime: const Duration(hours: 12),
      duration: const Duration(hours: 1),
    );

/// Ningún segmento se cruza con el mantenimiento de 12:00 a 13:00 (lunes a
/// viernes).
void expectOutsideLunch(List<ProcessingSegment> segments, String where) {
  for (final ProcessingSegment s in segments) {
    if (s.start.weekday > DateTime.friday) continue;
    final DateTime lunchStart =
        DateTime(s.start.year, s.start.month, s.start.day, 12);
    final DateTime lunchEnd = lunchStart.add(const Duration(hours: 1));
    final bool overlaps =
        s.start.isBefore(lunchEnd) && s.end.isAfter(lunchStart);
    expect(overlaps, isFalse,
        reason: '$where: segmento ${s.start} → ${s.end} se cruza con el '
            'mantenimiento de 12:00 a 13:00');
  }
}

/// Resultado del TABU en una instancia difícil, junto con la mejor regla
/// semilla para el mismo objetivo.
class HardRun<R, J> {
  final List<J> jobs;
  final R tabu;
  final int tabuRaw;
  final String bestRule;
  final int bestRuleRaw;

  const HardRun(
      this.jobs, this.tabu, this.tabuRaw, this.bestRule, this.bestRuleRaw);
}

/// Imprime mejor regla vs. TABU por objetivo y devuelve cuántos objetivos
/// mejoró el TABU (estrictamente) sobre la mejor regla.
int printHardSummary(
    String title, Map<TabuObjective, HardRun<dynamic, dynamic>> runs) {
  int improved = 0;
  final StringBuffer table = StringBuffer()
    ..writeln('')
    ..writeln('══ $title: mejor regla semilla vs. TABU ══')
    ..writeln('${'objetivo'.padRight(24)}${'mejor regla'.padRight(20)}'
        '${'TABU'.padLeft(8)}  mejora');
  for (final TabuObjective objective in TabuObjective.values) {
    final HardRun<dynamic, dynamic>? run = runs[objective];
    if (run == null) continue;
    final int n = run.jobs.length;
    final int rule = reportedValue(objective, run.bestRuleRaw, n);
    final int tabu = reportedValue(objective, run.tabuRaw, n);
    final bool better = run.tabuRaw < run.bestRuleRaw;
    if (better) improved++;
    final String gain = run.bestRuleRaw == 0
        ? (better ? 'sí' : '—')
        : '${((run.bestRuleRaw - run.tabuRaw) * 100 / run.bestRuleRaw.abs()).toStringAsFixed(1)} %';
    table.writeln('${objective.label.padRight(24)}'
        '${'${run.bestRule} = $rule'.padRight(20)}'
        '${'$tabu'.padLeft(8)}  $gain');
  }
  table.writeln('Objetivos donde el TABU supera a todas las reglas: '
      '$improved de ${runs.length}');
  // ignore: avoid_print
  print(table.toString());
  return improved;
}

// ── Single Machine: 20 trabajos ────────────────────────────────────────────

/// (id, minutos, entrega, prioridad, llegada, familia). Unas 27 h de proceso
/// más alistamientos y almuerzo: ocupa de lunes a jueves.
final List<(int, int, DateTime, int, DateTime, String)> kHardSingleData = [
  (1, 30, _at(1, 9), 1, _at(0, 13, 30), 'C'),
  (2, 120, _at(1, 10), 1, _at(0, 15, 30), 'C'),
  (3, 30, _at(0, 9, 30), 3, _at(0, 8), 'A'),
  (4, 150, _at(1, 11), 2, _at(0, 13), 'B'),
  (5, 120, _at(0, 13, 30), 1, _at(0, 8, 30), 'C'),
  (6, 75, _at(0, 14, 15), 2, _at(0, 11), 'A'),
  (7, 90, _at(1, 9), 3, _at(0, 13), 'C'),
  (8, 150, _at(0, 16, 30), 3, _at(0, 8), 'B'),
  (9, 75, _at(2, 9), 1, _at(1, 15, 30), 'A'),
  (10, 20, _at(0, 16, 20), 3, _at(0, 14), 'A'),
  (11, 30, _at(2, 11), 3, _at(1, 15, 30), 'C'),
  (12, 75, _at(2, 11), 2, _at(1, 14), 'A'),
  (13, 20, _at(1, 11), 1, _at(0, 15, 30), 'B'),
  (14, 150, _at(2, 9), 2, _at(1, 15), 'B'),
  (15, 150, _at(2, 10), 2, _at(1, 15, 30), 'B'),
  (16, 45, _at(3, 11), 3, _at(2, 15), 'B'),
  (17, 30, _at(2, 9), 1, _at(1, 14), 'A'),
  (18, 150, _at(1, 13, 30), 1, _at(1, 10), 'C'),
  (19, 75, _at(2, 13, 15), 3, _at(2, 9), 'C'),
  (20, 45, _at(2, 11), 1, _at(1, 15, 30), 'B'),
];

List<SingleMachineInput> hardSingleJobs() => [
      for (final d in kHardSingleData)
        SingleMachineInput(d.$1, mins(d.$2), d.$3, d.$4, d.$5, jobState: d.$6),
    ];

SingleMachine runHardSingle(String rule, List<SingleMachineInput> jobs,
        {TabuParams tabu = const TabuParams()}) =>
    SingleMachine(1, kStart, kWork, jobs, rule,
        stateSetupMatrix: setupMatrixFor(const [1]),
        initialMachineState: const {1: 'A'},
        machineInactivities: [lunchOn(1)],
        tabuParams: tabu);

final Map<TabuObjective, HardRun<SingleMachine, SingleMachineInput>>
    _hardSingleRuns = {};

/// Corre el TABU (una sola vez por objetivo) y todas las reglas semilla.
HardRun<SingleMachine, SingleMachineInput> hardSingle(
        TabuObjective objective) =>
    _hardSingleRuns.putIfAbsent(objective, () {
      final List<SingleMachineInput> jobs = hardSingleJobs();
      final SingleMachine sm = runHardSingle('TABU', jobs,
          tabu: tabuFor(objective, maxIterations: 20));
      String bestRule = '';
      int? bestRaw;
      for (final String rule in kSingleSeedRules) {
        final List<SingleMachineInput> ruleJobs = hardSingleJobs();
        final int raw =
            singleRaw(objective, runHardSingle(rule, ruleJobs), ruleJobs);
        if (bestRaw == null || raw < bestRaw) {
          bestRaw = raw;
          bestRule = rule;
        }
      }
      return HardRun(
          jobs, sm, singleRaw(objective, sm, jobs), bestRule, bestRaw!);
    });

// ── Flow Shop: 12 trabajos × 4 máquinas ────────────────────────────────────

const List<int> kHardFlowMachines = [1, 2, 3, 4];

/// (id, minutos en M1–M4, llegada, entrega, prioridad, familia en M1–M4).
final List<(int, List<int>, DateTime, DateTime, int, String)> kHardFlowData = [
  (1, [90, 30, 30, 120], _at(0, 13), _at(1, 14, 30), 3, 'BACA'),
  (2, [60, 15, 15, 60], _at(0, 8), _at(0, 12, 30), 2, 'CBAA'),
  (3, [75, 60, 45, 90], _at(0, 9), _at(1, 12, 30), 2, 'ABBC'),
  (4, [75, 120, 30, 30], _at(0, 13), _at(1, 13, 15), 1, 'BCBB'),
  (5, [75, 30, 90, 90], _at(0, 8), _at(1, 8, 45), 3, 'AACA'),
  (6, [15, 90, 75, 120], _at(0, 8), _at(1, 12), 1, 'BCCA'),
  (7, [30, 90, 75, 30], _at(0, 8), _at(1, 11, 45), 1, 'BBBC'),
  (8, [60, 120, 15, 60], _at(1, 8), _at(2, 9, 15), 1, 'BBBB'),
  (9, [45, 60, 30, 45], _at(1, 10), _at(1, 15), 2, 'AAAA'),
  (10, [15, 60, 90, 45], _at(1, 13), _at(2, 8, 30), 1, 'ABAB'),
  (11, [75, 90, 75, 120], _at(0, 8), _at(1, 10), 2, 'CCCA'),
  (12, [75, 45, 75, 45], _at(0, 8), _at(1, 9), 1, 'BAAC'),
];

List<FlowShopInput> hardFlowJobs() => [
      for (final d in kHardFlowData)
        FlowShopInput(
          d.$1,
          1,
          d.$4,
          d.$5,
          d.$3,
          [
            const Tuple2(201, 1),
            const Tuple2(202, 2),
            const Tuple2(203, 3),
            const Tuple2(204, 4),
          ],
          {
            201: mins(d.$2[0]),
            202: mins(d.$2[1]),
            203: mins(d.$2[2]),
            204: mins(d.$2[3]),
          },
        ),
    ];

/// jobId → máquina → familia, como lo arma buildJobMachineStates.
Map<int, Map<int, String>> hardFlowJobStates() => {
      for (final d in kHardFlowData)
        d.$1: {
          for (int k = 0; k < 4; k++) kHardFlowMachines[k]: d.$6[k],
        },
    };

FlowShop runHardFlow(String rule, List<FlowShopInput> jobs,
        {TabuParams tabu = const TabuParams()}) =>
    FlowShop(kStart, kWork, jobs, freshAvailability(kHardFlowMachines), rule,
        stateSetupMatrix: setupMatrixFor(kHardFlowMachines),
        jobStates: hardFlowJobStates(),
        initialMachineState: const {1: 'A', 2: 'A', 3: 'B', 4: 'C'},
        machineInactivities: {
          2: [lunchOn(2)],
        },
        tabuParams: tabu);

final Map<TabuObjective, HardRun<FlowShop, FlowShopInput>> _hardFlowRuns =
    {};

/// Corre el TABU (una sola vez por objetivo) y todas las reglas semilla.
HardRun<FlowShop, FlowShopInput> hardFlow(TabuObjective objective) =>
    _hardFlowRuns.putIfAbsent(objective, () {
      final List<FlowShopInput> jobs = hardFlowJobs();
      final FlowShop fs = runHardFlow('TABU', jobs,
          tabu: tabuFor(objective, maxIterations: 20));
      String bestRule = '';
      int? bestRaw;
      for (final String rule in kFlowSeedRules) {
        final List<FlowShopInput> ruleJobs = hardFlowJobs();
        final int raw =
            flowRaw(objective, runHardFlow(rule, ruleJobs), ruleJobs);
        if (bestRaw == null || raw < bestRaw) {
          bestRaw = raw;
          bestRule = rule;
        }
      }
      return HardRun(jobs, fs, flowRaw(objective, fs, jobs), bestRule, bestRaw!);
    });

// ═══════════════════════════════════════════════════════════════════════════
// Pruebas
// ═══════════════════════════════════════════════════════════════════════════

void main() {
  // ── Single Machine ────────────────────────────────────────────────────────
  group('Single Machine', () {
    test('las reglas estáticas no programan un trabajo antes de que llegue '
        '(corrección de _runSequence)', () {
      // A llega 8:00 y dura 2 h; B llega 14:00 y dura 1 h. Con LPT y FIFO, A
      // va primero y termina a las 10:00. Antes B quedaba de 10:00 a 11:00,
      // 3 h antes de existir (F_B = −3 h); ahora debe ir de 14:00 a 15:00.
      for (final String rule in ['LPT', 'FIFO', 'TABU']) {
        final List<SingleMachineInput> jobs = [
          SingleMachineInput(1, mins(120), _at(0, 12), 1, _at(0, 8)),
          SingleMachineInput(2, mins(60), _at(0, 16), 1, _at(0, 14)),
        ];
        final SingleMachine sm = runSingle(rule,
            jobs: jobs, tabu: tabuFor(TabuObjective.totalFlow));
        final SingleMachineOutput b =
            sm.output.firstWhere((o) => o.jobId == 2);
        expect(b.startDate, _at(0, 14),
            reason: '$rule: B debe empezar al llegar (14:00)');
        expect(b.endDate, _at(0, 15), reason: '$rule: B debe terminar 15:00');
        expectFeasibleSingle(sm, jobs, 'Single $rule (A/B)');
      }
    });

    test('todas las reglas semilla dan horarios factibles', () {
      for (final String rule in kSingleSeedRules) {
        final List<SingleMachineInput> jobs = singleJobs();
        expectFeasibleSingle(
            runSingle(rule, jobs: jobs), jobs, 'Single $rule');
      }
    });

    for (final TabuObjective objective in TabuObjective.values) {
      test('TABU · ${objective.name}: factible, alineado y no peor que '
          'ninguna regla semilla', () {
        final List<SingleMachineInput> jobs = singleJobs();
        final SingleMachine sm =
            runSingle('TABU', jobs: jobs, tabu: tabuFor(objective));
        final String where = 'Single TABU ${objective.name}';

        expectFeasibleSingle(sm, jobs, where);
        final int tabuRaw = singleRaw(objective, sm, jobs);
        expectStatsAligned(sm.tabuStats, objective, tabuRaw, jobs.length, where);

        for (final String rule in kSingleSeedRules) {
          final List<SingleMachineInput> ruleJobs = singleJobs();
          final int ruleRaw =
              singleRaw(objective, runSingle(rule, jobs: ruleJobs), ruleJobs);
          expect(tabuRaw <= ruleRaw, isTrue,
              reason: '$where: el TABU ($tabuRaw) quedó peor que $rule '
                  '($ruleRaw); la red de seguridad debía evitarlo');
        }
      });
    }

    test('TABU con arranque aleatorio: factible y mejora su punto de '
        'partida', () {
      for (final TabuObjective objective in [
        TabuObjective.totalFlow,
        TabuObjective.totalTardiness,
        TabuObjective.makespan,
      ]) {
        final List<SingleMachineInput> jobs = singleJobs();
        final SingleMachine sm = runSingle('TABU',
            jobs: jobs, tabu: tabuFor(objective, randomStart: true));
        final String where = 'Single TABU aleatorio ${objective.name}';
        expectFeasibleSingle(sm, jobs, where);
        expectStatsAligned(sm.tabuStats, objective,
            singleRaw(objective, sm, jobs), jobs.length, where);
      }
    });

    test('TABU es determinista: misma semilla, mismo horario', () {
      String signature(SingleMachine sm) => sm.output
          .map((o) => '${o.jobId}|${o.startDate}|${o.endDate}')
          .join(';');
      final TabuParams params = tabuFor(TabuObjective.totalWeightedTardiness);
      final SingleMachine a = runSingle('TABU', tabu: params);
      final SingleMachine b = runSingle('TABU', tabu: params);
      expect(a.tabuStats!.stoppedByTime, isFalse,
          reason: 'la corrida debe terminar por iteraciones, no por tiempo');
      expect(signature(a), signature(b));
      expect(a.tabuStats!.bestValue, b.tabuStats!.bestValue);
    });

    test('TABU con 0 y con 1 trabajo no falla', () {
      final SingleMachine empty = runSingle('TABU',
          jobs: [], tabu: tabuFor(TabuObjective.totalFlow));
      expect(empty.output, isEmpty);
      expect(empty.tabuStats, isNull);

      final List<SingleMachineInput> one = [
        SingleMachineInput(1, mins(90), _at(0, 12), 1, _at(0, 9)),
      ];
      final SingleMachine single = runSingle('TABU',
          jobs: one, tabu: tabuFor(TabuObjective.totalFlow));
      expectFeasibleSingle(single, one, 'Single TABU 1 trabajo');
      expect(single.tabuStats!.iterations, 0);
      expect(single.tabuStats!.bestValue, single.tabuStats!.initialValue);
    });
  });

  // ── Flow Shop ─────────────────────────────────────────────────────────────
  group('Flow Shop', () {
    for (final TabuObjective objective in TabuObjective.values) {
      test('TABU · ${objective.name}: factible, permutación, alineado y no '
          'peor que ninguna regla semilla', () {
        final List<FlowShopInput> jobs = flowJobs();
        final FlowShop fs = runFlow('TABU', jobs: jobs, tabu: tabuFor(objective));
        final String where = 'Flow TABU ${objective.name}';

        expectFeasibleFlow(fs, jobs, where);
        final int tabuRaw = flowRaw(objective, fs, jobs);
        expectStatsAligned(fs.tabuStats, objective, tabuRaw, jobs.length, where);

        for (final String rule in kFlowSeedRules) {
          final List<FlowShopInput> ruleJobs = flowJobs();
          final int ruleRaw =
              flowRaw(objective, runFlow(rule, jobs: ruleJobs), ruleJobs);
          expect(tabuRaw <= ruleRaw, isTrue,
              reason: '$where: el TABU ($tabuRaw) quedó peor que $rule '
                  '($ruleRaw); la red de seguridad debía evitarlo');
        }
      });
    }

    test('TABU con arranque aleatorio: factible y mejora su punto de '
        'partida', () {
      for (final TabuObjective objective in [
        TabuObjective.makespan,
        TabuObjective.totalWeightedTardiness,
      ]) {
        final List<FlowShopInput> jobs = flowJobs();
        final FlowShop fs = runFlow('TABU',
            jobs: jobs, tabu: tabuFor(objective, randomStart: true));
        final String where = 'Flow TABU aleatorio ${objective.name}';
        expectFeasibleFlow(fs, jobs, where);
        expectStatsAligned(fs.tabuStats, objective,
            flowRaw(objective, fs, jobs), jobs.length, where);
      }
    });

    test('TABU es determinista: misma semilla, mismo horario', () {
      String signature(FlowShop fs) => fs.output
          .map((o) => '${o.jobId}|${o.startDate}|${o.endTime}')
          .join(';');
      final TabuParams params = tabuFor(TabuObjective.totalTardiness);
      final FlowShop a = runFlow('TABU', tabu: params);
      final FlowShop b = runFlow('TABU', tabu: params);
      expect(a.tabuStats!.stoppedByTime, isFalse);
      expect(signature(a), signature(b));
    });

    test('TABU con 0 y con 1 trabajo no falla', () {
      final FlowShop empty = runFlow('TABU',
          jobs: [], tabu: tabuFor(TabuObjective.totalFlow));
      expect(empty.output, isEmpty);
      expect(empty.tabuStats, isNull);

      final List<FlowShopInput> one = [
        flowJob(1, [30, 45, 60], _at(0, 9), _at(0, 15), 1),
      ];
      final FlowShop single = runFlow('TABU',
          jobs: one, tabu: tabuFor(TabuObjective.makespan));
      expectFeasibleFlow(single, one, 'Flow TABU 1 trabajo');
      expect(single.tabuStats!.iterations, 0);
    });

    test('por el isolate (flowShopSchedule, lo que FlowShopAdapter corre con '
        'compute) da el mismo horario que la corrida directa', () {
      final TabuParams params = tabuFor(TabuObjective.totalTardiness);
      final List<FlowShopInput> jobs = flowJobs();

      // Se llama a la función directo, sin compute, para poder comparar.
      final Map<String, dynamic> raw = flowShopSchedule(flowPayload(
          'TABU', jobs, freshAvailability(kFlowMachines),
          start: kStart, tabu: params));
      final FlowShop direct = runFlow('TABU', tabu: params);

      // (trabajo, máquina, inicio, fin) de cada segmento, ordenado.
      List<String> signature(List<FlowShopOutput> output) => [
            for (final o in output)
              for (final e in o.segmentsByMachine.entries)
                for (final s in e.value)
                  '${o.jobId}|M${e.key}|${s.start.millisecondsSinceEpoch}|'
                      '${s.end.millisecondsSinceEpoch}',
          ]..sort();
      final List<FlowShopOutput> viaIsolate = flowOutputFromRaw(raw);
      expect(signature(viaIsolate), signature(direct.output));
      expectFeasibleFlowOutput(viaIsolate, jobs, 'Flow por el isolate');

      final Map rawStats = raw['tabuStats'] as Map;
      expect(rawStats['objective'], direct.tabuStats!.objective.name);
      expect(rawStats['initialValue'], direct.tabuStats!.initialValue);
      expect(rawStats['bestValue'], direct.tabuStats!.bestValue);
      expect(rawStats['iterations'], direct.tabuStats!.iterations);
    });
  });

  // ── Orden 9 del seed, por compute como en la app ─────────────────────────
  // Antes de cada regla se imprime cuál va a correr: si una se queda pegada
  // o tumba el proceso, la última línea del log dice cuál fue.
  group('Flow Shop · orden 9 del seed (2 trabajos, descanso cada 8 min)', () {
    for (final String rule in kOrder9Rules) {
      test('$rule termina y da un horario factible', () async {
        // ignore: avoid_print
        print('[orden 9] corriendo $rule…');
        final Stopwatch watch = Stopwatch()..start();
        final Map<String, dynamic> raw =
            await compute(flowShopSchedule, order9Payload(rule));
        // ignore: avoid_print
        print('[orden 9] $rule: ${watch.elapsedMilliseconds} ms');
        expectFeasibleFlowOutput(
            flowOutputFromRaw(raw), order9Jobs(), 'Orden 9 · $rule',
            permutation: false);
      }, timeout: const Timeout(Duration(minutes: 1)));
    }
  });

  // ── Open Shop (solo rama intra) ───────────────────────────────────────────
  group('Open Shop (rama intra)', () {
    for (final TabuObjective objective in TabuObjective.values) {
      test('TABU · ${objective.name}: factible y alineado', () {
        final OpenShop os = runOpen('TABU', tabu: tabuFor(objective));
        final List<ShopJob> jobs = shopJobsFromOpen(openJobs());
        final List<ShopOut> out = shopOutFromOpen(os.output);
        final String where = 'Open Shop TABU ${objective.name}';

        expectFeasibleShop(out, jobs, fixedRoute: false, where: where);
        expectStatsAligned(os.tabuStats, objective,
            shopRaw(objective, out, jobs), jobs.length, where);
        // Termina por iteraciones, no por tiempo (el presupuesto es amplio).
        expect(os.tabuStats!.iterations, os.tabuStats!.maxIterations,
            reason: '$where: no completó sus iteraciones');
      });
    }

    test('TABU es determinista: misma semilla, mismo horario', () {
      final TabuParams params = tabuFor(TabuObjective.makespan);
      final OpenShop a = runOpen('TABU', tabu: params);
      final OpenShop b = runOpen('TABU', tabu: params);
      expect(shopSignature(shopOutFromOpen(a.output)),
          shopSignature(shopOutFromOpen(b.output)));
    });
  });

  // ── Job Shop (solo rama intra) ────────────────────────────────────────────
  group('Job Shop (rama intra)', () {
    for (final TabuObjective objective in TabuObjective.values) {
      test('TABU · ${objective.name}: factible, respeta rutas y alineado', () {
        final FlexibleJobShop js = runJobShop('TABU', tabu: tabuFor(objective));
        final List<ShopJob> jobs = shopJobsFromJobShop(jobShopJobs());
        final List<ShopOut> out = shopOutFromJobShop(js.output);
        final String where = 'Job Shop TABU ${objective.name}';

        expectFeasibleShop(out, jobs, fixedRoute: true, where: where);
        expectStatsAligned(js.tabuStats, objective,
            shopRaw(objective, out, jobs), jobs.length, where);
        expect(js.tabuStats!.iterations, js.tabuStats!.maxIterations,
            reason: '$where: no completó sus iteraciones');
      });
    }

    test('por el isolate (flexibleJobShopSchedule, lo que JobShopAdapter '
        'corre con compute) da el mismo horario que la corrida directa', () {
      final TabuParams params = tabuFor(TabuObjective.totalTardiness);
      final List<FlexibleJobInput> jobs = jobShopJobs();

      // Mismo payload que arma job_shop_adapter.dart, en este caso sin
      // inactividades, descansos ni alistamientos. Se llama a la función
      // directo, sin compute, para poder comparar en la prueba.
      final Map<String, dynamic> payload = {
        'startDate': kStart.millisecondsSinceEpoch,
        'workingStartHour': kWork.value1.hour,
        'workingStartMinute': kWork.value1.minute,
        'workingEndHour': kWork.value2.hour,
        'workingEndMinute': kWork.value2.minute,
        'rule': 'TABU',
        'inputJobs': [
          for (final job in jobs)
            {
              'jobId': job.jobId,
              'dbJobId': job.dbJobId,
              'sequenceId': job.sequenceId,
              'dueDate': job.dueDate.millisecondsSinceEpoch,
              'priority': job.priority,
              'availableDate': job.availableDate.millisecondsSinceEpoch,
              'taskSequence': [
                for (final task in job.taskSequence)
                  {
                    'taskId': task.value1,
                    'machineDurations': task.value2.map((machineId, duration) =>
                        MapEntry(machineId, duration.inMilliseconds)),
                    'interruptible': job.isTaskInterruptible(task.value1),
                  },
              ],
              'dependencies': <Map<String, dynamic>>[],
            },
        ],
        'machinesAvailability': {
          for (final id in kShopMachines) id: kStart.millisecondsSinceEpoch,
        },
        'machineInactivities': <int, List<Map<String, dynamic>>>{},
        'machineContinueCapacity': <int, int>{},
        'machineRestTime': <int, int?>{},
        'stateSetupMatrix': null,
        'jobStates': <int, Map<int, String>>{},
        'initialMachineState': <int, String>{},
        'geneticParams': null,
        'userSequence': null,
        'machineSequences': null,
        'tabuParams': {
          'maxIterations': params.maxIterations,
          'intraAttempts': params.intraAttempts,
          'interJobSamples': params.interJobSamples,
          'maxDestinations': params.maxDestinations,
          'timeBudgetMs': params.timeBudgetMs,
          'seed': params.seed,
          'randomStart': params.randomStart,
          'objective': params.objective.name,
        },
      };
      final Map<String, dynamic> raw = flexibleJobShopSchedule(payload);

      final FlexibleJobShop direct = runJobShop('TABU', tabu: params);

      // (trabajo, tarea, máquina, inicio, fin) de cada tarea, ordenado.
      final List<String> viaIsolate = [];
      for (final dynamic item in raw['output'] as List) {
        final Map out = item as Map;
        (out['scheduling'] as Map).forEach((key, value) {
          final Map entry = value as Map;
          viaIsolate.add('${out['jobId']}|$key|${entry['machineId']}|'
              '${entry['start']}|${entry['end']}');
        });
      }
      viaIsolate.sort();
      final List<String> viaDirect = [
        for (final o in direct.output)
          for (final e in o.scheduling.entries)
            '${o.jobId}|${e.key}|${e.value.value1}|'
                '${e.value.value2.startDate.millisecondsSinceEpoch}|'
                '${e.value.value2.endDate.millisecondsSinceEpoch}',
      ]..sort();
      expect(viaIsolate, viaDirect);

      final Map rawStats = raw['tabuStats'] as Map;
      expect(rawStats['objective'], direct.tabuStats!.objective.name);
      expect(rawStats['initialValue'], direct.tabuStats!.initialValue);
      expect(rawStats['bestValue'], direct.tabuStats!.bestValue);
      expect(rawStats['iterations'], direct.tabuStats!.iterations);
    });

    test('TABU es determinista: misma semilla, mismo horario', () {
      final TabuParams params = tabuFor(TabuObjective.totalTardiness);
      final FlexibleJobShop a = runJobShop('TABU', tabu: params);
      final FlexibleJobShop b = runJobShop('TABU', tabu: params);
      expect(shopSignature(shopOutFromJobShop(a.output)),
          shopSignature(shopOutFromJobShop(b.output)));
      expect(a.tabuStats!.bestValue, b.tabuStats!.bestValue);
    });
  });

  // ── Instancias difíciles ──────────────────────────────────────────────────
  const Timeout hardTimeout = Timeout(Duration(minutes: 3));

  group('Single Machine · instancia difícil (20 trabajos)', () {
    for (final TabuObjective objective in TabuObjective.values) {
      test('TABU · ${objective.name}: factible (alistamientos y almuerzo), '
          'alineado y no peor que ninguna regla', () {
        final HardRun<SingleMachine, SingleMachineInput> run =
            hardSingle(objective);
        final String where = 'Single difícil ${objective.name}';

        expectFeasibleSingle(run.tabu, run.jobs, where);
        for (final out in run.tabu.output) {
          expectOutsideLunch([...out.setupSegments, ...out.segments],
              '$where, trabajo ${out.jobId}');
        }
        expectStatsAligned(
            run.tabu.tabuStats, objective, run.tabuRaw, run.jobs.length, where);
        expect(run.tabuRaw <= run.bestRuleRaw, isTrue,
            reason: '$where: el TABU (${run.tabuRaw}) quedó peor que '
                '${run.bestRule} (${run.bestRuleRaw})');
      }, timeout: hardTimeout);
    }

    test('el TABU supera a la mejor regla en al menos un objetivo', () {
      for (final TabuObjective objective in TabuObjective.values) {
        hardSingle(objective);
      }
      final int improved =
          printHardSummary('Single Machine, 20 trabajos', _hardSingleRuns);
      expect(improved, greaterThan(0),
          reason: 'En 20 trabajos con llegadas, entregas apretadas y '
              'alistamientos, el TABU no mejoró a la mejor regla en ningún '
              'objetivo: revisar la búsqueda.');
    }, timeout: const Timeout(Duration(minutes: 6)));
  });

  group('Flow Shop · instancia difícil (12 trabajos × 4 máquinas)', () {
    for (final TabuObjective objective in TabuObjective.values) {
      test('TABU · ${objective.name}: factible (alistamientos y almuerzo en '
          'M2), permutación, alineado y no peor que ninguna regla', () {
        final HardRun<FlowShop, FlowShopInput> run = hardFlow(objective);
        final String where = 'Flow difícil ${objective.name}';

        expectFeasibleFlow(run.tabu, run.jobs, where);
        for (final out in run.tabu.output) {
          expectOutsideLunch([
            ...out.setupSegmentsByMachine[2] ?? const <ProcessingSegment>[],
            ...out.segmentsByMachine[2] ?? const <ProcessingSegment>[],
          ], '$where, trabajo ${out.jobId} en M2');
        }
        expectStatsAligned(
            run.tabu.tabuStats, objective, run.tabuRaw, run.jobs.length, where);
        expect(run.tabuRaw <= run.bestRuleRaw, isTrue,
            reason: '$where: el TABU (${run.tabuRaw}) quedó peor que '
                '${run.bestRule} (${run.bestRuleRaw})');
      }, timeout: hardTimeout);
    }

    test('el TABU supera a la mejor regla en al menos un objetivo', () {
      for (final TabuObjective objective in TabuObjective.values) {
        hardFlow(objective);
      }
      final int improved =
          printHardSummary('Flow Shop, 12 trabajos × 4 máquinas', _hardFlowRuns);
      expect(improved, greaterThan(0),
          reason: 'En 12 × 4 con llegadas, entregas apretadas y '
              'alistamientos, el TABU no mejoró a la mejor regla en ningún '
              'objetivo: revisar la búsqueda.');
    }, timeout: const Timeout(Duration(minutes: 6)));

    test('los checkpoints dan exactamente lo mismo que decodificar desde cero',
        () {
      // Con verifyCheckpoints, cada vecino evaluado desde un checkpoint se
      // vuelve a decodificar completo (reset + _scheduleInOrder) y el TABU
      // lanza StateError si los costos no coinciden. También revisa el
      // movimiento aplicado y el commit final.
      FlowShop.verifyCheckpoints = true;
      addTearDown(() => FlowShop.verifyCheckpoints = false);
      for (final TabuObjective objective in [
        TabuObjective.totalFlow,
        TabuObjective.makespan,
        TabuObjective.totalWeightedTardiness,
        TabuObjective.maxLateness,
        TabuObjective.idle,
      ]) {
        final List<FlowShopInput> jobs = hardFlowJobs();
        final FlowShop fs = runHardFlow('TABU', jobs,
            tabu: tabuFor(objective, maxIterations: 8));
        expect(fs.tabuStats, isNotNull, reason: objective.name);
        expectFeasibleFlow(fs, jobs, 'Flow checkpoints ${objective.name}');
      }
    }, timeout: const Timeout(Duration(minutes: 6)));
  });

  // ── Diálogo de parámetros ─────────────────────────────────────────────────
  group('Diálogo del TABU', () {
    const List<String> tabuEnvironments = [
      'SINGLE MACHINE',
      'PARALLEL MACHINES',
      'FLOW SHOP',
      'FLEXIBLE FLOW SHOP',
      'JOB SHOP',
      'FLEXIBLE JOB SHOP',
      'OPEN SHOP',
      'FLEXIBLE OPEN SHOP',
    ];

    test('insert/swap solo en Single, Flow y Flexible Flow Shop', () {
      for (final env in ['SINGLE MACHINE', 'FLOW SHOP', 'FLEXIBLE FLOW SHOP']) {
        expect(tabuUsesInsertSwap(env), isTrue, reason: env);
      }
      for (final env in [
        'PARALLEL MACHINES',
        'JOB SHOP',
        'FLEXIBLE JOB SHOP',
        'OPEN SHOP',
        'FLEXIBLE OPEN SHOP',
      ]) {
        expect(tabuUsesInsertSwap(env), isFalse, reason: env);
      }
      // No distingue mayúsculas y aguanta null.
      expect(tabuUsesInsertSwap('Flow Shop'), isTrue);
      expect(tabuUsesInsertSwap(null), isFalse);
    });

    test('solo intra en Open Shop y Job Shop normales', () {
      expect(tabuIntraOnly('OPEN SHOP'), isTrue);
      expect(tabuIntraOnly('JOB SHOP'), isTrue);
      expect(tabuIntraOnly('job shop'), isTrue);
      expect(tabuIntraOnly('FLEXIBLE OPEN SHOP'), isFalse);
      expect(tabuIntraOnly('FLEXIBLE JOB SHOP'), isFalse);
      expect(tabuIntraOnly('SINGLE MACHINE'), isFalse);
      expect(tabuIntraOnly(null), isFalse);
    });

    test('arranque aleatorio y todos los objetivos en cada ambiente con '
        'TABU', () {
      for (final env in tabuEnvironments) {
        expect(tabuUsesRandomStart(env), isTrue, reason: env);
        expect(tabuObjectivesFor(env), TabuObjective.values, reason: env);
      }
      expect(tabuUsesRandomStart('OTRO'), isFalse);
      expect(tabuObjectivesFor('OTRO'), TabuObjective.classic);
    });
  });
}
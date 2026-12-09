
//
// Semillas del TABU en RECURRENTE y FLEXIBLE RECURRENTE.
//
// Recurrente usa el TABU de flexible_job_shop.dart, con las semillas de
// _seedPlanFor de ese archivo (las mismas de Job Shop y Flexible Job Shop).
// Esas semillas se eligieron para rutas en cadena; esta prueba revisa si
// también sirven con rutas en grafo (ensamble, bifurcación, rombo y tarea
// suelta). Corre las 10 reglas que el TABU puede usar en 8 instancias
// (4 de ellas flexibles) y:
//   1. Muestra, para cada objetivo, el puesto promedio de cada regla
//      (las del plan van marcadas con *). Informativa.
//   2. Comprueba que el plan tenga al menos una regla que compita con la
//      mejor (mejor puesto del plan ≤ mejor puesto general + 1). Si falla,
//      el mensaje dice qué regla agregar.
//   3. Muestra cuántas veces el TABU queda por encima de su mejor regla
//      semilla. No falla, por la misma razón que en Open Shop.
//
// Si cambias _seedPlanFor en flexible_job_shop.dart, cambia también
// [seedPlan].
//
// Correr:  flutter test test/recurrente_seed_benchmark_test.dart

import 'dart:math';

import 'package:dartz/dartz.dart' as dartz;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:production_planning/entities/tabu_objective.dart';
import 'package:production_planning/entities/tabu_params.dart';
import 'package:production_planning/entities/task_dependency_entity.dart';
import 'package:production_planning/services/algorithms/flexible_job_shop.dart';

import 'seed_benchmark_helpers.dart';

final DateTime start = DateTime(2026, 12, 7, 6, 0); // lunes 6:00
final dartz.Tuple2<TimeOfDay, TimeOfDay> shift = dartz.Tuple2(
  const TimeOfDay(hour: 6, minute: 0),
  const TimeOfDay(hour: 22, minute: 0),
);

/// Reglas que el TABU de flexible_job_shop.dart puede usar como semilla.
const List<String> candidateRules = [
  'SPT', 'LPT', 'EDD', 'FIFO', 'WSPT', 'MS', 'CR', 'ATCS', 'MWR', 'LWR',
];

/// Copia de _seedPlanFor en flexible_job_shop.dart.
Set<String> seedPlan(TabuObjective objective) => switch (objective) {
      TabuObjective.totalFlow => {'SPT', 'LWR', 'ATCS'},
      TabuObjective.makespan || TabuObjective.idle => {'MWR', 'ATCS', 'FIFO'},
      TabuObjective.totalTardiness ||
      TabuObjective.averageTardiness => {'ATCS', 'EDD', 'SPT'},
      TabuObjective.totalWeightedTardiness => {'WSPT', 'ATCS', 'EDD'},
      TabuObjective.tardyJobs => {'LWR', 'EDD', 'SPT', 'ATCS'},
      TabuObjective.maxLateness => {'MS', 'ATCS', 'FIFO'},
      TabuObjective.totalEarliness => {'CR', 'WSPT', 'MWR'},
    };

bool hasSecondMachine(InstanceSpec spec, int station) =>
    spec.flexible && station <= 2;

/// Forma del grafo de cada job (se reparte por jobId, así toda instancia
/// tiene las cuatro formas):
///   0 cadena:       t1 → t2 → t3 (→ t4)
///   1 ensamble:     t1 → t3, t2 → t3 (→ t4)
///   2 bifurcación:  t1 → t2, t1 → t3 (y en rombo t2 → t4, t3 → t4)
///   3 tarea suelta: t1 → t2 (→ t3), la última sin flechas
List<(int, int)> arrows(int shape, int tasks) => switch (shape) {
      0 => [for (int i = 1; i < tasks; i++) (i - 1, i)],
      1 => [(0, 2), (1, 2), for (int i = 3; i < tasks; i++) (i - 1, i)],
      2 => [(0, 1), (0, 2), if (tasks >= 4) ...[(1, 3), (2, 3)]],
      _ => [for (int i = 1; i < tasks - 1; i++) (i - 1, i)],
    };

List<FlexibleJobInput> buildJobs(InstanceSpec spec) {
  final rnd = Random(spec.seed);
  return [
    for (int j = 1; j <= spec.jobs; j++)
      () {
        // Cada tarea va a una estación distinta (sin reentrada: eso es Job
        // Shop, no Recurrente).
        final stations = [for (int k = 1; k <= spec.stations; k++) k]
          ..shuffle(rnd);
        final List<dartz.Tuple2<int, Map<int, Duration>>> tasks = [];
        int total = 0;
        for (int t = 0; t < spec.stations; t++) {
          final int k = stations[t];
          final int p = 10 + rnd.nextInt(81); // 10 a 90 min
          total += p;
          tasks.add(dartz.Tuple2(j * 10 + t + 1, {
            k: Duration(minutes: p),
            if (hasSecondMachine(spec, k))
              10 + k: Duration(minutes: (p * 1.3).round()),
          }));
        }
        final int release = rnd.nextBool() ? 0 : rnd.nextInt(121);
        final int due = release + (total * (1.2 + rnd.nextDouble() * 1.8)).round();
        return FlexibleJobInput(
          j, // jobId
          j, // dbJobId
          j, // sequenceId
          start.add(Duration(minutes: due)),
          1 + rnd.nextInt(3), // prioridad 1 a 3
          start.add(Duration(minutes: release)),
          tasks,
          dependencies: [
            for (final (from, to) in arrows(j % 4, spec.stations))
              TaskDependencyEntity(
                predecessor_id: j * 10 + from + 1,
                successor_id: j * 10 + to + 1,
                sequenceId: j,
              ),
          ],
        );
      }(),
  ];
}

Map<int, DateTime> machines(InstanceSpec spec) => {
      for (int k = 1; k <= spec.stations; k++) ...{
        k: start,
        if (hasSecondMachine(spec, k)) 10 + k: start,
      },
    };

FlexibleJobShop run(InstanceSpec spec, String rule, {TabuParams? params}) =>
    FlexibleJobShop(start, shift, buildJobs(spec), machines(spec), rule,
        tabuParams: params ?? const TabuParams());

RunResult resultOf(FlexibleJobShop fjs, InstanceSpec spec) {
  final byId = {for (final j in buildJobs(spec)) j.jobId: j};
  Duration busy = Duration.zero;
  for (final out in fjs.output) {
    for (final segs in out.segmentsByTask.values) {
      for (final s in segs) {
        busy += s.duration;
      }
    }
    for (final segs in out.setupSegmentsByTask.values) {
      for (final s in segs) {
        busy += s.duration;
      }
    }
  }
  return RunResult(
    start,
    [
      for (final out in fjs.output)
        JobResult(out.jobId, byId[out.jobId]!.availableDate, out.dueDate,
            out.endTime, byId[out.jobId]!.priority),
    ],
    busy.inMinutes,
    machines(spec).length,
  );
}

TabuParams paramsFor(TabuObjective objective) => TabuParams(
      maxIterations: 30,
      intraAttempts: 20,
      interJobSamples: 6,
      maxDestinations: 2,
      timeBudgetMs: 120000,
      objective: objective,
    );

void main() {
  final specs = standardInstances(withFlexible: true);
  final bench = SeedBenchmark('RECURRENTE', candidateRules, specs.length);

  setUpAll(() {
    for (int i = 0; i < specs.length; i++) {
      for (final rule in candidateRules) {
        final fjs = run(specs[i], rule);
        expect(fjs.output.length, specs[i].jobs,
            reason: '${specs[i]}: $rule no programó todos los jobs');
        bench.add(rule, i, resultOf(fjs, specs[i]));
      }
    }
  });

  test('RECURRENTE: tabla de reglas por función objetivo (informativa)', () {
    for (final o in TabuObjective.values) {
      // ignore: avoid_print
      print(bench.table(o, seedPlan(o)));
    }
  });

  for (final o in TabuObjective.values) {
    test('RECURRENTE · el plan de semillas compite con la mejor regla · ${o.name}',
        () {
      final String? problem = bench.planGap(o, seedPlan(o));
      expect(problem, isNull, reason: problem);
    });
  }

  test('RECURRENTE · TABU frente a su mejor regla semilla (informativa)', () {
    final List<String> worse = [];
    for (final o in TabuObjective.values) {
      for (int i = 0; i < specs.length; i++) {
        final fjs = run(specs[i], 'TABU', params: paramsFor(o));
        expect(fjs.output.length, specs[i].jobs);
        final int tabu = objectiveValue(resultOf(fjs, specs[i]), o);
        final int best = bench.bestValue(o, i, seedPlan(o))!;
        if (tabu > best) worse.add('${o.name} ${specs[i]}: TABU=$tabu, regla=$best');
      }
    }
    // ignore: avoid_print
    print('RECURRENTE · TABU por encima de su mejor semilla en '
        '${worse.length} de ${TabuObjective.values.length * specs.length} '
        'corridas${worse.isEmpty ? '' : ':\n  ${worse.join('\n  ')}'}');
  });
}
//
// Semillas del TABU en FLOW SHOP.
//
// En Flow Shop el TABU usa como semilla TODAS sus reglas más el orden
// recibido (tabuSearchRule en flow_shop.dart). Esta prueba:
//   1. Corre las 11 reglas semilla en 8 instancias y muestra, para cada
//      función objetivo, el puesto promedio de cada regla. Sirve para ver
//      qué reglas casi nunca compiten y se podrían quitar para ahorrar
//      tiempo de preparación (informativa, no falla).
//   2. Comprueba, para las nueve funciones objetivo, que el TABU no termine
//      peor que la mejor de sus reglas semilla. En Flow Shop la semilla se
//      decodifica con la misma permutación de la regla, así que esto
//      siempre se debe cumplir.
//
// Correr:  flutter test test/flow_shop_seed_benchmark_test.dart

import 'dart:math';

import 'package:dartz/dartz.dart' as dartz;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:production_planning/entities/tabu_objective.dart';
import 'package:production_planning/entities/tabu_params.dart';
import 'package:production_planning/services/algorithms/flow_shop.dart';

import 'seed_benchmark_helpers.dart';

final DateTime start = DateTime(2026, 12, 7, 6, 0); // lunes 6:00
final dartz.Tuple2<TimeOfDay, TimeOfDay> shift = dartz.Tuple2(
  const TimeOfDay(hour: 6, minute: 0),
  const TimeOfDay(hour: 22, minute: 0),
);

/// Reglas que tabuSearchRule de flow_shop.dart usa como semilla
/// (CDS solo con 2 o más estaciones; aquí siempre hay 3 o 4).
const List<String> seedRules = [
  'SPT', 'LPT', 'EDD', 'FIFO', 'WSPT', 'LWR', 'MWR', 'CDS', 'MS', 'CR', 'ATCS',
];

/// Instancia: m estaciones con una máquina cada una (máquina k = estación k).
List<FlowShopInput> buildJobs(InstanceSpec spec) {
  final rnd = Random(spec.seed);
  return [
    for (int j = 1; j <= spec.jobs; j++)
      () {
        final Map<int, Duration> times = {};
        final List<dartz.Tuple2<int, int>> route = [];
        int total = 0;
        for (int k = 1; k <= spec.stations; k++) {
          final int taskId = j * 10 + k;
          final int p = 10 + rnd.nextInt(81); // 10 a 90 min
          total += p;
          times[taskId] = Duration(minutes: p);
          route.add(dartz.Tuple2(taskId, k));
        }
        final int release = rnd.nextBool() ? 0 : rnd.nextInt(121);
        // Entrega: liberación + trabajo propio × holgura entre 1,2 y 3,0.
        final int due = release + (total * (1.2 + rnd.nextDouble() * 1.8)).round();
        return FlowShopInput(
          j, // jobId
          j, // sequenceId
          start.add(Duration(minutes: due)),
          1 + rnd.nextInt(3), // prioridad 1 a 3
          start.add(Duration(minutes: release)),
          route,
          times,
        );
      }(),
  ];
}

Map<int, DateTime> machines(InstanceSpec spec) =>
    {for (int k = 1; k <= spec.stations; k++) k: start};

FlowShop run(InstanceSpec spec, String rule, {TabuParams? params}) =>
    FlowShop(start, shift, buildJobs(spec), machines(spec), rule,
        tabuParams: params ?? const TabuParams());

RunResult resultOf(FlowShop fs, InstanceSpec spec) {
  final byId = {for (final j in buildJobs(spec)) j.jobId: j};
  Duration busy = Duration.zero;
  for (final out in fs.output) {
    for (final segs in out.segmentsByMachine.values) {
      for (final s in segs) {
        busy += s.duration;
      }
    }
    for (final segs in out.setupSegmentsByMachine.values) {
      for (final s in segs) {
        busy += s.duration;
      }
    }
  }
  return RunResult(
    start,
    [
      for (final out in fs.output)
        JobResult(out.jobId, byId[out.jobId]!.availableDate, out.dueDate,
            out.endTime, byId[out.jobId]!.priority),
    ],
    busy.inMinutes,
    spec.stations,
  );
}

/// Iteraciones bajas y tiempo alto: para por iteraciones y es determinista.
TabuParams paramsFor(TabuObjective objective) => TabuParams(
      maxIterations: 30,
      intraAttempts: 20,
      interJobSamples: 6,
      maxDestinations: 2,
      timeBudgetMs: 120000,
      objective: objective,
    );

void main() {
  final specs = standardInstances();
  final bench = SeedBenchmark('FLOW SHOP', seedRules, specs.length);

  setUpAll(() {
    for (int i = 0; i < specs.length; i++) {
      for (final rule in seedRules) {
        final fs = run(specs[i], rule);
        expect(fs.output.length, specs[i].jobs,
            reason: '${specs[i]}: $rule no programó todos los jobs');
        bench.add(rule, i, resultOf(fs, specs[i]));
      }
    }
  });

  test('FLOW SHOP: tabla de reglas semilla por función objetivo (informativa)',
      () {
    final Set<String> all = seedRules.toSet();
    for (final o in TabuObjective.values) {
      // ignore: avoid_print
      print(bench.table(o, all));
    }
    // Reglas que no quedan entre las 3 mejores (por puesto) en ningún
    // objetivo: candidatas a salir de las semillas para ahorrar tiempo.
    final Set<String> useful = {};
    for (final o in TabuObjective.values) {
      final rank = bench.averageRank(o);
      final sorted = [...seedRules]..sort((a, b) => rank[a]!.compareTo(rank[b]!));
      useful.addAll(sorted.take(3));
    }
    final rarely = seedRules.where((r) => !useful.contains(r)).toList();
    // ignore: avoid_print
    print('FLOW SHOP · reglas que nunca quedan entre las 3 mejores: '
        '${rarely.isEmpty ? 'ninguna' : rarely.join(', ')}');
  });

  for (final o in TabuObjective.values) {
    test('FLOW SHOP · TABU no sale peor que su mejor regla semilla · ${o.name}',
        () {
      for (int i = 0; i < specs.length; i++) {
        final fs = run(specs[i], 'TABU', params: paramsFor(o));
        expect(fs.output.length, specs[i].jobs);
        final int tabu = objectiveValue(resultOf(fs, specs[i]), o);
        final int best = bench.bestValue(o, i, seedRules)!;
        expect(tabu, lessThanOrEqualTo(best),
            reason: '${specs[i]}: TABU=$tabu y la mejor regla da $best');
      }
    });
  }
}
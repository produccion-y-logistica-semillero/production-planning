//
// Semillas del TABU en OPEN SHOP y FLEXIBLE OPEN SHOP.
//
// El TABU de open_shop.dart solo usa como semilla las reglas de
// _seedPlanFor según la función objetivo. Esta prueba corre las 10 reglas
// que el TABU puede usar en 8 instancias (4 de ellas flexibles) y:
//   1. Muestra, para cada objetivo, el puesto promedio de cada regla
//      (las del plan van marcadas con *). Informativa.
//   2. Comprueba que el plan tenga al menos una regla que compita con la
//      mejor: su mejor puesto promedio no puede pasar del mejor puesto
//      general más 1. Si falla, el mensaje dice qué regla agregar.
//   3. Muestra cuántas veces el TABU queda por encima de su mejor regla
//      semilla. No falla: el decodificador activo puede programar la
//      semilla distinto que la regla (por eso se quitó del documento la
//      exigencia de no salir peor).
//
// Si cambias _seedPlanFor en open_shop.dart, cambia también [seedPlan].
//
// Correr:  flutter test test/open_shop_seed_benchmark_test.dart

import 'dart:math';

import 'package:dartz/dartz.dart' as dartz;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:production_planning/entities/tabu_objective.dart';
import 'package:production_planning/entities/tabu_params.dart';
import 'package:production_planning/services/algorithms/open_shop.dart';

import 'seed_benchmark_helpers.dart';

final DateTime start = DateTime(2026, 12, 7, 6, 0); // lunes 6:00
final dartz.Tuple2<TimeOfDay, TimeOfDay> shift = dartz.Tuple2(
  const TimeOfDay(hour: 6, minute: 0),
  const TimeOfDay(hour: 22, minute: 0),
);

/// Reglas que el TABU de Open Shop puede usar como semilla.
const List<String> candidateRules = [
  'SPT', 'LPT', 'EDD', 'FIFO', 'WSPT', 'MS', 'CR', 'ATCS', 'MWR', 'LWR',
];

/// Copia de _seedPlanFor en open_shop.dart.
Set<String> seedPlan(TabuObjective objective) => switch (objective) {
      TabuObjective.totalFlow => {'SPT', 'LWR', 'ATCS'},
      TabuObjective.makespan || TabuObjective.idle => {'MWR', 'SPT', 'FIFO'},
      TabuObjective.totalTardiness ||
      TabuObjective.averageTardiness => {'ATCS', 'EDD', 'SPT'},
      TabuObjective.totalWeightedTardiness => {'WSPT', 'ATCS', 'EDD'},
      TabuObjective.tardyJobs => {'LWR', 'EDD', 'SPT', 'ATCS'},
      TabuObjective.maxLateness => {'MS', 'EDD', 'ATCS'},
      TabuObjective.totalEarliness => {'CR', 'MS', 'MWR'},
    };

/// Máquina k = estación k. En las instancias flexibles, las estaciones 1 y 2
/// tienen además la máquina 10 + k, un 30 % más lenta.
bool hasSecondMachine(InstanceSpec spec, int station) =>
    spec.flexible && station <= 2;

/// Cada job pasa una vez por cada estación, en cualquier orden.
List<OpenShopInput> buildJobs(InstanceSpec spec) {
  final rnd = Random(spec.seed);
  return [
    for (int j = 1; j <= spec.jobs; j++)
      () {
        final List<dartz.Tuple2<int, Map<int, Duration>>> ops = [];
        int total = 0;
        for (int k = 1; k <= spec.stations; k++) {
          final int p = 10 + rnd.nextInt(81); // 10 a 90 min
          total += p;
          ops.add(dartz.Tuple2(j * 10 + k, {
            k: Duration(minutes: p),
            if (hasSecondMachine(spec, k))
              10 + k: Duration(minutes: (p * 1.3).round()),
          }));
        }
        final int release = rnd.nextBool() ? 0 : rnd.nextInt(121);
        final int due = release + (total * (1.2 + rnd.nextDouble() * 1.8)).round();
        return OpenShopInput(
          j, // jobId
          j, // dbJobId
          j, // sequenceId
          start.add(Duration(minutes: due)),
          1 + rnd.nextInt(3), // prioridad 1 a 3
          start.add(Duration(minutes: release)),
          ops,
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

OpenShop run(InstanceSpec spec, String rule, {TabuParams? params}) =>
    OpenShop(start, shift, buildJobs(spec), machines(spec), rule,
        tabuParams: params ?? const TabuParams());

RunResult resultOf(OpenShop os, InstanceSpec spec) {
  final byId = {for (final j in buildJobs(spec)) j.jobId: j};
  Duration busy = Duration.zero;
  for (final out in os.output) {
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
      for (final out in os.output)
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
  final bench = SeedBenchmark('OPEN SHOP', candidateRules, specs.length);

  setUpAll(() {
    for (int i = 0; i < specs.length; i++) {
      for (final rule in candidateRules) {
        final os = run(specs[i], rule);
        expect(os.output.length, specs[i].jobs,
            reason: '${specs[i]}: $rule no programó todos los jobs');
        bench.add(rule, i, resultOf(os, specs[i]));
      }
    }
  });

  test('OPEN SHOP: tabla de reglas por función objetivo (informativa)', () {
    for (final o in TabuObjective.values) {
      // ignore: avoid_print
      print(bench.table(o, seedPlan(o)));
    }
  });

  for (final o in TabuObjective.values) {
    test('OPEN SHOP · el plan de semillas compite con la mejor regla · ${o.name}',
        () {
      final String? problem = bench.planGap(o, seedPlan(o));
      expect(problem, isNull, reason: problem);
    });
  }

  test('OPEN SHOP · TABU frente a su mejor regla semilla (informativa)', () {
    final List<String> worse = [];
    for (final o in TabuObjective.values) {
      for (int i = 0; i < specs.length; i++) {
        final os = run(specs[i], 'TABU', params: paramsFor(o));
        expect(os.output.length, specs[i].jobs);
        final int tabu = objectiveValue(resultOf(os, specs[i]), o);
        final int best = bench.bestValue(o, i, seedPlan(o))!;
        if (tabu > best) worse.add('${o.name} ${specs[i]}: TABU=$tabu, regla=$best');
      }
    }
    // ignore: avoid_print
    print('OPEN SHOP · TABU por encima de su mejor semilla en '
        '${worse.length} de ${TabuObjective.values.length * specs.length} '
        'corridas${worse.isEmpty ? '' : ':\n  ${worse.join('\n  ')}'}');
  });
}
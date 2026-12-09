
//
// Utilidades compartidas por las pruebas de semillas del TABU:
//   - test/flow_shop_seed_benchmark_test.dart
//   - test/open_shop_seed_benchmark_test.dart
//   - test/recurrente_seed_benchmark_test.dart
//
// No es un test (no termina en _test.dart): flutter test no lo corre solo.
//
// Idea: correr cada regla de despacho sobre varias instancias generadas con
// semilla fija, medir las nueve funciones objetivo con las MISMAS fórmulas
// que el TABU (_tabuCost / _scheduleCost) y comparar qué reglas quedan
// mejor en cada objetivo. Así se ve si el plan de semillas (_seedPlanFor)
// elige reglas que de verdad compiten.

import 'dart:math';

import 'package:production_planning/entities/tabu_objective.dart';

/// Lo que se necesita de un job ya programado para medir el objetivo.
class JobResult {
  final int jobId;
  final DateTime release; // r_j
  final DateTime due; // d_j
  final DateTime end; // C_j (fin de la última operación)
  final int weight; // w_j = prioridad

  const JobResult(this.jobId, this.release, this.due, this.end, this.weight);
}

/// Resultado de una corrida (una regla sobre una instancia).
class RunResult {
  final DateTime start;
  final List<JobResult> jobs;

  /// Minutos ocupados de todas las máquinas (proceso + alistamiento).
  final int busyMinutes;

  /// m del ocio: todas las máquinas de la orden, como en el código.
  final int machineCount;

  const RunResult(this.start, this.jobs, this.busyMinutes, this.machineCount);
}

/// Valor de [objective] con las definiciones de _tabuCost:
/// flujo Σ(Cj − rj), Cmax, ΣTj, ΣUj, ΣEj, ΣwjTj, ΣTj/n, Lmax y
/// ocio = m·Cmax − ocupación.
int objectiveValue(RunResult r, TabuObjective objective) {
  int flow = 0, tardiness = 0, weighted = 0, earliness = 0, tardy = 0;
  int? lmax;
  DateTime last = r.start;
  for (final j in r.jobs) {
    flow += j.end.difference(j.release).inMinutes;
    final int lateness = j.end.difference(j.due).inMinutes;
    if (lateness > 0) {
      tardiness += lateness;
      weighted += j.weight * lateness;
      tardy++;
    } else {
      earliness += -lateness;
    }
    if (lmax == null || lateness > lmax) lmax = lateness;
    if (j.end.isAfter(last)) last = j.end;
  }
  final int cmax = last.difference(r.start).inMinutes;
  final int n = max(r.jobs.length, 1);
  return switch (objective) {
    TabuObjective.totalFlow => flow,
    TabuObjective.makespan => cmax,
    TabuObjective.totalTardiness => tardiness,
    TabuObjective.tardyJobs => tardy,
    TabuObjective.totalEarliness => earliness,
    TabuObjective.totalWeightedTardiness => weighted,
    TabuObjective.averageTardiness => (tardiness / n).round(),
    TabuObjective.maxLateness => lmax ?? 0,
    TabuObjective.idle => r.machineCount * cmax - r.busyMinutes,
  };
}

/// Datos aleatorios con semilla fija para armar instancias.
class InstanceSpec {
  final int seed;
  final int jobs;
  final int stations;

  /// Variante flexible (Flexible Open Shop / Flexible Recurrente): algunas
  /// estaciones tienen una segunda máquina más lenta.
  final bool flexible;

  const InstanceSpec(this.seed, this.jobs, this.stations,
      {this.flexible = false});

  @override
  String toString() =>
      'inst$seed (${jobs}j×${stations}e${flexible ? ', flexible' : ''})';
}

/// Ocho instancias: tamaños de 6 a 10 jobs, 3 o 4 estaciones.
/// Con [withFlexible] la mitad son flexibles.
List<InstanceSpec> standardInstances({bool withFlexible = false}) => [
      const InstanceSpec(1, 6, 3),
      const InstanceSpec(2, 7, 3),
      InstanceSpec(3, 8, 3, flexible: withFlexible),
      const InstanceSpec(4, 8, 4),
      InstanceSpec(5, 9, 3, flexible: withFlexible),
      const InstanceSpec(6, 9, 4),
      InstanceSpec(7, 10, 3, flexible: withFlexible),
      InstanceSpec(8, 10, 4, flexible: withFlexible),
    ];

/// Tabla de resultados: objetivo → regla → valor en cada instancia.
class SeedBenchmark {
  final String environment;
  final List<String> rules;
  final int instanceCount;
  final Map<TabuObjective, Map<String, List<int?>>> _values = {};

  SeedBenchmark(this.environment, this.rules, this.instanceCount) {
    for (final o in TabuObjective.values) {
      _values[o] = {
        for (final r in rules) r: List<int?>.filled(instanceCount, null),
      };
    }
  }

  /// Guarda los nueve objetivos de una corrida (null = la regla no cupo).
  void add(String rule, int instance, RunResult? result) {
    for (final o in TabuObjective.values) {
      _values[o]![rule]![instance] =
          result == null ? null : objectiveValue(result, o);
    }
  }

  int? value(TabuObjective o, String rule, int instance) =>
      _values[o]![rule]![instance];

  /// Mejor valor entre [among] en una instancia.
  int? bestValue(TabuObjective o, int instance, Iterable<String> among) {
    int? best;
    for (final r in among) {
      final v = value(o, r, instance);
      if (v != null && (best == null || v < best)) best = v;
    }
    return best;
  }

  /// Puesto promedio de cada regla (1 = la mejor; los empates comparten
  /// el mejor puesto). Más robusto que el porcentaje cuando el mejor valor
  /// es 0, como pasa con jobs retrasados o anticipo.
  Map<String, double> averageRank(TabuObjective o) {
    final Map<String, double> sum = {for (final r in rules) r: 0};
    final Map<String, int> count = {for (final r in rules) r: 0};
    for (int i = 0; i < instanceCount; i++) {
      final entries = [
        for (final r in rules)
          if (value(o, r, i) != null) (r, value(o, r, i)!),
      ];
      for (final (rule, v) in entries) {
        final int better = entries.where((e) => e.$2 < v).length;
        sum[rule] = sum[rule]! + better + 1;
        count[rule] = count[rule]! + 1;
      }
    }
    return {
      for (final r in rules)
        r: count[r]! == 0 ? double.infinity : sum[r]! / count[r]!,
    };
  }

  /// Desvío promedio respecto a la mejor regla de cada instancia, en %:
  /// (v − mejor) / max(|mejor|, 1) · 100.
  Map<String, double> averageGap(TabuObjective o) {
    final Map<String, double> sum = {for (final r in rules) r: 0};
    final Map<String, int> count = {for (final r in rules) r: 0};
    for (int i = 0; i < instanceCount; i++) {
      final best = bestValue(o, i, rules);
      if (best == null) continue;
      for (final r in rules) {
        final v = value(o, r, i);
        if (v == null) continue;
        sum[r] = sum[r]! + (v - best) / max(best.abs(), 1) * 100;
        count[r] = count[r]! + 1;
      }
    }
    return {
      for (final r in rules)
        r: count[r]! == 0 ? double.infinity : sum[r]! / count[r]!,
    };
  }

  /// Instancias en que la regla empató o fue la mejor.
  Map<String, int> wins(TabuObjective o) {
    final Map<String, int> w = {for (final r in rules) r: 0};
    for (int i = 0; i < instanceCount; i++) {
      final best = bestValue(o, i, rules);
      if (best == null) continue;
      for (final r in rules) {
        if (value(o, r, i) == best) w[r] = w[r]! + 1;
      }
    }
    return w;
  }

  /// Tabla legible de un objetivo, ordenada por puesto promedio.
  /// Marca con * las reglas que están en el plan de semillas.
  String table(TabuObjective o, Set<String> plan) {
    final rank = averageRank(o);
    final gap = averageGap(o);
    final w = wins(o);
    final sorted = [...rules]..sort((a, b) => rank[a]!.compareTo(rank[b]!));
    final b = StringBuffer()
      ..writeln('── $environment · ${o.label} (${o.formula}) ──')
      ..writeln('   regla   puesto   desvío%   mejor en');
    for (final r in sorted) {
      b.writeln('  ${plan.contains(r) ? '*' : ' '}'
          '${r.padRight(6)} ${rank[r]!.toStringAsFixed(2).padLeft(7)} '
          '${gap[r]!.toStringAsFixed(1).padLeft(9)} '
          '${'${w[r]}/$instanceCount'.padLeft(9)}');
    }
    return b.toString();
  }

  /// Comprueba que el plan tenga al menos una regla que compita con la
  /// mejor: el mejor puesto promedio dentro del plan no debe pasar del
  /// mejor puesto general más [tolerance]. Devuelve el motivo si falla.
  String? planGap(TabuObjective o, Set<String> plan, {double tolerance = 1.0}) {
    final rank = averageRank(o);
    final String overall =
        rules.reduce((a, b) => rank[a]! <= rank[b]! ? a : b);
    final inPlan = rules.where(plan.contains).toList();
    if (inPlan.isEmpty) return 'el plan no tiene reglas de este ambiente';
    final String bestInPlan =
        inPlan.reduce((a, b) => rank[a]! <= rank[b]! ? a : b);
    if (rank[bestInPlan]! <= rank[overall]! + tolerance) return null;
    return '${o.label}: la mejor regla es $overall '
        '(puesto ${rank[overall]!.toStringAsFixed(2)}), pero la mejor del '
        'plan es $bestInPlan (puesto ${rank[bestInPlan]!.toStringAsFixed(2)}). '
        'Considera agregar $overall a _seedPlanFor.';
  }
}
/// Funcion objetivo que minimiza una metaheuristica (busqueda tabu o
/// algoritmo genetico). Vive en entities/ porque se elige en presentation y
/// se evalua en services/algorithms. Notacion de Pinedo (2016).
enum ScheduleObjective {
  totalFlow('Flujo total', 'Σ (Cj − rj)', 'min'),
  makespan('Makespan', 'Cmax', 'min'),
  totalTardiness('Tardanza total', 'Σ Tj', 'min'),
  tardyJobs('Trabajos retrasados', 'Σ Uj', 'trabajos'),
  totalEarliness('Anticipo total', 'Σ Ej', 'min'),

  totalWeightedTardiness('Tardanza ponderada', 'Σ wjTj', 'min'),

  averageTardiness('Tardanza promedio', 'Σ Tj / n', 'min'),

  maxLateness('Retraso máximo', 'Lmax', 'min'),

  idle('Ociosidad', 'Σi (Cmax − ocupación de Mi)', 'min');

  final String label;
  final String formula;
  final String unit;

  const ScheduleObjective(this.label, this.formula, this.unit);


  static const List<ScheduleObjective> classic = [
    totalFlow,
    makespan,
    totalTardiness,
    tardyJobs,
    totalEarliness,
  ];
}

Never unsupportedObjective(ScheduleObjective objective, String environment) =>
    throw UnsupportedError(
        '${objective.label} todavía no está implementada para $environment');

import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:production_planning/entities/metrics.dart';
import 'package:production_planning/entities/planning_task_entity.dart';
import 'package:production_planning/entities/tabu_run_stats.dart';
import 'package:production_planning/presentation/2_orders/widgets/metrics/metric_definitions.dart';


const String _sep = ',';

const String _decimalMark = '.';


String buildMetricsCsv({
  required int orderId,
  String? environmentName,
  required List<String> ruleNames,
  required List<Metrics> metrics,
  DateTime? generatedAt,
}) {
  final List<List<String>> rows = [];
  final int totalJobs = metrics.isEmpty ? 0 : metrics.first.totalJobs;

  // ── Encabezado: lo mismo que la franja de arriba de la página ──
  rows.add(['Métricas de la orden #$orderId']);
  if (environmentName != null) rows.add(['Ambiente', environmentName]);
  rows.add(['Trabajos', '$totalJobs']);
  rows.add(['Algoritmos', '${metrics.length}']);
  rows.add(['Exportado', _dateTime(generatedAt ?? DateTime.now())]);
  rows.add([]);

  rows.add([
    'Algoritmo',
    for (final def in kMetrics) ..._metricHeaders(def),
  ]);
  for (int i = 0; i < metrics.length; i++) {
    final Metrics m = metrics[i];
    rows.add([
      i < ruleNames.length ? ruleNames[i] : 'Algoritmo ${i + 1}',
      for (final def in kMetrics) ..._metricValues(def, m),
    ]);
  }

  final List<int> tabuRows = [
    for (int i = 0; i < metrics.length; i++)
      if (metrics[i].tabuStats != null) i,
  ];
  if (tabuRows.isNotEmpty) {
    rows.add([]);
    rows.add(['Búsqueda tabú']);
    rows.add([
      'Algoritmo',
      'Función objetivo',
      'Unidad',
      'Valor inicial',
      'Mejor valor',
      'Mejora (%)',
      'Iteraciones',
      'Iteraciones máximas',
      'Tiempo (s)',
      'Presupuesto de tiempo (s)',
      'Tiempo por iteración (ms)',
      'Se detuvo por',
    ]);
    for (final int i in tabuRows) {
      final TabuRunStats s = metrics[i].tabuStats!;
      rows.add([
        i < ruleNames.length ? ruleNames[i] : 'Algoritmo ${i + 1}',
        s.objective.label,
        s.objective.unit,
        '${s.initialValue}',
        '${s.bestValue}',
        _decimal(s.improvementPercent, 1),
        '${s.iterations}',
        '${s.maxIterations}',
        _decimal(s.elapsedMs / 1000, 1),
        _decimal(s.timeBudgetMs / 1000, 1),
        '${s.msPerIteration}',
        s.stoppedByTime ? 'Tiempo' : 'Iteraciones',
      ]);
    }
  }

  return rows.map((r) => r.map(_cell).join(_sep)).join('\r\n');
}

/// Escribe el CSV en la carpeta Descargas (o en Documentos si el sistema no
/// tiene Descargas) y devuelve el archivo creado.
Future<File> saveMetricsCsv({
  required int orderId,
  String? environmentName,
  required List<String> ruleNames,
  required List<Metrics> metrics,
}) async {
  final DateTime now = DateTime.now();
  final String csv = buildMetricsCsv(
    orderId: orderId,
    environmentName: environmentName,
    ruleNames: ruleNames,
    metrics: metrics,
    generatedAt: now,
  );

  return _writeCsv(csv, 'metricas_orden_$orderId', now);
}

// ── Detalle de un algoritmo (GanttDataTablePage, pestaña Operaciones) ──────

/// Una fila de la tabla de operaciones: la máquina y la tarea, en el mismo
/// orden en que la página las muestra.
typedef ScheduleCsvRow = ({String machineName, PlanningTaskEntity task});

String buildScheduleCsv({
  required int orderId,
  required String ruleName,
  required int machineCount,
  required List<ScheduleCsvRow> rows,
  DateTime? generatedAt,
}) {
  final List<List<String>> out = [];

  // ── Encabezado: lo mismo que la tarjeta de arriba de la página ──
  out.add(['Detalle de programación · Orden $orderId']);
  out.add(['Algoritmo', ruleName]);
  out.add(['Máquinas', '$machineCount']);
  out.add(['Operaciones', '${rows.length}']);
  out.add(['Exportado', _dateTime(generatedAt ?? DateTime.now())]);
  out.add([]);

  // ── Tabla: mismas columnas y mismos valores que _TaskTable ──
  out.add([
    'Máquina',
    'Job',
    'Operación',
    'Inicio',
    'Fin',
    'Duración (min)',
    'Estado',
  ]);
  for (final row in rows) {
    final PlanningTaskEntity task = row.task;
    out.add([
      row.machineName,
      task.displayName,
      '${task.sequenceName} #${task.numberProcess}',
      _dateTime(task.startDate),
      _dateTime(task.endDate),
      '${task.endDate.difference(task.startDate).inMinutes}',
      task.retarded ? 'Fuera de plazo' : 'A tiempo',
    ]);
  }

  return out.map((r) => r.map(_cell).join(_sep)).join('\r\n');
}

/// Escribe el CSV del detalle de un algoritmo en Descargas (o Documentos).
Future<File> saveScheduleCsv({
  required int orderId,
  required String ruleName,
  required int machineCount,
  required List<ScheduleCsvRow> rows,
}) async {
  final DateTime now = DateTime.now();
  final String csv = buildScheduleCsv(
    orderId: orderId,
    ruleName: ruleName,
    machineCount: machineCount,
    rows: rows,
    generatedAt: now,
  );
  return _writeCsv(
      csv, 'detalle_orden_${orderId}_${_fileSafe(ruleName)}', now);
}

// ── Escritura ──────────────────────────────────────────────────────────────

/// Guarda [csv] como "<baseName>_<fecha_hora>.csv" en Descargas (o en
/// Documentos si el sistema no tiene Descargas).
Future<File> _writeCsv(String csv, String baseName, DateTime now) async {
  final Directory dir =
      await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
  final String stamp = '${now.year}${_two(now.month)}${_two(now.day)}_'
      '${_two(now.hour)}${_two(now.minute)}${_two(now.second)}';
  final File file =
      File('${dir.path}${Platform.pathSeparator}${baseName}_$stamp.csv');

  // \uFEFF es el BOM UTF-8: sin él Excel abre el archivo como ANSI y daña
  // las tildes.
  await file.writeAsString('\uFEFF$csv', encoding: utf8);
  return file;
}

String _fileSafe(String text) =>
    text.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_').replaceAll(RegExp(r'^_+|_+$'), '');

// ── Columnas de una métrica ────────────────────────────────────────────────

List<String> _metricHeaders(MetricDef def) {
  final String name =
      def.symbol.isEmpty ? def.name : '${def.name} ${def.symbol}';
  if (def.duration != null) return ['$name (min)'];
  if (def.id == 'delayedJobs') return [name, '${def.name} (%)'];
  return [name];
}

List<String> _metricValues(MetricDef def, Metrics m) {
  final d = def.duration;
  if (d != null) return [_minutes(d(m))];
  if (def.id == 'delayedJobs') {
    return ['${m.delayedJobs}', _decimal(m.percentageDelayedJobs, 1)];
  }
  return ['${def.value(m)}'];
}

// ── Formato ────────────────────────────────────────────────────────────────

/// Minutos como número: entero si es exacto ("420"), con dos decimales si
/// no ("420.5"). Puede ser negativo (retraso máximo).
String _minutes(Duration d) {
  if (d.inMicroseconds % Duration.microsecondsPerMinute == 0) {
    return '${d.inMinutes}';
  }
  return _decimal(d.inMicroseconds / Duration.microsecondsPerMinute, 2);
}

/// Número con [_decimalMark] como marca decimal.
String _decimal(num value, int digits) =>
    value.toStringAsFixed(digits).replaceAll('.', _decimalMark);

String _dateTime(DateTime t) => '${t.year}-${_two(t.month)}-${_two(t.day)} '
    '${_two(t.hour)}:${_two(t.minute)}';

String _two(int n) => n.toString().padLeft(2, '0');

/// Una celda CSV: entre comillas si trae separador, comillas o salto de
/// línea (las comillas internas se duplican).
String _cell(String value) {
  if (value.contains(_sep) ||
      value.contains('"') ||
      value.contains('\n') ||
      value.contains('\r')) {
    return '"${value.replaceAll('"', '""')}"';
  }
  return value;
}
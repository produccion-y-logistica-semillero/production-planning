import 'dart:convert';
import 'dart:io';

import 'package:excel/excel.dart';
import 'package:path_provider/path_provider.dart';
import 'package:production_planning/entities/metrics.dart';
import 'package:production_planning/entities/metrics_breakdown.dart';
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

// ── Métricas de la orden (OrderMetricsPage, en Excel) ─────────────────────

/// Arma el Excel de la página de métricas: una sola hoja, "Tabla", igual
/// que la primera pestaña: MetricsTable y, debajo, el resumen de la búsqueda
/// tabú si alguna regla la corrió.
List<int> buildMetricsXlsx({
  required int orderId,
  String? environmentName,
  required List<String> ruleNames,
  required List<Metrics> metrics,
  DateTime? generatedAt,
}) {
  final Excel excel = Excel.createExcel();
  final String? emptySheet = excel.getDefaultSheet();
  final int totalJobs = metrics.isEmpty ? 0 : metrics.first.totalJobs;
  String nameOf(int i) =>
      i < ruleNames.length ? ruleNames[i] : 'Algoritmo ${i + 1}';

  // ── Hoja 1: Tabla ──
  final _SheetWriter table = _SheetWriter(excel['Tabla']);
  table.title('Métricas de la orden #$orderId');
  if (environmentName != null) table.pair('Ambiente', environmentName);
  table.pair('Trabajos', totalJobs);
  table.pair('Algoritmos', metrics.length);
  table.pair('Exportado', _dmyHm(generatedAt ?? DateTime.now()));
  table.blank();
  table.header([
    'Algoritmo',
    for (final def in kMetrics) ..._metricHeaders(def),
  ]);
  for (int i = 0; i < metrics.length; i++) {
    table.row([
      nameOf(i),
      for (final def in kMetrics) ..._metricNumbers(def, metrics[i]),
    ]);
  }
  table.widths([
    18,
    for (final def in kMetrics)
      for (final _ in _metricHeaders(def)) 16,
  ]);

  // ── Debajo de la tabla: resumen de la búsqueda tabú (como TabuStatsCard
  // en la pestaña Tabla), solo si alguna regla trae tabuStats ──
  final List<int> tabuRows = [
    for (int i = 0; i < metrics.length; i++)
      if (metrics[i].tabuStats != null) i,
  ];
  if (tabuRows.isNotEmpty) {
    table.blank();
    table.title('Búsqueda tabú');
    table.header(const [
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
      table.row([
        nameOf(i),
        s.objective.label,
        s.objective.unit,
        s.initialValue,
        s.bestValue,
        double.parse(s.improvementPercent.toStringAsFixed(1)),
        s.iterations,
        s.maxIterations,
        double.parse((s.elapsedMs / 1000).toStringAsFixed(1)),
        double.parse((s.timeBudgetMs / 1000).toStringAsFixed(1)),
        s.msPerIteration,
        s.stoppedByTime ? 'Tiempo' : 'Iteraciones',
      ]);
    }
  }

  excel.setDefaultSheet('Tabla');
  if (emptySheet != null && emptySheet != 'Tabla') {
    excel.delete(emptySheet);
  }
  final List<int>? bytes = excel.encode();
  if (bytes == null) {
    throw StateError('No se pudo generar el archivo de Excel');
  }
  return bytes;
}

/// Guarda el Excel de métricas en Descargas (o Documentos).
Future<File> saveMetricsXlsx({
  required int orderId,
  String? environmentName,
  required List<String> ruleNames,
  required List<Metrics> metrics,
}) async {
  final DateTime now = DateTime.now();
  final List<int> bytes = buildMetricsXlsx(
    orderId: orderId,
    environmentName: environmentName,
    ruleNames: ruleNames,
    metrics: metrics,
    generatedAt: now,
  );
  final File file = await _outputFile('metricas_orden_$orderId', now, 'xlsx');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

/// Lo mismo que _metricValues, pero como números para el Excel.
List<num> _metricNumbers(MetricDef def, Metrics m) {
  final d = def.duration;
  if (d != null) return [_min(d(m))];
  if (def.id == 'delayedJobs') {
    return [
      m.delayedJobs,
      double.parse(m.percentageDelayedJobs.toStringAsFixed(1)),
    ];
  }
  return [def.value(m)];
}

// ── Detalle de un algoritmo (GanttDataTablePage, las 3 pestañas) ──────────

/// Una fila de la tabla de operaciones: la máquina y la tarea, en el mismo
/// orden en que la página las muestra.
typedef ScheduleRow = ({String machineName, PlanningTaskEntity task});

/// Arma el Excel del detalle de un algoritmo: una hoja por pestaña de
/// GanttDataTablePage, con las mismas columnas y el mismo orden de filas.
///   · Operaciones            → _TaskTable
///   · Máquinas y estaciones  → MachineIdleView
///   · Cumplimiento de jobs   → JobComplianceView
/// Los minutos y porcentajes van como números (no texto) para poder sumar y
/// graficar en Excel.
List<int> buildScheduleXlsx({
  required int orderId,
  required String ruleName,
  required int machineCount,
  required List<ScheduleRow> rows,
  required Metrics metrics,
  DateTime? generatedAt,
}) {
  final Excel excel = Excel.createExcel();
  // createExcel() trae una hoja vacía ("Sheet1"); se borra al final.
  final String? emptySheet = excel.getDefaultSheet();

  // ── Hoja 1: Operaciones ──
  final _SheetWriter ops = _SheetWriter(excel['Operaciones']);
  ops.title('Detalle de programación · Orden $orderId');
  ops.pair('Algoritmo', ruleName);
  ops.pair('Máquinas', machineCount);
  ops.pair('Operaciones', rows.length);
  ops.pair('Exportado', _dmyHm(generatedAt ?? DateTime.now()));
  ops.blank();
  ops.header(const [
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
    ops.row([
      row.machineName,
      task.displayName,
      '${task.sequenceName} #${task.numberProcess}',
      _dmyHm(task.startDate),
      _dmyHm(task.endDate),
      task.endDate.difference(task.startDate).inMinutes,
      task.retarded ? 'Fuera de plazo' : 'A tiempo',
    ]);
  }
  ops.widths(const [18, 8, 22, 18, 18, 15, 16]);

  // ── Hoja 2: Máquinas y estaciones (mismo orden que MachineIdleView) ──
  final List<MachineUsage> machines = [...metrics.machineUsage]
    ..sort((a, b) {
      final int c = a.stationName.compareTo(b.stationName);
      return c != 0 ? c : a.machineName.compareTo(b.machineName);
    });
  final List<StationUsage> stationUsage = [...metrics.stationUsage]
    ..sort((a, b) => b.idle.compareTo(a.idle));

  final _SheetWriter mach = _SheetWriter(excel['Máquinas y estaciones']);
  mach.title('Por máquina');
  mach.note('Horizonte: del primer inicio al último fin del programa. '
      'Tiempos en minutos.');
  mach.header(const [
    'Estación',
    'Máquina',
    'Proceso (min)',
    'Alistamiento (min)',
    'Descanso (min)',
    'No disponible (min)',
    'Ocio (min)',
    'Utilización (%)',
  ]);
  for (final MachineUsage m in machines) {
    mach.row([
      m.stationName,
      m.machineName,
      _min(m.processing),
      _min(m.setup),
      _min(m.rest),
      _min(m.unavailable),
      _min(m.idle),
      _percent(m.utilization),
    ]);
  }
  mach.blank();
  mach.title('Por estación');
  mach.note('Suma de las máquinas de cada estación, de la más ociosa a la '
      'menos ociosa.');
  mach.header(const [
    'Estación',
    'Máquinas',
    'Proceso (min)',
    'Alistamiento (min)',
    'Ocio total (min)',
    'Ocio por máquina (min)',
    'Utilización (%)',
  ]);
  for (final StationUsage s in stationUsage) {
    mach.row([
      s.stationName,
      s.machines,
      _min(s.processing),
      _min(s.setup),
      _min(s.idle),
      _min(s.idlePerMachine),
      _percent(s.utilization),
    ]);
  }
  mach.widths(const [18, 18, 15, 18, 16, 20, 16, 16]);

  // ── Hoja 3: Cumplimiento de jobs (mismo orden que JobComplianceView) ──
  final List<JobDelivery> jobs = [...metrics.jobDeliveries]
    ..sort((a, b) {
      final int c = b.tardiness.compareTo(a.tardiness);
      return c != 0 ? c : a.jobId.compareTo(b.jobId);
    });
  final List<StationTardiness> stationTardiness = [
    ...metrics.stationTardiness
  ]..sort((a, b) => b.totalTardiness.compareTo(a.totalTardiness));
  final int lateJobs = jobs.where((j) => j.isLate).length;

  final _SheetWriter comp = _SheetWriter(excel['Cumplimiento de jobs']);
  comp.title('Por job');
  comp.note('$lateJobs de ${jobs.length} jobs terminan después de su fecha '
      'de entrega. Ordenados de mayor a menor tardanza. Tiempos en minutos.');
  comp.header(const [
    'Job',
    'Última estación',
    'Entrega',
    'Terminación',
    'Tardanza (min)',
    'Adelanto (min)',
    'Retraso Lj (min)',
    'Prioridad',
  ]);
  for (final JobDelivery j in jobs) {
    comp.row([
      j.jobName,
      j.lastStation,
      _dmyHm(j.dueDate),
      _dmyHm(j.completion),
      // Igual que la pestaña: tardanza solo si llega tarde, adelanto si no.
      j.isLate ? _min(j.tardiness) : null,
      j.isLate ? null : _min(j.earliness),
      _min(j.lateness),
      j.priority,
    ]);
  }
  comp.blank();
  comp.title('Por estación');
  comp.note('Tardanza de los jobs según la estación donde terminaron.');
  comp.header(const [
    'Estación',
    'Jobs que terminan aquí',
    'Jobs tardíos',
    'Tardanza total (min)',
    'Tardanza máxima (min)',
  ]);
  for (final StationTardiness s in stationTardiness) {
    comp.row([
      s.stationName,
      s.jobs,
      s.lateJobs,
      _min(s.totalTardiness),
      _min(s.maxTardiness),
    ]);
  }
  comp.widths(const [18, 22, 18, 18, 20, 20, 18, 10]);

  // La hoja que abre Excel es Operaciones; la vacía de createExcel se borra.
  excel.setDefaultSheet('Operaciones');
  if (emptySheet != null && emptySheet != 'Operaciones') {
    excel.delete(emptySheet);
  }

  final List<int>? bytes = excel.encode();
  if (bytes == null) {
    throw StateError('No se pudo generar el archivo de Excel');
  }
  return bytes;
}

/// Guarda el Excel del detalle de un algoritmo en Descargas (o Documentos).
Future<File> saveScheduleXlsx({
  required int orderId,
  required String ruleName,
  required int machineCount,
  required List<ScheduleRow> rows,
  required Metrics metrics,
}) async {
  final DateTime now = DateTime.now();
  final List<int> bytes = buildScheduleXlsx(
    orderId: orderId,
    ruleName: ruleName,
    machineCount: machineCount,
    rows: rows,
    metrics: metrics,
    generatedAt: now,
  );
  final File file = await _outputFile(
      'detalle_orden_${orderId}_${_fileSafe(ruleName)}', now, 'xlsx');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

/// Escribe una hoja fila por fila. Lleva su propio contador de filas, así
/// que no depende de cómo el paquete calcula la última fila ocupada.
class _SheetWriter {
  final Sheet sheet;
  int _row = 0;

  _SheetWriter(this.sheet);

  static final CellStyle _titleStyle = CellStyle(bold: true, fontSize: 13);
  static final CellStyle _headerStyle = CellStyle(bold: true);
  static final CellStyle _noteStyle = CellStyle(italic: true);

  void title(String text) => _write([text], _titleStyle);
  void note(String text) => _write([text], _noteStyle);
  void header(List<String> columns) => _write(columns, _headerStyle);
  void pair(String label, Object value) => _write([label, value], null);
  void row(List<Object?> values) => _write(values, null);
  void blank() => _row++;

  void widths(List<double> widths) {
    for (int c = 0; c < widths.length; c++) {
      sheet.setColumnWidth(c, widths[c]);
    }
  }

  void _write(List<Object?> values, CellStyle? style) {
    for (int c = 0; c < values.length; c++) {
      final CellValue? value = _cellValue(values[c]);
      if (value == null) continue; // celda vacía (el "—" de la pestaña)
      sheet.updateCell(
        CellIndex.indexByColumnRow(columnIndex: c, rowIndex: _row),
        value,
        cellStyle: style,
      );
    }
    _row++;
  }

  /// Un texto que es un número entero (p. ej. el nombre "3" de un job) se
  /// guarda como número, para que Excel no lo marque con "Número
  /// almacenado como texto".
  static CellValue? _cellValue(Object? v) => switch (v) {
        null => null,
        int i => IntCellValue(i),
        double d => DoubleCellValue(d),
        String t when int.tryParse(t.trim()) != null =>
          IntCellValue(int.parse(t.trim())),
        _ => TextCellValue(v.toString()),
      };
}

/// Minutos como número: entero si es exacto, con 2 decimales si no.
/// Puede ser negativo (retraso Lj de un job que llega antes).
num _min(Duration d) {
  if (d.inMicroseconds % Duration.microsecondsPerMinute == 0) {
    return d.inMinutes;
  }
  return double.parse(
      (d.inMicroseconds / Duration.microsecondsPerMinute).toStringAsFixed(2));
}

/// Fracción 0..1 → porcentaje 0..100 con un decimal (como en la pestaña).
double _percent(double fraction) =>
    double.parse((fraction * 100).toStringAsFixed(1));

/// Mismo formato de fecha que las tablas de la página.
String _dmyHm(DateTime t) => '${_two(t.day)}/${_two(t.month)}/${t.year} '
    '${_two(t.hour)}:${_two(t.minute)}';

// ── Escritura ──────────────────────────────────────────────────────────────

/// Guarda [csv] como "<baseName>_<fecha_hora>.csv" en Descargas (o en
/// Documentos si el sistema no tiene Descargas).
Future<File> _writeCsv(String csv, String baseName, DateTime now) async {
  final File file = await _outputFile(baseName, now, 'csv');
  // \uFEFF es el BOM UTF-8: sin él Excel abre el archivo como ANSI y daña
  // las tildes.
  await file.writeAsString('\uFEFF$csv', encoding: utf8);
  return file;
}

/// "<baseName>_<fecha_hora>.<extension>" en Descargas (o en Documentos si
/// el sistema no tiene Descargas).
Future<File> _outputFile(String baseName, DateTime now, String extension) async {
  final Directory dir =
      await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
  final String stamp = '${now.year}${_two(now.month)}${_two(now.day)}_'
      '${_two(now.hour)}${_two(now.minute)}${_two(now.second)}';
  return File(
      '${dir.path}${Platform.pathSeparator}${baseName}_$stamp.$extension');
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
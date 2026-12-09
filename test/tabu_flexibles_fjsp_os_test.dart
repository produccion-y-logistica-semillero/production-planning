import 'dart:math';

import 'package:dartz/dartz.dart' show Tuple2;
import 'package:flutter/material.dart' show TimeOfDay;
import 'package:flutter_test/flutter_test.dart';
import 'package:production_planning/entities/tabu_objective.dart';
import 'package:production_planning/entities/tabu_params.dart';
import 'package:production_planning/entities/tabu_run_stats.dart';
import 'package:production_planning/services/algorithms/flexible_job_shop.dart';
import 'package:production_planning/services/algorithms/open_shop.dart';
import 'package:production_planning/services/scheduling/preemption_engine.dart';

final DateTime kStart = DateTime(2026, 11, 30, 8, 0);
const Tuple2<TimeOfDay, TimeOfDay> kShift =
    Tuple2(TimeOfDay(hour: 8, minute: 0), TimeOfDay(hour: 18, minute: 0));

const List<int> kMachinesPerStation = [2, 1, 3];

List<int> machinesOf(int s) =>
    [for (int k = 1; k <= kMachinesPerStation[s]; k++) (s + 1) * 10 + k];

List<int> get allMachines =>
    [for (int s = 0; s < kMachinesPerStation.length; s++) ...machinesOf(s)];

typedef Op = ({int taskId, int station, Map<int, Duration> durations});

typedef Job = ({
  int jobId,
  DateTime release,
  DateTime due,
  int priority,
  List<Op> ops,
});

List<Job> buildInstance(int seed, {int jobs = 8}) {
  final Random r = Random(seed);
  return [
    for (int j = 1; j <= jobs; j++)
      () {
        final List<int> stations = [0, 1, 2]..shuffle(r);
        final List<Op> ops = [
          for (final s in stations)
            () {
              final List<int> eligible = machinesOf(s)..shuffle(r);
              final int take = 1 + r.nextInt(eligible.length);
              return (
                taskId: j * 10 + s + 1,
                station: s,
                durations: {
                  for (final m in eligible.take(take))
                    m: Duration(minutes: 15 + r.nextInt(61)),
                },
              );
            }(),
        ];
        return (
          jobId: j,
          release: kStart.add(Duration(minutes: r.nextInt(4) * 15)),
          due: kStart.add(Duration(minutes: 90 + r.nextInt(420))),
          priority: 1 + r.nextInt(5),
          ops: ops,
        );
      }(),
  ];
}

TabuParams paramsFor(TabuObjective objective, {required bool randomStart}) =>
    TabuParams(
      maxIterations: 120,
      timeBudgetMs: 60000,
      seed: 7,
      randomStart: randomStart,
      objective: objective,
    );

typedef Done = ({
  int jobId,
  DateTime release,
  DateTime due,
  DateTime end,
  int weight
});

typedef Busy = ({int machineId, DateTime start, DateTime end});

int expectedValue(TabuObjective objective, List<Done> jobs, List<Busy> busy,
    {required int machineCount}) {
  Duration flow = Duration.zero;
  Duration tardiness = Duration.zero;
  Duration weighted = Duration.zero;
  Duration earliness = Duration.zero;
  int tardy = 0;
  int? lmax;
  DateTime last = kStart;
  for (final j in jobs) {
    flow += j.end.difference(j.release);
    if (j.end.isAfter(j.due)) {
      final Duration late = j.end.difference(j.due);
      tardiness += late;
      weighted += late * j.weight;
      tardy++;
    } else {
      earliness += j.due.difference(j.end);
    }
    final int lateness = j.end.difference(j.due).inMinutes;
    if (lmax == null || lateness > lmax) lmax = lateness;
    if (j.end.isAfter(last)) last = j.end;
  }
  final int busyMinutes = busy
      .fold<Duration>(Duration.zero, (sum, b) => sum + b.end.difference(b.start))
      .inMinutes;
  final int cmax = last.difference(kStart).inMinutes;
  return switch (objective) {
    TabuObjective.totalFlow => flow.inMinutes,
    TabuObjective.makespan => cmax,
    TabuObjective.totalTardiness => tardiness.inMinutes,
    TabuObjective.tardyJobs => tardy,
    TabuObjective.totalEarliness => earliness.inMinutes,
    TabuObjective.totalWeightedTardiness => weighted.inMinutes,
    TabuObjective.averageTardiness =>
      jobs.isEmpty ? 0 : (tardiness.inMinutes / jobs.length).round(),
    TabuObjective.maxLateness => lmax ?? 0,
    TabuObjective.idle => machineCount * cmax - busyMinutes,
  };
}

void expectNoMachineOverlap(List<Busy> busy, String where) {
  final Map<int, List<Busy>> byMachine = {};
  for (final b in busy) {
    byMachine.putIfAbsent(b.machineId, () => []).add(b);
  }
  byMachine.forEach((machine, list) {
    list.sort((a, b) => a.start.compareTo(b.start));
    for (int i = 1; i < list.length; i++) {
      expect(list[i].start.isBefore(list[i - 1].end), isFalse,
          reason: '$where: la máquina $machine tiene dos intervalos '
              'encimados (${list[i - 1].start}–${list[i - 1].end} y '
              '${list[i].start}–${list[i].end})');
    }
  });
}

void expectStats(TabuRunStats? stats, TabuObjective objective, int expected,
    String where) {
  expect(stats, isNotNull, reason: '$where: el TABU no dejó tabuStats');
  expect(stats!.objective, objective, reason: where);
  expect(stats.bestValue, expected,
      reason: '$where: bestValue (${stats.bestValue}) no coincide con el '
          'objetivo recalculado sobre el horario ($expected)');
  expect(stats.bestValue, lessThanOrEqualTo(stats.initialValue),
      reason: '$where: el TABU terminó peor (${stats.bestValue}) que su '
          'punto de partida (${stats.initialValue})');
}

List<Busy> busyOf(int machineId, List<ProcessingSegment> process,
        List<ProcessingSegment> setup) =>
    [
      for (final s in [...process, ...setup])
        (machineId: machineId, start: s.start, end: s.end),
    ];

FlexibleJobShop runFjsp(List<Job> instance, TabuParams params) =>
    FlexibleJobShop(
      kStart,
      kShift,
      [
        for (final j in instance)
          FlexibleJobInput(
            j.jobId,
            j.jobId,
            j.jobId,
            j.due,
            j.priority,
            j.release,
            [for (final op in j.ops) Tuple2(op.taskId, op.durations)],
          ),
      ],
      {for (final m in allMachines) m: kStart},
      'TABU',
      tabuParams: params,
    );

({List<Done> jobs, List<Busy> busy}) checkFjspSchedule(
    List<Job> instance, List<FlexibleJobOutput> output, String where) {
  expect(output.map((o) => o.jobId).toSet(),
      instance.map((j) => j.jobId).toSet(),
      reason: '$where: faltan o sobran jobs en el output');
  expect(output.length, instance.length,
      reason: '$where: hay jobs repetidos en el output');

  final List<Done> done = [];
  final List<Busy> busy = [];
  for (final out in output) {
    final Job job = instance.firstWhere((j) => j.jobId == out.jobId);
    DateTime? previousEnd;
    for (final op in job.ops) {
      final placed = out.scheduling[op.taskId];
      expect(placed, isNotNull,
          reason: '$where: el job ${job.jobId} no tiene la tarea ${op.taskId}');
      final int machine = placed!.value1;
      expect(op.durations.keys, contains(machine),
          reason: '$where: la tarea ${op.taskId} quedó en la máquina '
              '$machine, que no es elegible');
      final DateTime start = placed.value2.startDate;
      final DateTime end = placed.value2.endDate;
      expect(start.isBefore(job.release), isFalse,
          reason: '$where: el job ${job.jobId} arranca antes de estar '
              'disponible');
      if (previousEnd != null) {
        expect(start.isBefore(previousEnd), isFalse,
            reason: '$where: el job ${job.jobId} no respeta su ruta en la '
                'tarea ${op.taskId}');
      }
      previousEnd = end;
      busy.addAll(busyOf(machine, out.segmentsByTask[op.taskId] ?? const [],
          out.setupSegmentsByTask[op.taskId] ?? const []));
    }
    done.add((
      jobId: out.jobId,
      release: job.release,
      due: out.dueDate,
      end: out.endTime,
      weight: job.priority,
    ));
  }
  expectNoMachineOverlap(busy, where);
  return (jobs: done, busy: busy);
}

OpenShop runOs(List<Job> instance, TabuParams params) => OpenShop(
      kStart,
      kShift,
      [
        for (final j in instance)
          OpenShopInput(
            j.jobId,
            j.jobId,
            j.jobId,
            j.due,
            j.priority,
            j.release,
            [for (final op in j.ops) Tuple2(op.taskId, op.durations)],
          ),
      ],
      {for (final m in allMachines) m: kStart},
      'TABU',
      tabuParams: params,
    );

({List<Done> jobs, List<Busy> busy}) checkOsSchedule(
    List<Job> instance, List<OpenShopOutput> output, String where) {
  expect(output.map((o) => o.jobId).toSet(),
      instance.map((j) => j.jobId).toSet(),
      reason: '$where: faltan o sobran jobs en el output');
  expect(output.length, instance.length,
      reason: '$where: hay jobs repetidos en el output');

  final List<Done> done = [];
  final List<Busy> busy = [];
  for (final out in output) {
    final Job job = instance.firstWhere((j) => j.jobId == out.jobId);
    final List<({DateTime start, DateTime end})> ownOps = [];
    for (final op in job.ops) {
      final placed = out.scheduling[op.taskId];
      expect(placed, isNotNull,
          reason: '$where: el job ${job.jobId} no tiene la tarea ${op.taskId}');
      final int machine = placed!.value1;
      expect(op.durations.keys, contains(machine),
          reason: '$where: la tarea ${op.taskId} quedó en la máquina '
              '$machine, que no es elegible');
      expect(placed.value2.startDate.isBefore(job.release), isFalse,
          reason: '$where: el job ${job.jobId} arranca antes de estar '
              'disponible');
      ownOps.add((start: placed.value2.startDate, end: placed.value2.endDate));
      busy.addAll(busyOf(machine, out.segmentsByTask[op.taskId] ?? const [],
          out.setupSegmentsByTask[op.taskId] ?? const []));
    }
    ownOps.sort((a, b) => a.start.compareTo(b.start));
    for (int i = 1; i < ownOps.length; i++) {
      expect(ownOps[i].start.isBefore(ownOps[i - 1].end), isFalse,
          reason: '$where: el job ${job.jobId} está en dos máquinas a la vez');
    }
    done.add((
      jobId: out.jobId,
      release: job.release,
      due: out.dueDate,
      end: out.endTime,
      weight: job.priority,
    ));
  }
  expectNoMachineOverlap(busy, where);
  return (jobs: done, busy: busy);
}

void main() {
  const List<int> instanceSeeds = [1, 2];

  group('TABU Flexible Job Shop', () {
    for (final int seed in instanceSeeds) {
      for (final bool randomStart in [false, true]) {
        for (final TabuObjective objective in TabuObjective.values) {
          final String where = 'FJSP · instancia $seed · '
              '${randomStart ? 'aleatorio' : 'semillas'} · ${objective.label}';
          test(where, () {
            final List<Job> instance = buildInstance(seed);
            final TabuParams params =
                paramsFor(objective, randomStart: randomStart);

            final FlexibleJobShop a = runFjsp(instance, params);
            final r = checkFjspSchedule(instance, a.output, where);
            expectStats(
                a.tabuStats,
                objective,
                expectedValue(objective, r.jobs, r.busy,
                    machineCount: allMachines.length),
                where);

            final FlexibleJobShop b = runFjsp(instance, params);
            expect(b.tabuStats!.initialValue, a.tabuStats!.initialValue,
                reason: '$where: el valor inicial cambió entre corridas');
            expect(b.tabuStats!.bestValue, a.tabuStats!.bestValue,
                reason: '$where: el mejor valor cambió entre corridas');
            expect([for (final o in b.output) '${o.jobId}@${o.endTime}'],
                [for (final o in a.output) '${o.jobId}@${o.endTime}'],
                reason: '$where: el horario cambió entre corridas');
          });
        }
      }
    }
  });

  group('TABU Open Shop / Flexible Open Shop', () {
    for (final int seed in instanceSeeds) {
      for (final bool randomStart in [false, true]) {
        for (final TabuObjective objective in TabuObjective.values) {
          final String where = 'OS · instancia $seed · '
              '${randomStart ? 'aleatorio' : 'semillas'} · ${objective.label}';
          test(where, () {
            final List<Job> instance = buildInstance(seed);
            final TabuParams params =
                paramsFor(objective, randomStart: randomStart);

            final OpenShop a = runOs(instance, params);
            final r = checkOsSchedule(instance, a.output, where);
            expectStats(
                a.tabuStats,
                objective,
                expectedValue(objective, r.jobs, r.busy,
                    machineCount: allMachines.length),
                where);

            final OpenShop b = runOs(instance, params);
            expect(b.tabuStats!.initialValue, a.tabuStats!.initialValue,
                reason: '$where: el valor inicial cambió entre corridas');
            expect(b.tabuStats!.bestValue, a.tabuStats!.bestValue,
                reason: '$where: el mejor valor cambió entre corridas');
            expect([for (final o in b.output) '${o.jobId}@${o.endTime}'],
                [for (final o in a.output) '${o.jobId}@${o.endTime}'],
                reason: '$where: el horario cambió entre corridas');
          });
        }
      }
    }
  });
}
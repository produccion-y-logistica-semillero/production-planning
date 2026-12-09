import 'dart:math';

import 'package:dartz/dartz.dart' show Tuple2;
import 'package:flutter/material.dart' show TimeOfDay;
import 'package:flutter_test/flutter_test.dart';
import 'package:production_planning/entities/tabu_objective.dart';
import 'package:production_planning/entities/tabu_params.dart';
import 'package:production_planning/entities/tabu_run_stats.dart';
import 'package:production_planning/services/algorithms/flexible_flow_shop.dart';
import 'package:production_planning/services/algorithms/parallel_machine.dart';
import 'package:production_planning/services/scheduling/preemption_engine.dart';

final DateTime kStart = DateTime(2026, 11, 30, 8, 0);
const Tuple2<TimeOfDay, TimeOfDay> kShift =
    Tuple2(TimeOfDay(hour: 8, minute: 0), TimeOfDay(hour: 18, minute: 0));

TabuParams paramsFor(TabuObjective objective, {required bool randomStart}) =>
    TabuParams(
      maxIterations: 120,
      timeBudgetMs: 60000,
      seed: 7,
      randomStart: randomStart,
      objective: objective,
    );

typedef JobBase = ({int jobId, DateTime release, DateTime due, int priority});

JobBase randomJob(Random r, int jobId) => (
      jobId: jobId,
      release: kStart.add(Duration(minutes: r.nextInt(4) * 15)),
      due: kStart.add(Duration(minutes: 90 + r.nextInt(420))),
      priority: 1 + r.nextInt(5),
    );

Map<int, Duration> randomDurations(Random r, List<int> pool) {
  final List<int> shuffled = [...pool]..shuffle(r);
  final int take = 1 + r.nextInt(shuffled.length);
  return {
    for (final m in shuffled.take(take))
      m: Duration(minutes: 15 + r.nextInt(61)),
  };
}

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

const List<int> kPmMachines = [1, 2, 3];

typedef PmJob = ({JobBase base, Map<int, Duration> durations});

List<PmJob> buildPmInstance(int seed, {int jobs = 10}) {
  final Random r = Random(seed);
  return [
    for (int j = 1; j <= jobs; j++)
      (base: randomJob(r, j), durations: randomDurations(r, kPmMachines)),
  ];
}

ParallelMachine runPm(List<PmJob> instance, TabuParams params) =>
    ParallelMachine(
      kStart,
      kShift,
      [
        for (final j in instance)
          ParallelInput(j.base.jobId, j.base.due, j.base.priority,
              j.base.release, j.durations),
      ],
      {for (final m in kPmMachines) m: <Tuple2<DateTime, DateTime>>[]},
      'TABU',
      tabuParams: params,
    );

({List<Done> jobs, List<Busy> busy}) checkPmSchedule(
    List<PmJob> instance, List<ParallelOutput> output, String where) {
  expect(output.map((o) => o.jobId).toSet(),
      instance.map((j) => j.base.jobId).toSet(),
      reason: '$where: faltan o sobran jobs en el output');
  expect(output.length, instance.length,
      reason: '$where: hay jobs repetidos en el output');

  final List<Done> done = [];
  final List<Busy> busy = [];
  for (final out in output) {
    final PmJob job = instance.firstWhere((j) => j.base.jobId == out.jobId);
    expect(job.durations.keys, contains(out.machineId),
        reason: '$where: el job ${out.jobId} quedó en la máquina '
            '${out.machineId}, que no es elegible');
    expect(out.startDate.isBefore(job.base.release), isFalse,
        reason: '$where: el job ${out.jobId} arranca antes de estar '
            'disponible');
    busy.addAll(busyOf(out.machineId, out.segments, out.setupSegments));
    done.add((
      jobId: out.jobId,
      release: job.base.release,
      due: out.dueDate,
      end: out.endDate,
      weight: job.base.priority,
    ));
  }
  expectNoMachineOverlap(busy, where);
  return (jobs: done, busy: busy);
}

const List<int> kFfsMachinesPerStation = [2, 1, 3];

List<int> ffsMachinesOf(int s) =>
    [for (int k = 1; k <= kFfsMachinesPerStation[s]; k++) (s + 1) * 10 + k];

List<int> get ffsAllMachines => [
      for (int s = 0; s < kFfsMachinesPerStation.length; s++)
        ...ffsMachinesOf(s)
    ];

typedef FfsJob = ({JobBase base, List<Map<int, Duration>> stages});

List<FfsJob> buildFfsInstance(int seed, {int jobs = 8}) {
  final Random r = Random(seed);
  return [
    for (int j = 1; j <= jobs; j++)
      (
        base: randomJob(r, j),
        stages: [
          for (int s = 0; s < kFfsMachinesPerStation.length; s++)
            randomDurations(r, ffsMachinesOf(s)),
        ],
      ),
  ];
}

FlexibleFlowShop runFfs(List<FfsJob> instance, TabuParams params) =>
    FlexibleFlowShop(
      kStart,
      kShift,
      [
        for (final j in instance)
          FlexibleFlowInput(
            j.base.jobId,
            j.base.due,
            j.base.priority,
            j.base.release,
            [
              for (int s = 0; s < j.stages.length; s++)
                Tuple2(s + 1, j.stages[s]),
            ],
          ),
      ],
      {for (final m in ffsAllMachines) m: kStart},
      'TABU',
      tabuParams: params,
    );

({List<Done> jobs, List<Busy> busy}) checkFfsSchedule(
    List<FfsJob> instance, List<FlexibleFlowOutput> output, String where) {
  expect(output.map((o) => o.jobId).toSet(),
      instance.map((j) => j.base.jobId).toSet(),
      reason: '$where: faltan o sobran jobs en el output');
  expect(output.length, instance.length,
      reason: '$where: hay jobs repetidos en el output');

  final List<Done> done = [];
  final List<Busy> busy = [];
  for (final out in output) {
    final FfsJob job = instance.firstWhere((j) => j.base.jobId == out.jobId);
    DateTime? previousEnd;
    for (int s = 0; s < job.stages.length; s++) {
      final int stationId = s + 1;
      final placed = out.scheduling[stationId];
      expect(placed, isNotNull,
          reason: '$where: el job ${out.jobId} no pasó por la estación '
              '$stationId');
      final int machine = placed!.value1;
      expect(job.stages[s].keys, contains(machine),
          reason: '$where: el job ${out.jobId} quedó en la máquina $machine '
              'en la estación $stationId, que no es elegible');
      final DateTime start = placed.value2.startDate;
      expect(start.isBefore(job.base.release), isFalse,
          reason: '$where: el job ${out.jobId} arranca antes de estar '
              'disponible');
      if (previousEnd != null) {
        expect(start.isBefore(previousEnd), isFalse,
            reason: '$where: el job ${out.jobId} empieza la estación '
                '$stationId antes de terminar la anterior');
      }
      previousEnd = placed.value2.endDate;
      busy.addAll(busyOf(
          machine,
          out.segmentsByStation[stationId] ?? const [],
          out.setupSegmentsByStation[stationId] ?? const []));
    }
    done.add((
      jobId: out.jobId,
      release: job.base.release,
      due: out.dueDate,
      end: out.endTime,
      weight: job.base.priority,
    ));
  }
  expectNoMachineOverlap(busy, where);
  return (jobs: done, busy: busy);
}

void main() {
  const List<int> instanceSeeds = [1, 2];

  group('TABU Parallel Machines', () {
    for (final int seed in instanceSeeds) {
      for (final bool randomStart in [false, true]) {
        for (final TabuObjective objective in TabuObjective.values) {
          final String where = 'PM · instancia $seed · '
              '${randomStart ? 'aleatorio' : 'semillas'} · ${objective.label}';
          test(where, () {
            final List<PmJob> instance = buildPmInstance(seed);
            final TabuParams params =
                paramsFor(objective, randomStart: randomStart);

            final ParallelMachine a = runPm(instance, params);
            final r = checkPmSchedule(instance, a.output, where);
            expectStats(
                a.tabuStats,
                objective,
                expectedValue(objective, r.jobs, r.busy,
                    machineCount: kPmMachines.length),
                where);

            final ParallelMachine b = runPm(instance, params);
            expect(b.tabuStats!.initialValue, a.tabuStats!.initialValue,
                reason: '$where: el valor inicial cambió entre corridas');
            expect(b.tabuStats!.bestValue, a.tabuStats!.bestValue,
                reason: '$where: el mejor valor cambió entre corridas');
            expect(
                [for (final o in b.output) '${o.jobId}@${o.machineId}@${o.endDate}'],
                [for (final o in a.output) '${o.jobId}@${o.machineId}@${o.endDate}'],
                reason: '$where: el horario cambió entre corridas');
          });
        }
      }
    }
  });

  group('TABU Flexible Flow Shop', () {
    for (final int seed in instanceSeeds) {
      for (final bool randomStart in [false, true]) {
        for (final TabuObjective objective in TabuObjective.values) {
          final String where = 'FFS · instancia $seed · '
              '${randomStart ? 'aleatorio' : 'semillas'} · ${objective.label}';
          test(where, () {
            final List<FfsJob> instance = buildFfsInstance(seed);
            final TabuParams params =
                paramsFor(objective, randomStart: randomStart);

            final FlexibleFlowShop a = runFfs(instance, params);
            final r = checkFfsSchedule(instance, a.output, where);
            expectStats(
                a.tabuStats,
                objective,
                expectedValue(objective, r.jobs, r.busy,
                    machineCount: ffsAllMachines.length),
                where);

            final FlexibleFlowShop b = runFfs(instance, params);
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
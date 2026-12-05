import 'package:production_planning/entities/algorithm_params.dart';
import 'package:production_planning/entities/genetic_params.dart';
// lib/services/adapters/flow_shop_Adapter.dart
//
// buildMachineStateSetupMatrix / buildJobMachineStates (imported from
// shared/utils/task_time_utils.dart) build the sequence-dependent,
// state-based setup matrix directly from the order's persisted
// setupTimeMatrix (see OrderEntity / order_setup_matrix table).

import 'package:dartz/dartz.dart';
import 'package:flutter/foundation.dart';
import 'package:production_planning/dependency_injection.dart';
import 'package:production_planning/entities/machine_inactivity_entity.dart';
import 'package:production_planning/entities/metrics.dart';
import 'package:production_planning/entities/order_entity.dart';
import 'package:production_planning/entities/planning_machine_entity.dart';
import 'package:production_planning/entities/planning_task_entity.dart';
import 'package:production_planning/entities/tabu_objective.dart';
import 'package:production_planning/entities/tabu_params.dart';
import 'package:production_planning/entities/tabu_run_stats.dart';
import 'package:production_planning/repositories/interfaces/machine_repository.dart';
import 'package:production_planning/repositories/interfaces/order_repository.dart';
import 'package:production_planning/services/adapters/metrics.dart';
import 'package:production_planning/services/algorithms/flow_shop.dart';
import 'package:production_planning/services/scheduling/preemption_engine.dart';
import 'package:production_planning/shared/types/rnage.dart';
import '../../entities/machine_entity.dart';
import 'package:production_planning/services/environment_detection.dart';
import '../../shared/utils/task_time_utils.dart';
import 'package:production_planning/services/adapters/station_names.dart';

class FlowShopAdapter {
  final OrderRepository orderRepository;
  final MachineRepository machineRepository;

  FlowShopAdapter({
    required this.orderRepository,
    required this.machineRepository,
  });

  Future<Tuple2<List<PlanningMachineEntity>, Metrics>?> flowShopAdapter(
    int orderId,
    String rule, {
    AlgorithmParams params = const AlgorithmParams(),
  }) async {
    // ── 1. Load order ───────────────────────────────────────────────────────
    final responseOrder = await orderRepository.getFullOrder(orderId);
    OrderEntity? order = responseOrder.fold((f) => null, (or) => or);
    if (order == null) return null;

    // ── 2. Resolve machines ────────────────────────────────────────────────
    final List<int> machineTypeIds = order.orderJobs!
        .expand((job) => job.sequence!.tasks!.map((t) => t.machineTypeId))
        .toSet()
        .toList();
    final List<MachineEntity> machines = [];
    for (final typeId in machineTypeIds) {
      final machinesSpecific =
          await machineRepository.getAllMachinesFromType(typeId);
      final machineList = machinesSpecific.fold((_) => null, (m) => m);
      if (machineList == null || machineList.isEmpty) return null;
      machines.addAll(machineList);
    }

    // ── 3. Build setup data ────────────────────────────────────────────────
    final Map<int, Map<String, Map<String, int>>>? stateSetupMatrix =
        buildMachineStateSetupMatrix(machines, order.setupTimeMatrix);
    final Map<int, Map<int, String>> jobStates =
        buildJobMachineStates(order.orderJobs!, machines);
    final Map<int, String> initialMachineState =
        resolveMachineInitialStates(machines, order.machineInitialStates);

    // ── 4. Build FlowShopInput list ────────────────────────────────────────
    final List<FlowShopInput> inputJobs = [];
    for (final job in order.orderJobs!) {
      final Map<int, Duration> taskTimes = {};
      final List<Tuple2<int, int>> taskSequence = [];
      final Map<int, bool> interruptibleByTask = {};
      // Stations in the order the ARROWS give, not the order the tasks were
      // created in the route editor (which is the list order).
      for (final task in orderedTasks(job.sequence!)) {
        final machineOfTask =
            machines.firstWhere((m) => m.machineTypeId == task.machineTypeId);
        final explicit =
            getExplicitProcessingDuration(job, task.id!, machineOfTask);
        if (explicit != null) {
          taskTimes[task.id!] = explicit;
        } else if (machineOfTask.processingPercentage == 100 ||
            machineOfTask.processingPercentage <= 0) {
          taskTimes[task.id!] = task.processingUnits;
        } else {
          final ratio = machineOfTask.processingPercentage / 100.0;
          final scaledMillis =
              (task.processingUnits.inMilliseconds * ratio).round();
          taskTimes[task.id!] = Duration(milliseconds: scaledMillis);
        }
        taskSequence.add(Tuple2(task.id!, machineOfTask.id!));
        interruptibleByTask[task.id!] =
            resolveInterruptible(job, task, machineOfTask.id!);
      }
      inputJobs.add(FlowShopInput(
        job.jobId!,
        job.sequence!.id!,
        job.dueDate,
        job.priority,
        job.availableDate,
        taskSequence,
        taskTimes,
        interruptibleByTask: interruptibleByTask,
      ));
    }

    // ── 5. Initial machine availability ───────────────────────────────────
    final Map<int, DateTime> machinesAvailability = {
      for (final m in machines)
        if (m.id != null) m.id!: order.regDate,
    };

    // ── 6. Run algorithm ──────────────────────────────────────────────────
    // continueCapacity is interpreted as minutes of continuous processing
    // before a mandatory rest (see PreemptionEngine), not a job count.
    final Map<int, List<MachineInactivityEntity>> machineInactivitiesMap = {};
    final Map<int, int> machineContinueCapacityMap = {};
    final Map<int, Duration?> machineRestTimeMap = {};
    for (final m in machines) {
      if (m.id == null) continue;
      machineInactivitiesMap[m.id!] = m.scheduledInactivities;
      final restPolicy = machineRestPolicy(m);
      machineContinueCapacityMap[m.id!] = restPolicy.capacityMinutes;
      machineRestTimeMap[m.id!] = restPolicy.rest;
    }

    final TabuParams effectiveTabuParams = params.tabu ?? const TabuParams();

    // El algoritmo corre en un isolate, igual que en OpenShopAdapter y
    // FlexibleJobShopAdapter: el payload lleva solo tipos primitivos,
    // compute(flowShopSchedule, ...) lo programa y la salida se reconstruye
    // aquí. Así el TABU y el genético no congelan la interfaz mientras buscan.
    final payload = <String, dynamic>{
      'startDate': order.regDate.millisecondsSinceEpoch,
      'workingStartHour': START_SCHEDULE.hour,
      'workingStartMinute': START_SCHEDULE.minute,
      'workingEndHour': END_SCHEDULE.hour,
      'workingEndMinute': END_SCHEDULE.minute,
      'rule': rule.toUpperCase(),
      'inputJobs': inputJobs.map((job) {
        return {
          'jobId': job.jobId,
          'sequenceId': job.sequenceId,
          'dueDate': job.dueDate.millisecondsSinceEpoch,
          'priority': job.priority,
          'availableDate': job.availableDate.millisecondsSinceEpoch,
          'taskSequence': job.taskSequence
              .map((task) => {'taskId': task.value1, 'machineId': task.value2})
              .toList(),
          'taskTimes': job.taskTimesInMachines.map(
              (taskId, duration) => MapEntry(taskId, duration.inMilliseconds)),
          'interruptibleByTask': job.interruptibleByTask,
        };
      }).toList(),
      'machinesAvailability': machinesAvailability.map((machineId, date) =>
          MapEntry(machineId, date.millisecondsSinceEpoch)),
      'machineInactivities':
          machineInactivitiesMap.map((machineId, inactivities) {
        return MapEntry(
            machineId,
            inactivities.map((inactivity) {
              return {
                'machineId': inactivity.machineId,
                'name': inactivity.name,
                'weekdays': inactivity.weekdays.map((wd) => wd.index).toList(),
                'startTimeMinutes': inactivity.startTime.inMinutes,
                'durationMinutes': inactivity.duration.inMinutes,
              };
            }).toList());
      }),
      'machineContinueCapacity': machineContinueCapacityMap,
      'machineRestTime': machineRestTimeMap.map((machineId, duration) =>
          MapEntry(machineId, duration?.inMilliseconds)),
      'stateSetupMatrix': stateSetupMatrix,
      'jobStates': jobStates,
      'initialMachineState': initialMachineState,
      'geneticParams': (params.genetic ?? const GeneticParams()).toMap(),
      'userSequence': params.userSequence,
      // TabuParams en primitivos, como el resto del payload del isolate.
      'tabuParams': {
        'maxIterations': effectiveTabuParams.maxIterations,
        'intraAttempts': effectiveTabuParams.intraAttempts,
        'interJobSamples': effectiveTabuParams.interJobSamples,
        'maxDestinations': effectiveTabuParams.maxDestinations,
        'timeBudgetMs': effectiveTabuParams.timeBudgetMs,
        'seed': effectiveTabuParams.seed,
        'randomStart': effectiveTabuParams.randomStart,
        'objective': effectiveTabuParams.objective.name,
      },
    };

    List<Map<String, dynamic>> rawOutput;
    TabuRunStats? tabuStats;
    try {
      final Map<String, dynamic> rawResult =
          await compute(flowShopSchedule, payload);
      rawOutput = (rawResult['output'] as List).cast<Map<String, dynamic>>();
      final rawStats = rawResult['tabuStats'] as Map<dynamic, dynamic>?;
      tabuStats = rawStats == null
          ? null
          : TabuRunStats(
              iterations: rawStats['iterations'] as int,
              maxIterations: rawStats['maxIterations'] as int,
              elapsedMs: rawStats['elapsedMs'] as int,
              timeBudgetMs: rawStats['timeBudgetMs'] as int,
              objective:
                  TabuObjective.values.byName(rawStats['objective'] as String),
              initialValue: rawStats['initialValue'] as int,
              bestValue: rawStats['bestValue'] as int,
              stoppedByTime: rawStats['stoppedByTime'] as bool,
            );
    } on SchedulingHorizonException {
      // Pasa intacta a OrdersService.scheduleOrder, que le muestra al
      // usuario por qué la orden no se puede planificar.
      rethrow;
    } catch (error, stack) {
      print('FlowShopAdapter.flowShopAdapter compute error: $error');
      print(stack.toString());
      return null;
    }

    List<ProcessingSegment> segmentsFrom(dynamic raw) =>
        (raw as List<dynamic>).map((segData) {
          final segMap = Map<String, dynamic>.from(segData as Map);
          return ProcessingSegment(
            DateTime.fromMillisecondsSinceEpoch(segMap['start'] as int),
            DateTime.fromMillisecondsSinceEpoch(segMap['end'] as int),
          );
        }).toList();

    final List<FlowShopOutput> output = rawOutput.map((out) {
      final machinesScheduling =
          (out['machinesScheduling'] as Map<dynamic, dynamic>)
              .map((key, value) {
        final entry = Map<String, dynamic>.from(value as Map);
        return MapEntry(
          int.parse(key as String),
          Tuple2(
            entry['taskId'] as int,
            Range(
              DateTime.fromMillisecondsSinceEpoch(entry['start'] as int),
              DateTime.fromMillisecondsSinceEpoch(entry['end'] as int),
            ),
          ),
        );
      });
      return FlowShopOutput(
        out['jobId'] as int,
        DateTime.fromMillisecondsSinceEpoch(out['startDate'] as int),
        DateTime.fromMillisecondsSinceEpoch(out['dueDate'] as int),
        DateTime.fromMillisecondsSinceEpoch(out['endTime'] as int),
        machinesScheduling,
        segmentsByMachine: (out['segmentsByMachine'] as Map<dynamic, dynamic>)
            .map((key, value) =>
                MapEntry(int.parse(key as String), segmentsFrom(value))),
        setupSegmentsByMachine:
            (out['setupSegmentsByMachine'] as Map<dynamic, dynamic>).map(
                (key, value) =>
                    MapEntry(int.parse(key as String), segmentsFrom(value))),
      );
    }).toList();

    // ── 7. Build PlanningMachineEntity list ────────────────────────────────
    final stations = await stationNamesById(
        machineRepository, machines.map((m) => m.machineTypeId));
    final List<PlanningMachineEntity> planningMachines = [
      for (final m in machines)
        if (m.id != null)
          PlanningMachineEntity(
            m.id!,
            m.name,
            [],
            scheduledInactivities: m.scheduledInactivities,
            stationName: stations[m.machineTypeId],
          ),
    ];

    for (final out in output) {
      int i = 0;
      final job =
          order.orderJobs!.firstWhere((j) => j.jobId == out.jobId);
      final jobSequence = job.sequence!;
      final jobName = job.jobName ?? 'Job ${out.jobId}';

      for (final machineScheduling in out.machinesScheduling.entries) {
        final planningMachineEntity = planningMachines
            .firstWhere((pm) => pm.machineId == machineScheduling.key);
        final taskStart = machineScheduling.value.value2.startDate;
        final taskEnd = machineScheduling.value.value2.endDate;
        planningMachineEntity.tasks.add(PlanningTaskEntity(
          sequenceId: jobSequence.id!,
          sequenceName: jobSequence.name,
          displayName: jobName,
          taskId: machineScheduling.value.value1,
          numberProcess: i++,
          startDate: taskStart,
          endDate: taskEnd,
          retarded: out.dueDate.isBefore(out.endTime),
          orderId: orderId,
          jobId: out.jobId,
          machineName: planningMachineEntity.machineName,
          segments: out.segmentsByMachine[machineScheduling.key],
          setupSegments:
              out.setupSegmentsByMachine[machineScheduling.key] ?? const [],
        ));
      }
    }

    // ── 8. Metrics ────────────────────────────────────────────────────────
    final jobsDates = output.map((out) {
      final job = order.orderJobs!.firstWhere((j) => j.jobId == out.jobId);
      return Tuple5(out.jobId, job.availableDate, out.endTime, out.dueDate,
          job.priority);
    }).toList();

    return Tuple2(
        planningMachines,
        getMetricts(planningMachines, jobsDates, tabuStats: tabuStats));
  }
}
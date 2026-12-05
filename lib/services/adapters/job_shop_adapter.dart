import 'package:production_planning/entities/algorithm_params.dart';
import 'package:production_planning/entities/genetic_params.dart';
import 'package:dartz/dartz.dart';
import 'package:flutter/foundation.dart';
import 'package:production_planning/dependency_injection.dart';
import 'package:production_planning/entities/machine_entity.dart';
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
import 'package:production_planning/services/algorithms/flexible_job_shop.dart';
import 'package:production_planning/services/scheduling/preemption_engine.dart';
import 'package:production_planning/shared/types/rnage.dart';
import '../../shared/utils/task_time_utils.dart';
import 'package:production_planning/services/adapters/station_names.dart';

class JobShopAdapter {
  final OrderRepository orderRepository;
  final MachineRepository machineRepository;

  JobShopAdapter({
    required this.orderRepository,
    required this.machineRepository,
  });

  Future<Tuple2<List<PlanningMachineEntity>, Metrics>?> jobShopAdapter(
      int orderId, String rule,
      {AlgorithmParams params = const AlgorithmParams()}) async {
    final responseOrder = await orderRepository.getFullOrder(orderId);
    OrderEntity? order = responseOrder.fold((f) => null, (o) => o);
    if (order == null || order.orderJobs == null) return null;

    // Collect all machines used by tasks (one machine per type expected)
    final List<int> machineTypeIds = order.orderJobs!
        .expand((job) => job.sequence!.tasks!.map((t) => t.machineTypeId))
        .toSet()
        .toList();

    final List<MachineEntity> machines = [];
    for (final typeId in machineTypeIds) {
      final resp = await machineRepository.getAllMachinesFromType(typeId);
      final machineList = resp.fold((_) => null, (m) => m);
      if (machineList == null || machineList.isEmpty) return null;
      // Expecting exactly one machine per type for JOB SHOP; take the first
      machines.add(machineList.first);
    }

    // Build inputJobs and jobRoutes
    final List<FlexibleJobInput> inputJobs = [];

    for (final job in order.orderJobs!) {
      final sequence = job.sequence!;
      final List<Tuple2<int, Map<int, Duration>>> taskSequence = [];
      final Map<int, bool> interruptibleByTask = {};
      for (final task in sequence.tasks!) {
        final Map<int, Duration> machineDurations = {};
        final machine =
            machines.firstWhere((m) => m.machineTypeId == task.machineTypeId);

        final explicit = getExplicitProcessingDuration(job, task.id!, machine);
        if (explicit != null) {
          machineDurations[machine.id!] = explicit;
        } else {
          if (machine.processingPercentage == 100 ||
              machine.processingPercentage <= 0) {
            machineDurations[machine.id!] = task.processingUnits;
          } else {
            final ratio = machine.processingPercentage / 100.0;
            final scaledMillis =
                (task.processingUnits.inMilliseconds * ratio).round();
            machineDurations[machine.id!] =
                Duration(milliseconds: scaledMillis);
          }
        }
        taskSequence.add(Tuple2(task.id!, machineDurations));
        interruptibleByTask[task.id!] =
            resolveInterruptible(job, task, machine.id!);
      }

      inputJobs.add(FlexibleJobInput(
        job.jobId!,
        job.jobId!,
        job.sequence!.id!,
        job.dueDate,
        job.priority,
        job.availableDate,
        taskSequence,
        dependencies: job.sequence!.dependencies ?? [],
        interruptibleByTask: interruptibleByTask,
      ));
    }

    // Create initial availability for machines
    final Map<int, DateTime> machinesAvailability = {};
    for (final machine in machines) {
      machinesAvailability[machine.id!] = order.regDate;
    }

    // Setup inactivities, resting, and capacity
    final Map<int, List<MachineInactivityEntity>> machineInactivitiesMap = {};
    final Map<int, int> machineContinueCapacityMap = {};
    final Map<int, Duration?> machineRestTimeMap = {};
    for (final machine in machines) {
      machineInactivitiesMap[machine.id!] = machine.scheduledInactivities;
      final restPolicy = machineRestPolicy(machine);
      machineContinueCapacityMap[machine.id!] = restPolicy.capacityMinutes;
      machineRestTimeMap[machine.id!] = restPolicy.rest;
    }

    final Map<int, Map<String, Map<String, int>>>? stateSetupMatrix =
        buildMachineStateSetupMatrix(machines, order.setupTimeMatrix);
    final Map<int, Map<int, String>> jobStates =
        buildJobMachineStates(order.orderJobs!, machines);
    final Map<int, String> initialMachineState =
        resolveMachineInitialStates(machines, order.machineInitialStates);

    // El algoritmo corre en un isolate, igual que en FlexibleJobShopAdapter
    // y OpenShopAdapter: mismo payload, mismo compute(flexibleJobShopSchedule,
    // ...) y misma reconstrucción de la salida. Así el TABU no congela la
    // interfaz mientras busca (puede tardar hasta timeBudgetMs).
    final TabuParams effectiveTabuParams = params.tabu ?? const TabuParams();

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
          'dbJobId': job.dbJobId,
          'sequenceId': job.sequenceId,
          'dueDate': job.dueDate.millisecondsSinceEpoch,
          'priority': job.priority,
          'availableDate': job.availableDate.millisecondsSinceEpoch,
          'taskSequence': job.taskSequence.map((task) {
            return {
              'taskId': task.value1,
              'machineDurations': task.value2.map((machineId, duration) =>
                  MapEntry(machineId, duration.inMilliseconds)),
              'interruptible': job.isTaskInterruptible(task.value1),
            };
          }).toList(),
          'dependencies': job.dependencies
              .map((dep) => {
                    'predecessor_id': dep.predecessor_id,
                    'successor_id': dep.successor_id,
                    'sequenceId': dep.sequenceId,
                  })
              .toList(),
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
      'machineSequences': params.machineSequences,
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
          await compute(flexibleJobShopSchedule, payload);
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
      print(
          'JobShopAdapter.jobShopAdapter compute error: ${error.toString()}');
      print(stack.toString());
      return null;
    }

    final List<FlexibleJobOutput> output = rawOutput.map((out) {
      final schedulingMap =
          (out['scheduling'] as Map<dynamic, dynamic>).map((key, value) {
        final entry = Map<String, dynamic>.from(value as Map);
        return MapEntry(
          int.parse(key as String),
          Tuple2(
            entry['machineId'] as int,
            Range(
              DateTime.fromMillisecondsSinceEpoch(entry['start'] as int),
              DateTime.fromMillisecondsSinceEpoch(entry['end'] as int),
            ),
          ),
        );
      });
      final segmentsByTask =
          (out['segmentsByTask'] as Map<dynamic, dynamic>?)?.map((key, value) {
        final segs = (value as List<dynamic>).map((segData) {
          final segMap = Map<String, dynamic>.from(segData as Map);
          return ProcessingSegment(
            DateTime.fromMillisecondsSinceEpoch(segMap['start'] as int),
            DateTime.fromMillisecondsSinceEpoch(segMap['end'] as int),
          );
        }).toList();
        return MapEntry(int.parse(key as String), segs);
      });
      final setupSegmentsByTask =
          (out['setupSegmentsByTask'] as Map<dynamic, dynamic>?)
              ?.map((key, value) {
        final segs = (value as List<dynamic>).map((segData) {
          final segMap = Map<String, dynamic>.from(segData as Map);
          return ProcessingSegment(
            DateTime.fromMillisecondsSinceEpoch(segMap['start'] as int),
            DateTime.fromMillisecondsSinceEpoch(segMap['end'] as int),
          );
        }).toList();
        return MapEntry(int.parse(key as String), segs);
      });
      return FlexibleJobOutput(
        out['jobId'] as int,
        out['dbJobId'] as int,
        DateTime.fromMillisecondsSinceEpoch(out['dueDate'] as int),
        DateTime.fromMillisecondsSinceEpoch(out['startDate'] as int),
        DateTime.fromMillisecondsSinceEpoch(out['endTime'] as int),
        schedulingMap,
        segmentsByTask: segmentsByTask,
        setupSegmentsByTask: setupSegmentsByTask ?? const {},
      );
    }).toList();

    // Transform output into PlanningMachineEntity
    final stations = await stationNamesById(
        machineRepository, machines.map((m) => m.machineTypeId));
    final List<PlanningMachineEntity> planningMachines = [];
    for (final machine in machines) {
      planningMachines.add(PlanningMachineEntity(
        machine.id!,
        machine.name,
        [],
        scheduledInactivities: machine.scheduledInactivities,
        stationName: stations[machine.machineTypeId],
      ));
    }

    for (final out in output) {
      final job = order.orderJobs!.firstWhere((j) => j.jobId == out.dbJobId);
      final sequence = job.sequence!;

      for (final taskEntry in out.scheduling.entries) {
        final taskId = taskEntry.key;
        final machineId = taskEntry.value.value1;
        final timeRange = taskEntry.value.value2;

        final task = sequence.tasks!.firstWhere((t) => t.id == taskId);

        final jobName = job.jobName ?? 'Job ${out.dbJobId}';

        final planningTask = PlanningTaskEntity(
          sequenceId: sequence.id!,
          sequenceName: sequence.name,
          displayName: jobName,
          taskId: task.id!,
          numberProcess: taskId,
          startDate: timeRange.start,
          endDate: timeRange.end,
          retarded: out.dueDate.isBefore(timeRange.end),
          jobId: job.jobId!,
          orderId: orderId,
          machineName: machines.firstWhere((m) => m.id == machineId).name,
          segments: out.segmentsByTask[taskId],
          setupSegments: out.setupSegmentsByTask[taskId] ?? const [],
        );

        final planningMachine =
            planningMachines.firstWhere((m) => m.machineId == machineId);
        planningMachine.tasks.add(planningTask);
      }
    }

    // Calculate metrics
    final List<Tuple5<int, DateTime, DateTime, DateTime, int>> jobsDates = [];
    for (final out in output) {
      final job = order.orderJobs!.firstWhere((j) => j.jobId == out.dbJobId);
      jobsDates.add(Tuple5(
          out.dbJobId, job.availableDate, out.endTime, out.dueDate, job.priority));
    }

    final metrics = getMetricts(planningMachines, jobsDates,
        tabuStats: tabuStats);
    return Tuple2(planningMachines, metrics);
  }
}
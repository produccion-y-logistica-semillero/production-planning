import 'package:production_planning/entities/algorithm_params.dart';
import 'package:production_planning/entities/genetic_params.dart';
// lib/services/adapters/flexible_flow_shop_adapter.dart
//
// buildMachineStateSetupMatrix / buildJobMachineStates (imported from
// shared/utils/task_time_utils.dart) build the sequence-dependent,
// state-based setup matrix directly from the order's persisted
// setupTimeMatrix (see OrderEntity / order_setup_matrix table).

import 'package:dartz/dartz.dart';
import 'package:production_planning/dependency_injection.dart';
import 'package:production_planning/entities/machine_entity.dart';
import 'package:production_planning/entities/machine_inactivity_entity.dart';
import 'package:production_planning/entities/metrics.dart';
import 'package:production_planning/entities/order_entity.dart';
import 'package:production_planning/entities/planning_machine_entity.dart';
import 'package:production_planning/entities/planning_task_entity.dart';
import 'package:production_planning/entities/tabu_params.dart';
import 'package:production_planning/entities/tabu_run_stats.dart';
import 'package:production_planning/repositories/interfaces/machine_repository.dart';
import 'package:production_planning/repositories/interfaces/order_repository.dart';
import 'package:production_planning/services/adapters/metrics.dart';
import 'package:production_planning/services/algorithms/flexible_flow_shop.dart';
import 'package:production_planning/services/environment_detection.dart';
import '../../shared/utils/task_time_utils.dart';
import 'package:production_planning/services/adapters/station_names.dart';
// Para correr el algoritmo en otro isolate (compute).
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart' show TimeOfDay;

/// Lo que necesita el isolate para correr FlexibleFlowShop. Solo datos (entidades,
/// mapas y parámetros): compute los copia al otro isolate. Nada de
/// repositorios ni del adapter, que no se pueden enviar.
class _FlexibleFlowShopRun {
  final DateTime startDate;
  final Tuple2<TimeOfDay, TimeOfDay> workingSchedule;
  final List<FlexibleFlowInput> inputJobs;
  final Map<int, DateTime> machinesAvailability;
  final String rule;
  final Map<int, Map<String, Map<String, int>>>? stateSetupMatrix;
  final Map<int, Map<int, String>>? jobStates;
  final Map<int, String> initialMachineState;
  final Map<int, List<MachineInactivityEntity>> machineInactivities;
  final Map<int, int> machineContinueCapacity;
  final Map<int, Duration?> machineRestTime;
  final GeneticParams geneticParams;
  final List<int>? userSequence;
  final TabuParams tabuParams;

  const _FlexibleFlowShopRun({
    required this.startDate,
    required this.workingSchedule,
    required this.inputJobs,
    required this.machinesAvailability,
    required this.rule,
    required this.stateSetupMatrix,
    required this.jobStates,
    required this.initialMachineState,
    required this.machineInactivities,
    required this.machineContinueCapacity,
    required this.machineRestTime,
    required this.geneticParams,
    required this.userSequence,
    required this.tabuParams,
  });
}

/// Corre en el isolate: FlexibleFlowShop planifica en su constructor. Devuelve solo
/// lo que el adapter lee después.
({List<FlexibleFlowOutput> output, TabuRunStats? tabuStats})
    _runFlexibleFlowShop(_FlexibleFlowShopRun run) {
  final FlexibleFlowShop flexible = FlexibleFlowShop(
    run.startDate,
    run.workingSchedule,
    run.inputJobs,
    run.machinesAvailability,
    run.rule,
    stateSetupMatrix: run.stateSetupMatrix,
    jobStates: run.jobStates,
    initialMachineState: run.initialMachineState,
    machineInactivities: run.machineInactivities,
    machineContinueCapacity: run.machineContinueCapacity,
    machineRestTime: run.machineRestTime,
    geneticParams: run.geneticParams,
    userSequence: run.userSequence,
    tabuParams: run.tabuParams,
  );
  return (output: flexible.output, tabuStats: flexible.tabuStats);
}

class FlexibleFlowShopAdapter {
  final OrderRepository orderRepository;
  final MachineRepository machineRepository;

  FlexibleFlowShopAdapter({
    required this.orderRepository,
    required this.machineRepository,
  });

  int toInt(dynamic value) {
    if (value is int) return value;
    if (value is double) return value.toInt();
    if (value is String) return int.tryParse(value) ?? 0;
    return 0;
  }

  Future<Tuple2<List<PlanningMachineEntity>, Metrics>?> flexibleFlowShopAdapter(
      int orderId, String rule,
      {AlgorithmParams params = const AlgorithmParams()}) async {
    // ── 1. Load order ───────────────────────────────────────────────────────
    final responseOrder = await orderRepository.getFullOrder(orderId);
    OrderEntity? order = responseOrder.fold((f) => null, (o) => o);
    if (order == null || order.orderJobs == null) return null;

    // ── 2. Resolve machines ────────────────────────────────────────────────
    final List<int> machineTypeIds = order.orderJobs!
        .expand((job) => job.sequence!.tasks!.map((t) => t.machineTypeId))
        .toSet()
        .toList();
    final List<MachineEntity> machines = [];
    for (final typeId in machineTypeIds) {
      final responseMachines =
          await machineRepository.getAllMachinesFromType(typeId);
      final machineList = responseMachines.fold((_) => null, (m) => m);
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

    // ── 4. Build FlexibleFlowInput list ───────────────────────────────────
    final List<FlexibleFlowInput> inputJobs = [];
    for (final job in order.orderJobs!) {
      final List<Tuple2<int, Map<int, Duration>>> taskSequence = [];
      final Map<int, bool> interruptibleByTask = {};
      // Stations in the order the ARROWS give, not the order the tasks were
      // created in the route editor (which is the list order).
      for (final task in orderedTasks(job.sequence!)) {
        final Map<int, Duration> machineDurations = {};
        for (final machine
            in machines.where((m) => m.machineTypeId == task.machineTypeId)) {
          final explicit =
              getExplicitProcessingDuration(job, task.id!, machine);
          if (explicit != null) {
            machineDurations[machine.id!] = explicit;
          } else if (machine.processingPercentage == 100 ||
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
        // A stage can have several candidate machines; use the first
        // candidate's preemption-matrix override if one applies, falling
        // back to the task's own default.
        interruptibleByTask[task.id!] = machineDurations.keys.isEmpty
            ? task.allowPreemption
            : resolveInterruptible(job, task, machineDurations.keys.first);
      }
      inputJobs.add(FlexibleFlowInput(
        job.jobId!,
        job.dueDate,
        job.priority,
        job.availableDate,
        taskSequence,
        interruptibleByTask: interruptibleByTask,
      ));
    }

    // ── 5. Initial machine availability ───────────────────────────────────
    final Map<int, DateTime> machinesAvailability = {
      for (final machine in machines) machine.id!: order.regDate,
    };

    // ── 6. Run algorithm ──────────────────────────────────────────────────
    // continueCapacity is interpreted as minutes of continuous processing
    // before a mandatory rest (see PreemptionEngine), not a job count.
    final Map<int, List<MachineInactivityEntity>> machineInactivitiesMap = {};
    final Map<int, int> machineContinueCapacityMap = {};
    final Map<int, Duration?> machineRestTimeMap = {};
    for (final machine in machines) {
      machineInactivitiesMap[machine.id!] = machine.scheduledInactivities;
      final restPolicy = machineRestPolicy(machine);
      machineContinueCapacityMap[machine.id!] = restPolicy.capacityMinutes;
      machineRestTimeMap[machine.id!] = restPolicy.rest;
    }

    List<FlexibleFlowOutput> output;
    TabuRunStats? tabuStats;
    try {
      // En otro isolate (compute), como Flow Shop y Open Shop: la app no se
      // congela mientras planifica (el TABU puede usar todo su presupuesto de
      // tiempo). El turno se arma AQUÍ: START_SCHEDULE y END_SCHEDULE son
      // globales que main.dart ajusta al arrancar, y en el isolate nuevo
      // volverían a su valor inicial (8:00–17:00).
      final run = await compute(
        _runFlexibleFlowShop,
        _FlexibleFlowShopRun(
          startDate: order.regDate,
          workingSchedule: Tuple2(START_SCHEDULE, END_SCHEDULE),
          inputJobs: inputJobs,
          machinesAvailability: machinesAvailability,
          rule: rule.toUpperCase(),
          stateSetupMatrix: stateSetupMatrix,
          jobStates: jobStates,
          initialMachineState: initialMachineState,
          machineInactivities: machineInactivitiesMap,
          machineContinueCapacity: machineContinueCapacityMap,
          machineRestTime: machineRestTimeMap,
          geneticParams: params.genetic ?? const GeneticParams(),
          userSequence: params.userSequence,
          tabuParams: params.tabu ?? const TabuParams(),
        ),
      );
      output = run.output;
      tabuStats = run.tabuStats;
    } catch (error, stack) {
      print('FlexibleFlowShopAdapter error: $error');
      print(stack.toString());
      return null;
    }

    // ── 7. Build PlanningMachineEntity list ────────────────────────────────
    final stations = await stationNamesById(
        machineRepository, machines.map((m) => m.machineTypeId));
    final List<PlanningMachineEntity> planningMachines = [
      for (final machine in machines)
        PlanningMachineEntity(
          machine.id!,
          machine.name,
          [],
          scheduledInactivities: machine.scheduledInactivities,
          stationName: stations[machine.machineTypeId],
        ),
    ];

    for (final out in output) {
      final job = order.orderJobs!.firstWhere((j) => j.jobId == out.jobId);
      final sequence = job.sequence!;
      final jobName = job.jobName ?? 'Job ${out.jobId}';

      for (final taskEntry in out.scheduling.entries) {
        final taskId = taskEntry.key;
        final machineId = taskEntry.value.value1;
        final timeRange = taskEntry.value.value2;
        final task = sequence.tasks!.firstWhere((t) => t.id == taskId);

        final planningTask = PlanningTaskEntity(
          sequenceId: sequence.id!,
          sequenceName: sequence.name,
          displayName: jobName,
          taskId: task.id!,
          numberProcess: taskId,
          startDate: timeRange.startDate,
          endDate: timeRange.endDate,
          retarded: out.dueDate.isBefore(timeRange.endDate),
          jobId: job.jobId!,
          orderId: orderId,
          machineName: machines.firstWhere((m) => m.id == machineId).name,
          segments: out.segmentsByStation[taskId],
          setupSegments: out.setupSegmentsByStation[taskId] ?? const [],
        );

        planningMachines
            .firstWhere((m) => m.machineId == machineId)
            .tasks
            .add(planningTask);
      }
    }

    // ── 8. Metrics ────────────────────────────────────────────────────────
    final jobsDates = output.map((out) {
      final job = order.orderJobs!.firstWhere((j) => j.jobId == out.jobId);
      return Tuple5(
          out.jobId, job.availableDate, out.endTime, out.dueDate,
          job.priority);
    }).toList();

    return Tuple2(planningMachines,
        getMetricts(planningMachines, jobsDates, tabuStats: tabuStats));
  }
}
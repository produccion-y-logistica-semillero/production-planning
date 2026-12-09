import 'package:production_planning/entities/algorithm_params.dart';
import 'package:production_planning/entities/genetic_params.dart';
import 'package:dartz/dartz.dart';
import 'package:production_planning/dependency_injection.dart';
import 'package:production_planning/entities/machine_inactivity_entity.dart';
import 'package:production_planning/entities/metrics.dart';
import 'package:production_planning/entities/order_entity.dart';
import 'package:production_planning/entities/planning_machine_entity.dart';
import 'package:production_planning/entities/planning_task_entity.dart';
import 'package:production_planning/services/algorithms/parallel_machine.dart';
import 'package:production_planning/repositories/interfaces/machine_repository.dart';
import 'package:production_planning/repositories/interfaces/order_repository.dart';
import 'package:production_planning/services/adapters/metrics.dart';
import '../../entities/job_entity.dart';
import '../../entities/machine_entity.dart';
import '../../shared/utils/task_time_utils.dart';
import 'package:production_planning/entities/tabu_params.dart';
import 'package:production_planning/services/adapters/station_names.dart';
// Para correr el algoritmo en otro isolate (compute).
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart' show TimeOfDay;
import 'package:production_planning/entities/tabu_run_stats.dart';

/// Lo que necesita el isolate para correr ParallelMachine. Solo datos (entidades,
/// mapas y parámetros): compute los copia al otro isolate. Nada de
/// repositorios ni del adapter, que no se pueden enviar.
class _ParallelMachineRun {
  final DateTime startDate;
  final Tuple2<TimeOfDay, TimeOfDay> workingSchedule;
  final List<ParallelInput> inputJobs;
  final Map<int, List<Tuple2<DateTime, DateTime>>> machineSlots;
  final String rule;
  final Map<int, Map<String, Map<String, int>>>? stateSetupMatrix;
  final Map<int, String> initialMachineState;
  final Map<int, List<MachineInactivityEntity>> machineInactivities;
  final Map<int, int> machineContinueCapacity;
  final Map<int, Duration?> machineRestTime;
  final TabuParams tabuParams;
  final GeneticParams geneticParams;
  final List<int>? userSequence;

  const _ParallelMachineRun({
    required this.startDate,
    required this.workingSchedule,
    required this.inputJobs,
    required this.machineSlots,
    required this.rule,
    required this.stateSetupMatrix,
    required this.initialMachineState,
    required this.machineInactivities,
    required this.machineContinueCapacity,
    required this.machineRestTime,
    required this.tabuParams,
    required this.geneticParams,
    required this.userSequence,
  });
}

/// Corre en el isolate: ParallelMachine planifica en su constructor. Devuelve solo
/// lo que el adapter lee después.
({List<ParallelOutput> output, TabuRunStats? tabuStats}) _runParallelMachine(
    _ParallelMachineRun run) {
  final parallel = ParallelMachine(
    run.startDate,
    run.workingSchedule,
    run.inputJobs,
    run.machineSlots,
    run.rule,
    stateSetupMatrix: run.stateSetupMatrix,
    initialMachineState: run.initialMachineState,
    machineInactivities: run.machineInactivities,
    machineContinueCapacity: run.machineContinueCapacity,
    machineRestTime: run.machineRestTime,
    tabuParams: run.tabuParams,
    geneticParams: run.geneticParams,
    userSequence: run.userSequence,
  );
  return (output: parallel.output, tabuStats: parallel.tabuStats);
}

class ParallelMachineAdapter {
  final OrderRepository orderRepository;
  final MachineRepository machineRepository;

  ParallelMachineAdapter({
    required this.orderRepository,
    required this.machineRepository,
  });

  Future<Tuple2<List<PlanningMachineEntity>, Metrics>?> parallelMachineAdapter(
      int orderId, String rule,
      {AlgorithmParams params = const AlgorithmParams()}) async {
    // ── 1. Load order ───────────────────────────────────────────────────────
    final responseOrder = await orderRepository.getFullOrder(orderId);
    OrderEntity? order = responseOrder.fold((f) => null, (or) => or);
    if (order == null) return null;

    // ── 2. Resolve machines ────────────────────────────────────────────────
    final int machineTypeId = order.orderJobs![0].sequence!.tasks![0].machineTypeId;
    final responseMachines = await machineRepository.getAllMachinesFromType(machineTypeId);
    final List<MachineEntity>? machineEntities = responseMachines.fold((f) => null, (m) => m);
    if (machineEntities == null) return null;

    // ── 3. Build state-based setup matrix ──────────────────────────────────
    // buildMachineStateSetupMatrix converts the order's setupTimeMatrix
    // (machineName → fromState → toState → minutes) into a lookup keyed by
    // machineId, matching the structure used by Flow Shop and the other
    // environments that already support setup times.
    //
    // For Parallel Machines every machine is of the SAME type (that is the
    // definition of the environment). The matrix is still registered per
    // machine NAME in the UI (one machine at a time), so a machine only
    // gets its own entry when its name was picked there; the others
    // inherit that entry as their station default — see
    // buildMachineStateSetupMatrix's same-type fallback.
    final Map<int, Map<String, Map<String, int>>>? stateSetupMatrix =
        buildMachineStateSetupMatrix(machineEntities, order.setupTimeMatrix);
    final Map<int, Map<int, String>> jobStates =
        buildJobMachineStates(order.orderJobs!, machineEntities);
    final Map<int, String> initialMachineState =
        resolveMachineInitialStates(machineEntities, order.machineInitialStates);

    // ── 4. Build ParallelInput list ────────────────────────────────────────
    final List<ParallelInput> inputJobs = [];
    for (final job in order.orderJobs!) {
      final Map<int, Duration> durationsInMachines = {};
      final task = job.sequence!.tasks![0];

      for (final machine in machineEntities) {
        final explicit = getExplicitProcessingDuration(job, task.id!, machine);
        if (explicit != null) {
          durationsInMachines[machine.id!] = explicit;
        } else if (machine.processingPercentage == 100 || machine.processingPercentage <= 0) {
          durationsInMachines[machine.id!] = task.processingUnits;
        } else {
          final ratio = machine.processingPercentage / 100.0;
          final scaledMillis = (task.processingUnits.inMilliseconds * ratio).round();
          durationsInMachines[machine.id!] = Duration(milliseconds: scaledMillis);
        }
      }

      final statesForJob = jobStates[job.jobId!];
      final defaultJobState = _resolveJobState(
        job,
        statesForJob,
        machineTypeId,
      );

      inputJobs.add(ParallelInput(
        job.jobId!,
        job.dueDate,
        job.priority,
        job.availableDate,
        durationsInMachines,
        jobState: defaultJobState,
        jobStatesByMachine: statesForJob,
        interruptible: task.allowPreemption,
        interruptibleByMachine: {
          for (final machine in machineEntities)
            machine.id!: resolveInterruptible(job, task, machine.id!),
        },
      ));
    }

    // ── 5. Build empty machine slot map ───────────────────────────────────
    final Map<int, List<Tuple2<DateTime, DateTime>>> machineSlots = {
      for (final machine in machineEntities) machine.id!: [],
    };

    // ── 6. Run algorithm ──────────────────────────────────────────────────
    // continueCapacity is interpreted as minutes of continuous processing
    // before a mandatory rest (see PreemptionEngine), not a job count.
    final Map<int, List<MachineInactivityEntity>> machineInactivitiesMap = {};
    final Map<int, int> machineContinueCapacityMap = {};
    final Map<int, Duration?> machineRestTimeMap = {};
    for (final machine in machineEntities) {
      machineInactivitiesMap[machine.id!] = machine.scheduledInactivities;
      final restPolicy = machineRestPolicy(machine);
      machineContinueCapacityMap[machine.id!] = restPolicy.capacityMinutes;
      machineRestTimeMap[machine.id!] = restPolicy.rest;
    }

    // En otro isolate (compute), como Flow Shop y Open Shop: la app no se
    // congela mientras planifica (el TABU puede usar todo su presupuesto de
    // tiempo). El turno se arma AQUÍ: START_SCHEDULE y END_SCHEDULE son
    // globales que main.dart ajusta al arrancar, y en el isolate nuevo
    // volverían a su valor inicial (8:00–17:00).
    final run = await compute(
      _runParallelMachine,
      _ParallelMachineRun(
        startDate: order.regDate,
        workingSchedule: Tuple2(START_SCHEDULE, END_SCHEDULE),
        inputJobs: inputJobs,
        machineSlots: machineSlots,
        rule: rule.toUpperCase(),
        stateSetupMatrix: stateSetupMatrix, // <── passed through
        initialMachineState: initialMachineState,
        machineInactivities: machineInactivitiesMap,
        machineContinueCapacity: machineContinueCapacityMap,
        machineRestTime: machineRestTimeMap,
        tabuParams: params.tabu ?? const TabuParams(),
        geneticParams: params.genetic ?? const GeneticParams(),
        userSequence: params.userSequence,
      ),
    );
    final output = run.output;




    // ── 7. Transform output into PlanningMachineEntity ────────────────────
    final Map<int, List<PlanningTaskEntity>> machineTasksMap = {};

    for (final out in output) {
      final job = order.orderJobs!.firstWhere((j) => j.jobId == out.jobId);
      final jobSequence = job.sequence!;
      final jobName = job.jobName ?? 'Job ${out.jobId}';

      final planningTask = PlanningTaskEntity(
        sequenceId: jobSequence.id!,
        sequenceName: jobSequence.name,
        displayName: jobName,
        taskId: jobSequence.tasks![0].id!,
        numberProcess: 1,
        startDate: out.startDate,
        endDate: out.endDate,
        retarded: out.dueDate.isBefore(out.endDate),
        jobId: job.jobId!,
        orderId: orderId,
        machineName:
            machineEntities.firstWhere((m) => m.id == out.machineId).name,
        segments: out.segments,
        setupSegments: out.setupSegments,
      );

      machineTasksMap.putIfAbsent(out.machineId, () => []).add(planningTask);
    }

    final stations = await stationNamesById(
        machineRepository, machineEntities.map((m) => m.machineTypeId));
    final List<PlanningMachineEntity> machinesResult =
        machineTasksMap.entries.map((entry) {
      final machine = machineEntities.firstWhere((m) => m.id == entry.key);
      return PlanningMachineEntity(
        entry.key,
        machine.name,
        entry.value,
        scheduledInactivities: machine.scheduledInactivities,
        stationName: stations[machine.machineTypeId],
      );
    }).toList();

    // ── 8. Metrics ────────────────────────────────────────────────────────
    final metrics = getMetricts(
      machinesResult,
      output.map((out) {
        final job = order.orderJobs!.firstWhere((j) => j.jobId == out.jobId);
        return Tuple5(out.jobId, job.availableDate, out.endDate, out.dueDate,
            job.priority);
      }).toList(),
      tabuStats: run.tabuStats,

    );

    return Tuple2(machinesResult, metrics);
  }

  /// Resolves the product/state label used in the setup-time matrix for this job.
  String _resolveJobState(
    JobEntity job,
    Map<int, String>? statesForJob,
    int machineTypeId,
  ) {
    if (statesForJob != null && statesForJob.isNotEmpty) {
      return statesForJob.values.first;
    }
    final fromJob = job.machineFinalStates?[machineTypeId];
    if (fromJob != null && fromJob.isNotEmpty) {
      return fromJob;
    }
    return 'A';
  }
}
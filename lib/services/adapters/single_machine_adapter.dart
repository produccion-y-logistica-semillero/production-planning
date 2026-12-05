import 'package:production_planning/entities/algorithm_params.dart';
import 'package:production_planning/entities/genetic_params.dart';
import 'package:dartz/dartz.dart';
import 'package:production_planning/dependency_injection.dart';
import 'package:production_planning/entities/metrics.dart';
import 'package:production_planning/entities/order_entity.dart';
import 'package:production_planning/entities/planning_machine_entity.dart';
import 'package:production_planning/entities/planning_task_entity.dart';
import 'package:production_planning/entities/tabu_params.dart';
import 'package:production_planning/services/algorithms/single_machine.dart';
import 'package:production_planning/repositories/interfaces/machine_repository.dart';
import 'package:production_planning/repositories/interfaces/order_repository.dart';
import 'package:production_planning/services/adapters/metrics.dart';
import '../../entities/machine_entity.dart';
import '../../shared/utils/task_time_utils.dart';
// Para correr el algoritmo en otro isolate (compute).
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart' show TimeOfDay;
import 'package:production_planning/entities/machine_inactivity_entity.dart';
import 'package:production_planning/entities/tabu_run_stats.dart';

/// Lo que necesita el isolate para correr SingleMachine. Solo datos (entidades,
/// mapas y parámetros): compute los copia al otro isolate. Nada de
/// repositorios ni del adapter, que no se pueden enviar.
class _SingleMachineRun {
  final int machineId;
  final DateTime startDate;
  final Tuple2<TimeOfDay, TimeOfDay> workingSchedule;
  final List<SingleMachineInput> inputJobs;
  final String rule;
  final Map<int, Map<String, Map<String, int>>>? stateSetupMatrix;
  final Map<int, String> initialMachineState;
  final List<MachineInactivityEntity> machineInactivities;
  final int continueCapacity;
  final Duration? restTime;
  final GeneticParams geneticParams;
  final List<int>? userSequence;
  final TabuParams tabuParams;

  const _SingleMachineRun({
    required this.machineId,
    required this.startDate,
    required this.workingSchedule,
    required this.inputJobs,
    required this.rule,
    required this.stateSetupMatrix,
    required this.initialMachineState,
    required this.machineInactivities,
    required this.continueCapacity,
    required this.restTime,
    required this.geneticParams,
    required this.userSequence,
    required this.tabuParams,
  });
}

/// Corre en el isolate: SingleMachine planifica en su constructor. Devuelve solo
/// lo que el adapter lee después.
({List<SingleMachineOutput> output, TabuRunStats? tabuStats})
    _runSingleMachine(_SingleMachineRun run) {
  final singleMachine = SingleMachine(
    run.machineId,
    run.startDate,
    run.workingSchedule,
    run.inputJobs,
    run.rule,
    stateSetupMatrix: run.stateSetupMatrix,
    initialMachineState: run.initialMachineState,
    machineInactivities: run.machineInactivities,
    continueCapacity: run.continueCapacity,
    restTime: run.restTime,
    geneticParams: run.geneticParams,
    userSequence: run.userSequence,
    tabuParams: run.tabuParams,
  );
  return (output: singleMachine.output, tabuStats: singleMachine.tabuStats);
}

class SingleMachineAdapter {
  final OrderRepository orderRepository;
  final MachineRepository machineRepository;

  SingleMachineAdapter({
    required this.orderRepository,
    required this.machineRepository,
  });

  Future<Tuple2<List<PlanningMachineEntity>, Metrics>?> singleMachineAdapter(
      int orderId, String rule,
      {AlgorithmParams params = const AlgorithmParams()}) async {
    // ── 1. Load order ───────────────────────────────────────────────────────
    final responseOrder = await orderRepository.getFullOrder(orderId);
    OrderEntity? order = responseOrder.fold((f) => null, (or) => or);
    if (order == null) return null;

    // ── 2. Resolve the single machine ──────────────────────────────────────
    final int machineTypeId =
        order.orderJobs![0].sequence!.tasks![0].machineTypeId;
    final responseMachine =
        await machineRepository.getAllMachinesFromType(machineTypeId);
    final MachineEntity? machineEntity =
        responseMachine.fold((f) => null, (m) => m[0]);
    if (machineEntity == null) return null;

    final responseTypeMachine =
        await machineRepository.getMachineTypeName(machineTypeId);
    final String machineTypeName =
        responseTypeMachine.fold((f) => "", (name) => name);

    // ── 3. Build state-based setup matrix ──────────────────────────────────
    // Single machine: one machine, so buildMachineStateSetupMatrix returns a
    // map with a single entry keyed by machineEntity.id!.
    final Map<int, Map<String, Map<String, int>>>? stateSetupMatrix =
        buildMachineStateSetupMatrix([machineEntity], order.setupTimeMatrix);

    // ── 4. Build per-job state lookup (machineId → state) ─────────────────
    // buildJobMachineStates reads job.machineFinalStates — the actual field on
    // JobEntity. job.jobState does NOT exist; states are always stored
    // per-machine inside machineFinalStates.
    final Map<int, Map<int, String>> jobStates =
        buildJobMachineStates(order.orderJobs!, [machineEntity]);
    final Map<int, String> initialMachineState = resolveMachineInitialStates(
        [machineEntity], order.machineInitialStates);

    // ── 5. Build SingleMachineInput list ───────────────────────────────────
    final List<SingleMachineInput> inputJobs = [];
    for (final job in order.orderJobs!) {
      final taskId = job.sequence!.tasks![0].id!;
      final explicit =
          getExplicitProcessingDuration(job, taskId, machineEntity);

      late final Duration duration;
      if (explicit != null) {
        duration = explicit;
      } else if (machineEntity.processingPercentage == 100 ||
          machineEntity.processingPercentage <= 0) {
        duration = job.sequence!.tasks![0].processingUnits;
      } else {
        final ratio = machineEntity.processingPercentage / 100.0;
        final scaledMillis =
            (job.sequence!.tasks![0].processingUnits.inMilliseconds * ratio)
                .round();
        duration = Duration(milliseconds: scaledMillis);
      }

      // Resolve the job-state label from machineFinalStates (the real field).
      // jobStates[jobId][machineId] is populated by buildJobMachineStates.
      final String jobState = _resolveJobState(
        jobStates[job.jobId!],
        machineEntity.id!,
      );

      inputJobs.add(SingleMachineInput(
        job.jobId!,
        duration,
        job.dueDate,
        job.priority,
        job.availableDate,
        jobState: jobState,
        interruptible: resolveInterruptible(
            job, job.sequence!.tasks![0], machineEntity.id!),
      ));
    }

    // ── 6. Run algorithm ──────────────────────────────────────────────────
    // continueCapacity is interpreted as minutes of continuous processing
    // before a mandatory rest (see PreemptionEngine), not a job count.
    final restPolicy = machineRestPolicy(machineEntity);
    // En otro isolate (compute), como Flow Shop y Open Shop: la app no se
    // congela mientras planifica (el TABU puede usar todo su presupuesto de
    // tiempo). El turno se arma AQUÍ: START_SCHEDULE y END_SCHEDULE son
    // globales que main.dart ajusta al arrancar, y en el isolate nuevo
    // volverían a su valor inicial (8:00–17:00).
    final run = await compute(
      _runSingleMachine,
      _SingleMachineRun(
        machineId: machineEntity.id!,
        startDate: order.regDate,
        workingSchedule: Tuple2(START_SCHEDULE, END_SCHEDULE),
        inputJobs: inputJobs,
        rule: rule.toUpperCase(),
        stateSetupMatrix: stateSetupMatrix,
        initialMachineState: initialMachineState,
        machineInactivities: machineEntity.scheduledInactivities,
        continueCapacity: restPolicy.capacityMinutes,
        restTime: restPolicy.rest,
        geneticParams: params.genetic ?? const GeneticParams(),
        userSequence: params.userSequence,
        tabuParams: params.tabu ?? const TabuParams(),
      ),
    );
    final output = run.output;

    // ── 7. Transform output into PlanningMachineEntity ────────────────────
    final tasks = output.map((out) {
      final jobSequence =
          order.orderJobs!.firstWhere((j) => j.jobId == out.jobId).sequence!;
      final job = order.orderJobs!.firstWhere((j) => j.jobId == out.jobId);
      final jobName = job.jobName ?? 'Job ${out.jobId}';

      return PlanningTaskEntity(
        sequenceId: jobSequence.id!,
        sequenceName: jobSequence.name,
        displayName: jobName,
        taskId: jobSequence.tasks![0].id!,
        numberProcess: 1,
        startDate: out.startDate,
        endDate: out.endDate,
        retarded: out.dueDate.isBefore(out.endDate),
        jobId: out.jobId,
        orderId: orderId,
        machineName: machineEntity.name,
        segments: out.segments,
        setupSegments: out.setupSegments,
      );
    }).toList();

    final machinesResult = [
      PlanningMachineEntity(
        machineEntity.id!,
        machineTypeName,
        tasks,
        scheduledInactivities: machineEntity.scheduledInactivities,
        stationName: machineTypeName,
      ),
    ];

    // ── 8. Metrics ────────────────────────────────────────────────────────
    final metrics = getMetricts(
      machinesResult,
      output.map((out) {
        final job = order.orderJobs!.firstWhere((j) => j.jobId == out.jobId);
        return Tuple5(
            out.jobId, job.availableDate, out.endDate, out.dueDate, job.priority);
      }).toList(),
      tabuStats: run.tabuStats,
    );

    return Tuple2(machinesResult, metrics);
  }

  /// Resolves the product-family label for a job on [machineId].
  ///
  /// [statesForJob] comes from buildJobMachineStates, which reads
  /// job.machineFinalStates — the actual field on JobEntity.
  ///
  /// Priority:
  ///   1. statesForJob[machineId]     — exact match for this machine
  ///   2. statesForJob.values.first   — any recorded state for this job
  ///   3. 'A'                         — hard default (no state configured)
  String _resolveJobState(Map<int, String>? statesForJob, int machineId) {
    if (statesForJob == null || statesForJob.isEmpty) return 'A';
    return statesForJob[machineId] ?? statesForJob.values.first;
  }
}
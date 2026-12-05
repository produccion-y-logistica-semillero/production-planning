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
    // Se guarda la instancia para leer tabuStats (regla TABU).
    final singleMachine = SingleMachine(
      machineEntity.id!,
      order.regDate,
      Tuple2(START_SCHEDULE, END_SCHEDULE),
      inputJobs,
      rule.toUpperCase(),
      stateSetupMatrix: stateSetupMatrix,
      initialMachineState: initialMachineState,
      machineInactivities: machineEntity.scheduledInactivities,
      continueCapacity: restPolicy.capacityMinutes,
      restTime: restPolicy.rest,
      geneticParams: params.genetic ?? const GeneticParams(),
      userSequence: params.userSequence,
      tabuParams: params.tabu ?? const TabuParams(),
    );
    final output = singleMachine.output;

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
      tabuStats: singleMachine.tabuStats,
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
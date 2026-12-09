import 'package:dartz/dartz.dart';
import 'package:flutter/material.dart';
import 'package:production_planning/entities/machine_inactivity_entity.dart';
import 'package:production_planning/entities/tabu_objective.dart';
import 'package:production_planning/entities/tabu_params.dart';
import 'package:production_planning/entities/tabu_run_stats.dart';
import 'package:production_planning/services/scheduling/dynamic_dispatch.dart';
import 'package:production_planning/services/scheduling/genetic_engine.dart';
import 'package:production_planning/services/scheduling/preemption_engine.dart';
import 'package:production_planning/services/scheduling/schedule_objective_value.dart';
import 'package:production_planning/services/scheduling/user_sequence.dart';
import 'package:production_planning/shared/types/rnage.dart';
import 'dart:math';

class FlowShopInput {
  final int jobId;
  final int sequenceId;
  final DateTime dueDate;
  final int priority;
  final DateTime availableDate;
  // this list has the order of the tasks, it has a tuple of 2 <task id, machine id>
  final List<Tuple2<int, int>> taskSequence;
  // in this map we have the durations, the id is the task id, and the duration is how long it takes
  final Map<int, Duration> taskTimesInMachines;

  /// Whether each task (keyed by task id) may be split by a work-shift
  /// boundary, the continuous-use rest cap, or a maintenance window.
  /// Missing entries default to interruptible.
  final Map<int, bool> interruptibleByTask;

  FlowShopInput(
    this.jobId,
    this.sequenceId,
    this.dueDate,
    this.priority,
    this.availableDate,
    this.taskSequence,
    this.taskTimesInMachines, {
    this.interruptibleByTask = const {},
  });

  bool isTaskInterruptible(int taskId) => interruptibleByTask[taskId] ?? true;
}

class FlowShopOutput {
  final int jobId;
  final DateTime startDate;
  final DateTime dueDate;
  final DateTime endTime;
  // the output, the map has the key the machine id, the value is a tuple of <task id, range start to end time>
  final Map<int, Tuple2<int, Range>> machinesScheduling;

  /// Processing segments per machine (machineId → segments), for tasks that
  /// were preempted mid-processing. Defaults to a single segment matching
  /// the machine's Range when not explicitly provided.
  final Map<int, List<ProcessingSegment>> segmentsByMachine;

  /// Setup/changeover segments per machine (machineId → segments), if any.
  final Map<int, List<ProcessingSegment>> setupSegmentsByMachine;

  FlowShopOutput(
    this.jobId,
    this.startDate,
    this.dueDate,
    this.endTime,
    this.machinesScheduling, {
    Map<int, List<ProcessingSegment>>? segmentsByMachine,
    this.setupSegmentsByMachine = const {},
  }) : segmentsByMachine = segmentsByMachine ??
            machinesScheduling.map((machineId, entry) => MapEntry(
                machineId,
                [ProcessingSegment(entry.value2.start, entry.value2.end)]));
}

/// A whole job's route through the flow shop, priced but not committed.
///
/// Produced by `FlowShop._simulateJob`, written by `_commitPlacement`. The
/// two `*After` maps hold the per-machine state the route would leave behind
/// so that simulating a candidate touches nothing until it actually wins.
class _FlowShopPlacement {
  final FlowShopInput job;
  final DateTime startTime;
  final DateTime endTime;
  final Map<int, Tuple2<int, Range>> scheduling;
  final Map<int, List<ProcessingSegment>> segmentsByMachine;
  final Map<int, List<ProcessingSegment>> setupSegmentsByMachine;

  /// New earliest-free time per machine this route touched.
  final Map<int, DateTime> availabilityAfter;

  /// New continuous-use streak per machine this route touched.
  final Map<int, Duration> continuousUsageAfter;

  /// When the job leaves its FIRST station, and the changeover it paid
  /// there. The processing-time rules of a permutation flow shop are read
  /// on the first station only (see `FlowShop._firstStageTime`).
  final DateTime firstStageEnd;
  final Duration firstStageSetup;

  const _FlowShopPlacement({
    required this.job,
    required this.startTime,
    required this.endTime,
    required this.firstStageEnd,
    required this.firstStageSetup,
    required this.scheduling,
    required this.segmentsByMachine,
    required this.setupSegmentsByMachine,
    required this.availabilityAfter,
    required this.continuousUsageAfter,
  });
}


/// Costo de una permutación en el TABU Flow Shop: valor del objetivo
/// (minutos, o trabajos en tardyJobs) y flujo total ΣFj como desempate.
/// Mismo criterio que _FlexibleFlowTabuCost en flexible_flow_shop.dart.
class _FlowShopTabuCost {
  final int value;
  final int flow;

  /// Aporte de cada trabajo al objetivo (jobId → minutos, o 1 en tardyJobs). La
  /// rama insert lo usa como peso al sortear qué trabajos mover, igual que
  /// jobContribution en flexible_flow_shop.dart.
  final Map<int, int> contributionByJob;

  const _FlowShopTabuCost(this.value, this.flow,
      [this.contributionByJob = const {}]);

  int compareTo(_FlowShopTabuCost other) => value != other.value
      ? value.compareTo(other.value)
      : flow.compareTo(other.flow);

  bool operator <(_FlowShopTabuCost other) => compareTo(other) < 0;
}

/// Estado de las máquinas antes de programar una posición de π. Son los cuatro
/// mapas que escribe _commitPlacement, así que restaurarlo y seguir desde ahí
/// da el mismo horario que decodificar desde cero.
class _FlowShopDecodeState {
  final Map<int, DateTime> availability;
  final Map<int, Duration> usage;
  final Map<int, int?> lastSequence;
  final Map<int, int?> lastJob;

  const _FlowShopDecodeState(
      this.availability, this.usage, this.lastSequence, this.lastJob);
}

/// Una permutación ya evaluada: el orden de entrada a la línea y su costo.
class _FlowShopTabuSolution {
  final List<FlowShopInput> permutation;
  final _FlowShopTabuCost cost;

  /// checkpoints[k] = estado de las máquinas ANTES de programar permutation[k]
  /// (k = 0..n; checkpoints[n] es el estado final). Un vecino que solo cambia
  /// de la posición `from` en adelante arranca desde checkpoints[from] en vez
  /// de decodificar todo.
  final List<_FlowShopDecodeState> checkpoints;

  /// Horario de cada posición de π (output en ese orden): el vecino reutiliza
  /// las primeras `from` filas.
  final List<FlowShopOutput> schedule;

  const _FlowShopTabuSolution(
      this.permutation, this.cost, this.checkpoints, this.schedule);
}

/// Mejor vecino de una rama (insert o swap). El filtro tabú revisa
/// [attribute]; al aplicarlo se vetan [attribute] y [tabuOnApply].
class _FlowShopTabuMove {
  final List<FlowShopInput> permutation;
  final _FlowShopTabuCost cost;
  final String attribute;
  final String tabuOnApply;

  /// Primera posición de π que cambia: min(a, b) en insert, a en swap. Las
  /// anteriores se reutilizan de current.
  final int from;

  const _FlowShopTabuMove({
    required this.permutation,
    required this.cost,
    required this.attribute,
    required this.tabuOnApply,
    required this.from,
  });
}

class FlowShop {

  final DateTime startDate;
  final Tuple2<TimeOfDay, TimeOfDay> workingSchedule; // like 8-17

  List<FlowShopInput> inputJobs = [];
  Map<int, DateTime> machinesAvailability = {};
  List<FlowShopOutput> output = [];

  final Map<int, Map<String, Map<String, int>>>? stateSetupMatrix;
  final Map<int, Map<int, String>>? jobStates;

  /// machineId → state letter (A-J) the machine starts this order in,
  /// before its first job.
  final Map<int, String> initialMachineState;
  final Map<int, int?> _machineLastSequence = {};
  final Map<int, int?> _machineLastJob = {};

  // Machine inactivity support.
  // machineContinueCapacity is interpreted as MINUTES of continuous
  // processing allowed before a mandatory rest — not a job count — so a
  // single long task can be preempted mid-processing.
  final Map<int, List<MachineInactivityEntity>> machineInactivities;
  final Map<int, int> machineContinueCapacity;
  final Map<int, Duration?> machineRestTime;

  /// How long each machine has run continuously since its last pause.
  final Map<int, Duration> _machineContinuousUsage = {};
  final Map<int, PreemptionEngine> _engineByMachine = {};

  /// Settings and objective of GENETICS, chosen in the algorithm picker.
  final GeneticParams geneticParams;

  /// Job ids in the order the user chose (rule SECUENCIA_USUARIO).
  final List<int>? userSequence;

  final TabuParams tabuParams;

  /// Resumen de la corrida del TABU (TabuStatsCard); null si la regla no
  /// fue TABU.
  TabuRunStats? tabuStats;

  /// Solo para pruebas. Si es true, cada vecino que el TABU evalúa desde un
  /// checkpoint se vuelve a decodificar completo, y si los dos costos no
  /// coinciden lanza StateError. Así test/tabu_search_test.dart comprueba que
  /// los checkpoints no cambian ningún resultado. En la app queda en false y no
  /// cuesta nada.
  @visibleForTesting
  static bool verifyCheckpoints = false;

  FlowShop(
    this.startDate,
    this.workingSchedule,
    this.inputJobs,
    this.machinesAvailability,
    String rule, {
    this.stateSetupMatrix,
    this.jobStates,
    this.initialMachineState = const {},
    this.machineInactivities = const {},
    this.machineContinueCapacity = const {},
    this.machineRestTime = const {},
    this.geneticParams = const GeneticParams(),
    this.userSequence,
    this.tabuParams = const TabuParams(),
  }) {
    _initializeMachineLastSequence();
    // Preemption engine per machine (rest cap + maintenance windows).
    for (final machineId in machinesAvailability.keys) {
      _machineContinuousUsage[machineId] = Duration.zero;
      final capacityMinutes = machineContinueCapacity[machineId] ?? 0;
      _engineByMachine[machineId] = PreemptionEngine(
        workingSchedule: workingSchedule,
        maintenanceWindows: machineInactivities[machineId] ?? const [],
        continuousUseCap:
            capacityMinutes > 0 ? Duration(minutes: capacityMinutes) : Duration.zero,
        restDuration: machineRestTime[machineId] ?? Duration.zero,
      );
    }
    final r = rule.toUpperCase();
    switch (r) {
      case "EDD":
        eddRule();
        break;
      case "SPT":
        sptRule();
        break;
      case "LPT":
        lptRule();
        break;
      case "FIFO":
        fifoRule();
        break;
      case "WSPT":
        wsptRule();
        break;
      case "EDD_ADAPTADO":
        eddaRule();
        break;
      case "SPT_ADAPTADO":
        sptaRule();
        break;
      case "LPT_ADAPTADO":
        lptaRule();
        break;
      case "FIFO_ADAPTADO":
        fifoaRule();
        break;
      case "WSPT_ADAPTADO":
        wsptaRule();
        break;
      case "JOHNSON":
        _applyJohnsonRule(inputJobs);
        break;
      case "CDS":
        cdsAlgorithm();
        break;
      // The DB grants MINSLACK here and MS elsewhere; same rule.
      case "MINSLACK":
      case "MS":
        msRule();
        break;
      case "CR":
        crRule();
        break;
      case "ATCS":
        atcRule();
        break;
      case "LWR":
        lwrRule();
        break;
      case "MWR":
        mwrRule();
        break;
      case "GENETICS":
        scheduleGeneticAlgorithm(settings: geneticParams);
        break;
      case "SECUENCIA_USUARIO":
        userSequenceRule();
        break;
      case "TABU":
        tabuSearchRule(params: tabuParams);
        break;
      default:
        // no-op: unknown rule
        break;
    }
  }

  /* ---------- Rules (dispatching / sequencing) ---------- */

  void eddRule() => _schedule((a, b) => a.dueDate.compareTo(b.dueDate));
  // SPT, LPT and WSPT read the FIRST station's time — see _firstStageTime.
  void sptRule() => _schedule(
        (a, b) => _firstStageTime(a).compareTo(_firstStageTime(b)),
      );
  void lptRule() => _schedule(
        (a, b) => _firstStageTime(b).compareTo(_firstStageTime(a)),
      );
  void fifoRule() => _schedule((a, b) => a.availableDate.compareTo(b.availableDate));
  void wsptRule() => _schedule((a, b) {
        double wsptA = a.priority / max(1, _firstStageTime(a));
        double wsptB = b.priority / max(1, _firstStageTime(b));
        return wsptB.compareTo(wsptA);
      });

  // LWR / MWR: work remaining when the job enters the line is its whole
  // route, and the permutation is then kept, so one sort by total nominal
  // work is the rule.
  void lwrRule() => _schedule(
        (a, b) => _totalProcessingTime(a).compareTo(_totalProcessingTime(b)),
      );
  void mwrRule() => _schedule(
        (a, b) => _totalProcessingTime(b).compareTo(_totalProcessingTime(a)),
      );

  // ── Dynamic (*_ADAPTADO) rules ────────────────────────────────────────────
  //
  // These used to hand `dynamicRule` a comparator built from immutable job
  // fields only. The loop re-sorted on every iteration, but re-sorting by a
  // key that never changes returns the same order — so the "dynamic" rules
  // produced exactly the schedule their static counterparts did.
  //
  // They now compare the job's EFFECTIVE route span at each decision point:
  // see _runDynamic.

  void eddaRule() => _runDynamic(DispatchCriterion.edd);
  void sptaRule() => _runDynamic(DispatchCriterion.spt);
  void lptaRule() => _runDynamic(DispatchCriterion.lpt);
  void fifoaRule() => _runDynamic(DispatchCriterion.fifo);
  void wsptaRule() => _runDynamic(DispatchCriterion.wspt);

  // MS, CR and ATCS are dynamic by definition — their index depends on the
  // clock t — so they run through the same event-driven dispatch as the
  // *_ADAPTADO rules. MS and CR used to measure t with DateTime.now(), the
  // wall clock when the button was pressed, so the same order could
  // schedule differently from one minute to the next; the ATC index had no
  // setup term and no release gate.
  void msRule() => _runDynamic(DispatchCriterion.ms);
  void crRule() => _runDynamic(DispatchCriterion.cr);
  void atcRule() => _runDynamic(DispatchCriterion.atcs);

  /// The permutation the user chose; jobs left out of [userSequence] follow
  /// in arrival order.
  void userSequenceRule() {
    inputJobs = orderByUserSequence(
        inputJobs, userSequence, (j) => j.jobId, (j) => j.availableDate);
    _scheduleInOrder();
  }

  /// Schedules [inputJobs] exactly in their current order. Johnson and CDS
  /// used to call _schedule with a comparator that always returned 0, and
  /// its job-id tie-break re-sorted the sequence they had just built.
  void _scheduleInOrder() {
    for (final job in inputJobs) {
      _assignJobToMachines(job);
    }
  }

  void _schedule(int Function(FlowShopInput, FlowShopInput) comparator) {
    // List.sort is not stable: ties go to the lowest job id so two runs
    // over the same order cannot disagree.
    inputJobs.sort((a, b) {
      final int cmp = comparator(a, b);
      return cmp != 0 ? cmp : a.jobId.compareTo(b.jobId);
    });
    for (var job in inputJobs) {
      _assignJobToMachines(job);
    }
  }

  /// Event-driven dispatch for the *_ADAPTADO rules.
  ///
  /// The decision point is the moment the route's entry machine frees up.
  /// Among the jobs released by then, each is simulated end-to-end through
  /// its whole route via [_simulateJob], so the span being compared is what
  /// the job really costs — every changeover along the route plus every
  /// split a shift boundary, maintenance window or rest cap forces.
  void _runDynamic(DispatchCriterion criterion) {
    if (inputJobs.isEmpty) return;

    final pending = List<FlowShopInput>.from(inputJobs);
    final AtcsParameters? atcs =
        criterion == DispatchCriterion.atcs ? _atcsParameters() : null;
    final sequenced = <FlowShopInput>[];

    // The processing-time rules are read on the FIRST station, like their
    // static counterparts (see _firstStageTime): the candidate "ends" when
    // the job leaves station 1, so its span is setup + processing + every
    // interruption THERE, and the rest of the route — at what it would
    // really take — is carried as remaining work. The due-date rules keep
    // the whole route as the candidate: what matters to them is when the
    // job is finished.
    final bool firstStageOnly = criterion == DispatchCriterion.spt ||
        criterion == DispatchCriterion.lpt ||
        criterion == DispatchCriterion.wspt;

    while (pending.isNotEmpty) {
      final DateTime decisionTime = _entryMachineFreeAt(pending);

      final selected = selectNext<FlowShopInput>(
        pending: pending,
        decisionTime: decisionTime,
        releaseTime: (job) => job.availableDate,
        criterion: criterion,
        atcs: atcs,
        evaluate: (job, at) {
          final placement = _simulateJob(job, notBefore: at);
          if (firstStageOnly) {
            final firstSpan = placement.firstStageEnd.difference(at);
            return DispatchCandidate(
              job: job,
              start: placement.startTime,
              end: placement.firstStageEnd,
              span: firstSpan.isNegative ? Duration.zero : firstSpan,
              dueDate: job.dueDate,
              releaseDate: job.availableDate,
              priority: job.priority,
              jobId: job.jobId,
              setup: placement.firstStageSetup,
              remainingWork:
                  placement.endTime.difference(placement.firstStageEnd),
              processing: Duration(minutes: _firstStageTime(job)),
            );
          }
          final span = placement.endTime.difference(at);
          return DispatchCandidate(
            job: job,
            start: placement.startTime,
            end: placement.endTime,
            span: span.isNegative ? Duration.zero : span,
            dueDate: job.dueDate,
            releaseDate: job.availableDate,
            priority: job.priority,
            jobId: job.jobId,
            setup: placement.setupSegmentsByMachine.values.fold(
              Duration.zero,
              (sum, segments) => sum + segmentsDuration(segments),
            ),
          );
        },
      );

      if (selected == null) {
        // Unreachable in practice: selectNext only returns null for an empty
        // list (it throws when every job is unplaceable). If it ever
        // happens, schedule what is left in order rather than dropping it.
        for (final job in pending) {
          _commitPlacement(_simulateJob(job, notBefore: decisionTime));
          sequenced.add(job);
        }
        pending.clear();
        break;
      }

      // selectNext is non-delay on effective starts: the winner can really
      // begin its route at t*, the earliest instant any pending job can on
      // the entry machine, after setups and interruptions. A job an
      // interruption would hold back does not take the line ahead of one
      // that can start now, and if nothing can start at decisionTime the
      // clock jumps to t*. Re-simulate from the same instant it was judged
      // from; _simulateJob is pure, so this recomputes rather than decides.
      _commitPlacement(_simulateJob(
        selected.job,
        notBefore:
            evaluationTime(selected.job, decisionTime, (j) => j.availableDate),
      ));
      sequenced.add(selected.job);
      pending.remove(selected.job);
    }

    inputJobs = sequenced;
  }

  /// When the next dispatch decision happens: the earliest moment the entry
  /// machine of any pending job's route becomes free.
  ///
  /// The minimum, not the maximum — waiting for the last machine would stall
  /// the loop behind one no pending job is queued on. Releases and
  /// interruptions after this instant are folded into each job's effective
  /// start by selectNext, so no separate clock floor is needed.
  DateTime _entryMachineFreeAt(List<FlowShopInput> pending) {
    final DateTime floor = startDate;
    DateTime? earliest;

    for (final job in pending) {
      if (job.taskSequence.isEmpty) continue;
      final int entryMachineId = job.taskSequence.first.value2;
      final DateTime freeAt = machinesAvailability[entryMachineId] ?? startDate;
      if (earliest == null || freeAt.isBefore(earliest)) earliest = freeAt;
    }

    if (earliest == null || earliest.isBefore(floor)) return floor;
    return earliest;
  }

  /* ---------- Core scheduling (assignment) ---------- */

  void _assignJobToMachines(FlowShopInput job) {
    _commitPlacement(_simulateJob(job, notBefore: null));
  }

  /// Walks [job] through its whole machine route and returns the resulting
  /// placement WITHOUT committing it.
  ///
  /// No field is written here: `machinesAvailability`, `_machineLastJob`,
  /// `_machineLastSequence` and `_machineContinuousUsage` are only read, and
  /// `computeSegments` is a pure function of its arguments. That makes it
  /// safe to price several contenders and keep only the winner.
  ///
  /// No per-machine bookkeeping copy is needed because a flow shop route
  /// touches each machine exactly once, so nothing this job does to one
  /// machine can affect its own later steps.
  ///
  /// [notBefore], when given, holds the job back to the decision clock of a
  /// dynamic rule, so every contender is priced from the same instant.
  _FlowShopPlacement _simulateJob(FlowShopInput job, {DateTime? notBefore}) {
    DateTime jobStartTime = job.availableDate;
    if (notBefore != null && notBefore.isAfter(jobStartTime)) {
      jobStartTime = notBefore;
    }
    DateTime? actualStartTime;
    DateTime? firstStageEnd;
    Duration firstStageSetup = Duration.zero;
    Map<int, Tuple2<int, Range>> scheduling = {};
    Map<int, List<ProcessingSegment>> segmentsByMachine = {};
    Map<int, List<ProcessingSegment>> setupSegmentsByMachine = {};
    // Per-machine state this route would leave behind, applied only on commit.
    Map<int, DateTime> availabilityAfter = {};
    Map<int, Duration> continuousUsageAfter = {};

    for (var task in job.taskSequence) {
      int taskId = task.value1;
      int machineId = task.value2;
      Duration duration = job.taskTimesInMachines[taskId]!;

      DateTime machineAvailable = machinesAvailability[machineId] ?? startDate;
      DateTime startTime = jobStartTime.isAfter(machineAvailable) ? jobStartTime : machineAvailable;
      startTime = _adjustForWorkingSchedule(startTime);

      final int? previousSequence = _machineLastSequence[machineId];
      final int? previousJob = _machineLastJob[machineId];
      final Duration setupDuration = _getSetupDuration(
        machineId,
        job.sequenceId,
        previousSequence,
        currentJobId: job.jobId,
        previousJobId: previousJob,
      );

      // Setup then processing, both through the preemption engine. The
      // task's interruption flag governs the pair: interruptible → each may
      // be split by a shift end / maintenance / rest cap; not interruptible
      // → one contiguous block, processing starting the instant setup ends.
      final placed = _engineByMachine[machineId]!.computeSetupAndProcessing(
        earliestStart: startTime,
        setupDuration: setupDuration,
        processingDuration: duration,
        priorContinuousUsage:
            _machineContinuousUsage[machineId] ?? Duration.zero,
        interruptible: job.isTaskInterruptible(taskId),
      );
      final schedule = placed.processing;
      final DateTime adjustedEnd = schedule.completionTime;

      actualStartTime ??= placed.start;
      if (firstStageEnd == null) {
        firstStageEnd = adjustedEnd;
        firstStageSetup = segmentsDuration(placed.setupSegments);
      }

      scheduling[machineId] = Tuple2(taskId, Range(schedule.startDate, adjustedEnd));
      segmentsByMachine[machineId] = schedule.segments;
      setupSegmentsByMachine[machineId] = placed.setupSegments;
      availabilityAfter[machineId] = adjustedEnd;
      continuousUsageAfter[machineId] = placed.continuousUsageAfter;
      jobStartTime = adjustedEnd;
    }

    return _FlowShopPlacement(
      job: job,
      startTime: actualStartTime ?? job.availableDate,
      endTime: jobStartTime,
      firstStageEnd: firstStageEnd ?? jobStartTime,
      firstStageSetup: firstStageSetup,
      scheduling: scheduling,
      segmentsByMachine: segmentsByMachine,
      setupSegmentsByMachine: setupSegmentsByMachine,
      availabilityAfter: availabilityAfter,
      continuousUsageAfter: continuousUsageAfter,
    );
  }

  /// Applies a placement produced by [_simulateJob] to the real schedule.
  void _commitPlacement(_FlowShopPlacement placement) {
    final job = placement.job;

    placement.availabilityAfter.forEach((machineId, endTime) {
      machinesAvailability[machineId] = endTime;
      _machineLastSequence[machineId] = job.sequenceId;
      // A job with no state (A-J) registered for this machine leaves the
      // machine in the state it found it. Recording it as the last job
      // anyway made the NEXT changeover look up a null state and cost zero.
      if (jobStates == null || jobStates![job.jobId]?[machineId] != null) {
        _machineLastJob[machineId] = job.jobId;
      }
    });
    placement.continuousUsageAfter.forEach((machineId, usage) {
      _machineContinuousUsage[machineId] = usage;
    });

    output.add(
      FlowShopOutput(
        job.jobId,
        placement.startTime,
        job.dueDate,
        placement.endTime,
        placement.scheduling,
        segmentsByMachine: placement.segmentsByMachine,
        setupSegmentsByMachine: placement.setupSegmentsByMachine,
      ),
    );
  }

  Duration _getSetupDuration(
    int machineId,
    int currentSequenceId,
    int? previousSequenceId, {
    int? currentJobId,
    int? previousJobId,
  }) {
    // State-based setup matrix (job final states on each machine). With no
    // previous job on this machine yet, fall back to the machine's
    // configured initial state for this order, so its first job can also
    // pay a real changeover instead of always zero.
    if (stateSetupMatrix != null && jobStates != null && currentJobId != null) {
      final machineStates = stateSetupMatrix![machineId];
      if (machineStates != null) {
        String? previousState;
        if (previousJobId != null) {
          previousState = jobStates![previousJobId]?[machineId];
        } else {
          previousState = initialMachineState[machineId];
        }
        final currentState = jobStates![currentJobId]?[machineId];
        if (previousState != null && currentState != null) {
          final setupMinutes = machineStates[previousState]?[currentState];
          if (setupMinutes != null) {
            return Duration(minutes: setupMinutes);
          }
        }
      }
    }

    return Duration.zero;
  }


  int _totalProcessingTime(FlowShopInput job) {
    return job.taskTimesInMachines.values.fold(0, (sum, duration) => sum + duration.inMinutes);
  }

  /// `p_j` of the processing-time rules (SPT, LPT, WSPT): the job's nominal
  /// time on its FIRST station, in minutes.
  ///
  /// A permutation flow shop takes one sequencing decision — the order jobs
  /// enter the line — and every later station serves them first come, first
  /// served, which with one machine per station is that same order. The
  /// queue the rule is applied to is therefore the first station's, and the
  /// processing time that queue sees is the first station's. The sum over
  /// the whole route, used here before, is the work-remaining index: that
  /// is now LWR / MWR.
  int _firstStageTime(FlowShopInput job) {
    if (job.taskSequence.isEmpty) return 0;
    return job.taskTimesInMachines[job.taskSequence.first.value1]
            ?.inMinutes ??
        0;
  }

  void _initializeMachineLastSequence() {
    for (final machineId in machinesAvailability.keys) {
      _machineLastSequence[machineId] = null;
      _machineLastJob[machineId] = null;
    }
  }

  DateTime _adjustForWorkingSchedule(DateTime start) {
    TimeOfDay workingStart = workingSchedule.value1;
    TimeOfDay workingEnd = workingSchedule.value2;

    if (start.hour < workingStart.hour || (start.hour == workingStart.hour && start.minute < workingStart.minute)) {
      return DateTime(start.year, start.month, start.day, workingStart.hour, workingStart.minute);
    } else if (start.hour > workingEnd.hour || (start.hour == workingEnd.hour && start.minute > workingEnd.minute)) {
      return DateTime(start.year, start.month, start.day + 1, workingStart.hour, workingStart.minute);
    }
    return start;
  }

  DateTime _calculateEndWithSchedule(DateTime start, Duration duration) {
    if (duration <= Duration.zero) return start;

    final TimeOfDay workingStart = workingSchedule.value1;
    final TimeOfDay workingEnd = workingSchedule.value2;

    final DateTime probeDayStart = DateTime(
      start.year,
      start.month,
      start.day,
      workingStart.hour,
      workingStart.minute,
    );
    final DateTime probeDayEnd = DateTime(
      start.year,
      start.month,
      start.day,
      workingEnd.hour,
      workingEnd.minute,
    );
    if (!probeDayEnd.isAfter(probeDayStart)) {
      return start.add(duration);
    }

    DateTime current = start;
    Duration remaining = duration;
    int maxIterations = 10000; // Seguridad contra loops infinitos
    int iterations = 0;

    while (remaining > Duration.zero && iterations < maxIterations) {
      iterations++;

      final DateTime dayStart = DateTime(current.year, current.month, current.day, workingStart.hour, workingStart.minute);
      final DateTime dayEnd = DateTime(current.year, current.month, current.day, workingEnd.hour, workingEnd.minute);

      // Si current está antes del inicio del horario laboral, sáltalo al inicio
      if (current.isBefore(dayStart)) {
        current = dayStart;
      }

      // Si current está en o después del fin del horario laboral, sáltalo al siguiente día
      if (!current.isBefore(dayEnd)) {
        current = DateTime(current.year, current.month, current.day + 1, workingStart.hour, workingStart.minute);
      } else {
        // current está dentro del horario laboral: descuenta el tiempo disponible hoy
        final Duration availableToday = dayEnd.difference(current);
        if (remaining <= availableToday) {
          // El tiempo restante cabe en lo que queda de hoy
          return current.add(remaining);
        } else {
          // El tiempo restante excede lo disponible hoy, descuenta y salta al siguiente
          remaining -= availableToday;
          current = DateTime(current.year, current.month, current.day + 1, workingStart.hour, workingStart.minute);
        }
      }
    }

    return current;
  }

  /// Fits the ATCS parameters to this instance (see
  /// [AtcsParameters.calibrate]). A candidate here is a whole route, so p̄
  /// and s̄ are per route. The makespan estimate is the bottleneck machine's
  /// load plus its share of the changeovers.
  AtcsParameters _atcsParameters() {
    final int n = inputJobs.length;
    final double meanProcessing = inputJobs.fold<double>(
            0, (sum, job) => sum + _totalProcessingTime(job)) /
        n;
    final double meanSetup = meanPairwiseSetupMinutes<FlowShopInput>(
      inputJobs,
      (from, to) => to.taskSequence.fold<Duration>(
        Duration.zero,
        (sum, task) =>
            sum +
            _getSetupDuration(
              task.value2,
              to.sequenceId,
              from.sequenceId,
              currentJobId: to.jobId,
              previousJobId: from.jobId,
            ),
      ),
    );

    final Map<int, double> load = {};
    for (final job in inputJobs) {
      for (final task in job.taskSequence) {
        final Duration? p = job.taskTimesInMachines[task.value1];
        if (p == null) continue;
        load[task.value2] = (load[task.value2] ?? 0) + p.inSeconds / 60.0;
      }
    }
    final double bottleneck = load.values.fold(0.0, (a, b) => max(a, b));
    final int machineCount = max(load.length, 1);
    final double workMinutes = bottleneck + n * meanSetup / machineCount;

    return AtcsParameters.calibrate(
      start: startDate,
      dueDates: inputJobs.map((job) => job.dueDate),
      meanProcessingMinutes: meanProcessing,
      meanSetupMinutes: meanSetup,
      makespanMinutes: calendarMinutes(
        PreemptionEngine(workingSchedule: workingSchedule),
        startDate,
        Duration(minutes: workMinutes.round()),
      ),
    );
  }

  /* ---------- CDS & Johnson helpers ---------- */

  void cdsAlgorithm() {
    if (inputJobs.isEmpty) return;

    int numMachines = inputJobs.first.taskSequence.length;

    if (numMachines == 2) {
      _applyJohnsonRule(inputJobs);
      return;
    }

    List<FlowShopInput> bestSequence = [];
    int bestMakespan = double.maxFinite.toInt();

    for (int k = 1; k < numMachines; k++) {
      List<FlowShopInput> tempJobs = inputJobs.map((job) {
        Duration sumA = Duration.zero;
        Duration sumB = Duration.zero;

        for (int i = 0; i < k; i++) {
          int taskId = job.taskSequence[i].value1;
          sumA += job.taskTimesInMachines[taskId]!;
        }

        for (int i = k; i < numMachines; i++) {
          int taskId = job.taskSequence[i].value1;
          sumB += job.taskTimesInMachines[taskId]!;
        }

        Map<int, Duration> reducedTimes = {0: sumA, 1: sumB};

        return FlowShopInput(
          job.jobId,
          job.sequenceId,
          job.dueDate,
          job.priority,
          job.availableDate,
          [const Tuple2(0, 0), const Tuple2(1, 1)],
          reducedTimes,
        );
      }).toList();

      List<FlowShopInput> ordered = _getJohnsonOrderedJobs(tempJobs);
      List<int> orderedIds = ordered.map((e) => e.jobId).toList();

      List<FlowShopInput> orderedOriginal = orderedIds.map((id) => inputJobs.firstWhere((job) => job.jobId == id)).toList();

      int makespan = _calculateMakespan(orderedOriginal);

      if (makespan < bestMakespan) {
        bestMakespan = makespan;
        bestSequence = orderedOriginal;
      }
    }

    inputJobs = bestSequence;
    _scheduleInOrder();
    print("Optimal sequence: ${bestSequence.map((job) => job.jobId).toList()}");
    print("Optimal makespan: $bestMakespan");
  }

  void _applyJohnsonRule(List<FlowShopInput> jobs) {
    List<FlowShopInput> conjuntoI = [];
    List<FlowShopInput> conjuntoII = [];

    for (var job in jobs) {
      Duration a = job.taskTimesInMachines[job.taskSequence[0].value1]!;
      Duration b = job.taskTimesInMachines[job.taskSequence[1].value1]!;
      if (a <= b) {
        conjuntoI.add(job);
      } else {
        conjuntoII.add(job);
      }
    }

    conjuntoI.sort((a, b) => a.taskTimesInMachines[a.taskSequence[0].value1]!.compareTo(b.taskTimesInMachines[b.taskSequence[0].value1]!));
    conjuntoII.sort((a, b) => b.taskTimesInMachines[b.taskSequence[1].value1]!.compareTo(a.taskTimesInMachines[a.taskSequence[1].value1]!));

    inputJobs = [...conjuntoI, ...conjuntoII];
    _scheduleInOrder();
  }

  List<FlowShopInput> _getJohnsonOrderedJobs(List<FlowShopInput> jobs) {
    List<FlowShopInput> conjuntoI = [];
    List<FlowShopInput> conjuntoII = [];

    for (var job in jobs) {
      Duration a = job.taskTimesInMachines[0]!;
      Duration b = job.taskTimesInMachines[1]!;
      if (a <= b) {
        conjuntoI.add(job);
      } else {
        conjuntoII.add(job);
      }
    }

    conjuntoI.sort((a, b) => a.taskTimesInMachines[0]!.compareTo(b.taskTimesInMachines[0]!));
    conjuntoII.sort((a, b) => b.taskTimesInMachines[1]!.compareTo(a.taskTimesInMachines[1]!));
    return [...conjuntoI, ...conjuntoII];
  }

  int _calculateMakespan(List<FlowShopInput> jobSequence) {
    Map<int, DateTime> currentMachineAvailability = {};
    Map<int, int?> currentMachineSequence = {};
    Map<int, int?> currentMachineJob = {};

    for (var job in jobSequence) {
      for (var task in job.taskSequence) {
        final machineId = task.value2;
        currentMachineAvailability.putIfAbsent(machineId, () => startDate);
        currentMachineSequence.putIfAbsent(machineId, () => null);
        currentMachineJob.putIfAbsent(machineId, () => null);
      }
    }

    DateTime makespanEndTime = startDate;

    for (var job in jobSequence) {
      DateTime jobStartTime = job.availableDate;

      for (var task in job.taskSequence) {
        int taskId = task.value1;
        int machineId = task.value2;
        Duration duration = job.taskTimesInMachines[taskId]!;

        DateTime machineAvailable = currentMachineAvailability[machineId] ?? startDate;
        DateTime startTime = jobStartTime.isAfter(machineAvailable) ? jobStartTime : machineAvailable;
        startTime = _adjustForWorkingSchedule(startTime);

        final int? previousSequence = currentMachineSequence[machineId];
        final int? previousJob = currentMachineJob[machineId];
        final Duration setupDuration = _getSetupDuration(
          machineId,
          job.sequenceId,
          previousSequence,
          currentJobId: job.jobId,
          previousJobId: previousJob,
        );
        final Duration totalDuration = duration + setupDuration;

        DateTime endTime = _calculateEndWithSchedule(startTime, totalDuration);

        currentMachineAvailability[machineId] = endTime;
        currentMachineSequence[machineId] = job.sequenceId;
        currentMachineJob[machineId] = job.jobId;
        jobStartTime = endTime;
      }

      makespanEndTime = jobStartTime.isAfter(makespanEndTime) ? jobStartTime : makespanEndTime;
    }

    return makespanEndTime.difference(startDate).inMinutes;
  }

  /* ---------- Genetic algorithm (Flow Shop sequencing) ---------- */

  /// Genetic algorithm on the job permutation, the standard encoding for the
  /// permutation flow shop (Reeves, 1995; Ruiz & Maroto, 2005), run by the
  /// shared engine. Each permutation is decoded with the same placement the
  /// rules use (setups, shifts, rests, maintenance), so the GA evaluates
  /// exactly what gets scheduled. Fitness: the objective chosen in
  /// [settings] (makespan by default).
  void scheduleGeneticAlgorithm({GeneticParams settings = const GeneticParams()}) {
    final jobs = List<FlowShopInput>.of(inputJobs);
    if (jobs.isEmpty) return;
    final availability0 = Map<int, DateTime>.of(machinesAvailability);
    final usage0 = Map<int, Duration>.of(_machineContinuousUsage);
    final lastSequence0 = Map<int, int?>.of(_machineLastSequence);
    final lastJob0 = Map<int, int?>.of(_machineLastJob);

    void decode(List<int> permutation) {
      machinesAvailability
        ..clear()
        ..addAll(availability0);
      _machineContinuousUsage
        ..clear()
        ..addAll(usage0);
      _machineLastSequence
        ..clear()
        ..addAll(lastSequence0);
      _machineLastJob
        ..clear()
        ..addAll(lastJob0);
      output = [];
      inputJobs = [for (final i in permutation) jobs[i]];
      _scheduleInOrder();
    }

    double fitness(List<int> permutation) {
      try {
        decode(permutation);
      } on SchedulingHorizonException {
        return double.infinity;
      }
      if (output.length < jobs.length) return double.infinity;
      final done = completionByJob<FlowShopOutput>(
          output, (o) => o.jobId, (o) => o.endTime);
      return scheduleObjectiveValue(
        settings.objective,
        [
          for (final j in jobs)
            JobCompletion(j.availableDate, j.dueDate, done[j.jobId]!),
        ],
        startDate,
      );
    }

    // Seeds: the order received, EDD and the first-station SPT order.
    final identity = List<int>.generate(jobs.length, (i) => i);
    int byId(int a, int b) => jobs[a].jobId.compareTo(jobs[b].jobId);
    final edd = List<int>.of(identity)
      ..sort((a, b) {
        final c = jobs[a].dueDate.compareTo(jobs[b].dueDate);
        return c != 0 ? c : byId(a, b);
      });
    final spt = List<int>.of(identity)
      ..sort((a, b) {
        final c = _firstStageTime(jobs[a]).compareTo(_firstStageTime(jobs[b]));
        return c != 0 ? c : byId(a, b);
      });

    final result = runGenetic<List<int>>(
      seeds: [identity, edd, spt],
      randomIndividual: (r) => List<int>.of(identity)..shuffle(r),
      fitness: fitness,
      crossover: orderCrossover,
      mutate: insertionMutation,
      key: (p) => p.join(','),
      settings: settings,
    );
    print("GENETICS flow shop: ${settings.objective.label} = "
        "${result.bestFitness.toStringAsFixed(1)} tras ${result.generations} generaciones");
    decode(result.best);
  }

  /// Búsqueda tabú sobre la permutación de trabajos (ramas insert y swap).
  void tabuSearchRule({required TabuParams params}) {
    final TabuObjective objective = params.objective;
    final List<FlowShopInput> receivedJobs = List<FlowShopInput>.of(inputJobs);
    final int n = receivedJobs.length;
    if (n == 0) return;

    final Random random = Random(params.seed);

    // Dos relojes, como en flexible_flow_shop.dart: [setupWatch] mide las
    // semillas y [watch] SOLO la búsqueda; el presupuesto corre sobre [watch].
    final Stopwatch setupWatch = Stopwatch()..start();
    final Stopwatch watch = Stopwatch();

    final int maxIterations = params.maxIterations.clamp(1, 100000);
    final int timeBudgetMs = params.timeBudgetMs.clamp(100, 600000);
    final int jobSamples = params.interJobSamples.clamp(1, n);
    final int swapSamples = params.intraAttempts.clamp(1, 100000);

    const int minTenure = 5;
    const int maxTenure = 12;
    const int shortTenure = 2; // al intensificar
    const int s1 = 15; // estancamiento -> intensificar
    const int s2 = 45; // estancamiento -> diversificar

    // Estado inicial de las máquinas: cada decodificación parte de aquí,
    // igual que el decode del genético.
    final availability0 = Map<int, DateTime>.of(machinesAvailability);
    final usage0 = Map<int, Duration>.of(_machineContinuousUsage);
    final lastSequence0 = Map<int, int?>.of(_machineLastSequence);
    final lastJob0 = Map<int, int?>.of(_machineLastJob);
    final int machineCount = availability0.length;
    final Map<int, FlowShopInput> jobById = {
      for (final job in receivedJobs) job.jobId: job,
    };

    void reset() {
      machinesAvailability
        ..clear()
        ..addAll(availability0);
      _machineContinuousUsage
        ..clear()
        ..addAll(usage0);
      _machineLastSequence
        ..clear()
        ..addAll(lastSequence0);
      _machineLastJob
        ..clear()
        ..addAll(lastJob0);
      output = [];
    }

    /// Programa [permutation] desde el estado inicial y devuelve su costo.
    /// Lanza SchedulingHorizonException si no cabe en el calendario.
    _FlowShopTabuCost decode(List<FlowShopInput> permutation) {
      reset();
      inputJobs = List<FlowShopInput>.of(permutation);
      _scheduleInOrder();
      return _tabuCost(objective, jobById, machineCount);
    }

    // ── Checkpoints ────────────────────────────────────────────────────────
    // Programar el trabajo k solo depende del estado que dejaron los k
    // anteriores, así que dos permutaciones con el mismo prefijo π[0..from−1]
    // tienen el mismo horario en ese prefijo. Cada solución guarda el estado
    // antes de cada posición, y un vecino arranca en checkpoints[from]: solo
    // se programan n − from trabajos en vez de n.

    _FlowShopDecodeState snapshot() => _FlowShopDecodeState(
          Map<int, DateTime>.of(machinesAvailability),
          Map<int, Duration>.of(_machineContinuousUsage),
          Map<int, int?>.of(_machineLastSequence),
          Map<int, int?>.of(_machineLastJob),
        );

    void restore(_FlowShopDecodeState state) {
      machinesAvailability
        ..clear()
        ..addAll(state.availability);
      _machineContinuousUsage
        ..clear()
        ..addAll(state.usage);
      _machineLastSequence
        ..clear()
        ..addAll(state.lastSequence);
      _machineLastJob
        ..clear()
        ..addAll(state.lastJob);
    }

    /// Evalúa [permutation] reutilizando de [base] las posiciones
    /// 0..from−1, que deben ser iguales en las dos. Solo devuelve el costo:
    /// es lo que se usa para cada vecino.
    _FlowShopTabuCost decodeFrom(
        List<FlowShopInput> permutation, int from, _FlowShopTabuSolution base) {
      restore(base.checkpoints[from]);
      output = List<FlowShopOutput>.of(base.schedule.take(from));
      for (int k = from; k < n; k++) {
        _assignJobToMachines(permutation[k]);
      }
      return _tabuCost(objective, jobById, machineCount);
    }

    /// Programa [permutation] y la devuelve como solución con sus
    /// checkpoints. Sin [base] (o con from = 0) parte del estado inicial;
    /// con [base], reutiliza sus posiciones 0..from−1. Se usa para las
    /// semillas, el arranque aleatorio, la perturbación y el movimiento
    /// elegido en cada iteración.
    _FlowShopTabuSolution solve(List<FlowShopInput> permutation,
        {int from = 0, _FlowShopTabuSolution? base}) {
      final List<_FlowShopDecodeState> checkpoints;
      if (base == null || from == 0) {
        reset();
        checkpoints = [];
      } else {
        restore(base.checkpoints[from]);
        output = List<FlowShopOutput>.of(base.schedule.take(from));
        checkpoints = List<_FlowShopDecodeState>.of(
            base.checkpoints.take(from));
      }
      for (int k = (base == null ? 0 : from); k < n; k++) {
        checkpoints.add(snapshot());
        _assignJobToMachines(permutation[k]);
      }
      checkpoints.add(snapshot());
      return _FlowShopTabuSolution(
        List<FlowShopInput>.of(permutation),
        _tabuCost(objective, jobById, machineCount),
        checkpoints,
        List<FlowShopOutput>.of(output),
      );
    }

    // Tardanza promedio se busca como Σ Tj (mismo óptimo, más resolución) y
    // solo se divide entre n al mostrarla.
    int reported(_FlowShopTabuCost cost) =>
        objective == TabuObjective.averageTardiness
            ? (cost.value / n).round()
            : cost.value;

    bool isFullPermutation(List<FlowShopInput> permutation) =>
        permutation.length == n &&
        permutation.map((j) => j.jobId).toSet().length == n;

    // ── Semillas: cada regla corre sobre el orden recibido ─────────────────
    // Su orden de entrada (inputJobs después de la regla) entra como
    // semilla. CDS solo con 2+ estaciones.
    final Map<String, void Function()> rules = {
      'SPT': sptRule,
      'LPT': lptRule,
      'EDD': eddRule,
      'FIFO': fifoRule,
      'WSPT': wsptRule,
      'LWR': lwrRule,
      'MWR': mwrRule,
      if (receivedJobs.first.taskSequence.length >= 2) 'CDS': cdsAlgorithm,
      'MS': msRule,
      'CR': crRule,
      'ATCS': atcRule,
    };

    final Map<String, List<FlowShopInput>> seeds = {
      'RECIBIDO': List<FlowShopInput>.of(receivedJobs),
    };

    for (final rule in rules.entries) {
      reset();
      inputJobs = List<FlowShopInput>.of(receivedJobs);
      try {
        rule.value();
      } on SchedulingHorizonException {
        print('[TABU FS] regla ${rule.key} no cabe en el calendario, se descarta');
        continue;
      }
      if (!isFullPermutation(inputJobs) || output.length != n) continue;
      seeds[rule.key] = List<FlowShopInput>.of(inputJobs);
    }

    // ── Decodificar cada semilla con _scheduleInOrder · gana la mejor ──────
    _FlowShopTabuSolution? seedBest;
    String? seedBestName;
    for (final seed in seeds.entries) {
      try {
        // solve: además del costo deja los checkpoints.
        final _FlowShopTabuSolution solution = solve(seed.value);
        final _FlowShopTabuCost cost = solution.cost;
        print('[TABU FS semilla] ${seed.key} · '
            '${objective.label}=${reported(cost)} ${objective.unit} '
            '(flujo ${cost.flow} min)');
        if (seedBest == null || cost < seedBest.cost) {
          seedBest = solution;
          seedBestName = seed.key;
        }
      } on SchedulingHorizonException {
        print('[TABU FS semilla] ${seed.key} · no cabe en el calendario, se descarta');
      }
    }

    // Ninguna semilla cabe: se programa el orden recibido y se deja que la
    // excepción suba, igual que con cualquier otra regla.
    final _FlowShopTabuSolution? seedWinner = seedBest;
    if (seedWinner == null) {
      reset();
      inputJobs = List<FlowShopInput>.of(receivedJobs);
      _scheduleInOrder();
      return;
    }

    // ── Punto de partida: mejor semilla o π aleatoria ──────────────────────
    // Con randomStart se usa Random(seed + 1), aparte del de la búsqueda,
    // para que la π sea reproducible.
    _FlowShopTabuSolution best = seedWinner;
    if (params.randomStart) {
      final List<FlowShopInput> randomPermutation =
          List<FlowShopInput>.of(receivedJobs)..shuffle(Random(params.seed + 1));
      try {
        best = solve(randomPermutation); // con checkpoints
        seedBestName = 'ALEATORIA';
        print('[TABU FS] arranque aleatorio · '
            '${objective.label}=${reported(best.cost)} ${objective.unit}');
      } on SchedulingHorizonException {
        print('[TABU FS] la π aleatoria no cabe en el calendario; '
            'arranca desde la mejor semilla');
      }
    }

    _FlowShopTabuSolution current = best;
    final _FlowShopTabuCost initialCost = best.cost;

    final Map<String, int> tabuList = {};
    final Map<String, int> moveFrequency = {}; // memoria de largo plazo
    int noImprove = 0;
    int iter = 0;
    bool intensifying = false;
    bool timeUp() => watch.elapsedMilliseconds >= timeBudgetMs;

    /// Evalúa un vecino y le aplica el filtro tabú con aspiración. Devuelve
    /// el mejor admisible entre [bestSoFar] y este.
    _FlowShopTabuMove? admit(
      List<FlowShopInput> trial,
      int from,
      String attribute,
      String tabuOnApply,
      _FlowShopTabuMove? bestSoFar,
    ) {
      final _FlowShopTabuCost cost;
      try {
        // Desde el checkpoint de current, no desde cero.
        cost = decodeFrom(trial, from, current);
        if (FlowShop.verifyCheckpoints && from > 0) {
          // Comparación contra el camino de siempre (reset + _scheduleInOrder).
          final _FlowShopTabuCost full = decode(trial);
          if (full.compareTo(cost) != 0) {
            throw StateError('[TABU FS] checkpoint en la posición $from: '
                '${cost.value}/${cost.flow} ≠ decodificación completa '
                '${full.value}/${full.flow}');
          }
        }
      } on SchedulingHorizonException {
        return bestSoFar; // no cabe en el calendario: vecino no factible
      }
      final bool isTabu = (tabuList[attribute] ?? -1) > iter;
      final bool aspiration = cost < best.cost;
      if (isTabu && !aspiration) return bestSoFar;
      if (bestSoFar != null && !(cost < bestSoFar.cost)) return bestSoFar;
      return _FlowShopTabuMove(
        permutation: trial,
        cost: cost,
        attribute: attribute,
        tabuOnApply: tabuOnApply,
        from: from,
      );
    }

    /// Rama insert: k trabajos (sorteados con peso = su aporte al objetivo
    /// + 1) prueban todas las demás posiciones.
    _FlowShopTabuMove? bestInsertMove() {
      final List<FlowShopInput> pi = current.permutation;
      _FlowShopTabuMove? bestMove;
      // Sorteo ponderado: con tardanza, los trabajos tarde entran más
      // seguido que los que ya van a tiempo.
      final List<int> positions = _tabuSampleWeighted(
          [for (final job in pi) current.cost.contributionByJob[job.jobId] ?? 0],
          jobSamples,
          random);
      final Set<int> sampled = positions.toSet();

      for (final int a in positions) {
        final FlowShopInput originalNeighbour = a > 0 ? pi[a - 1] : pi[1];
        for (int b = 0; b < n; b++) {
          if (b == a) continue;
          // Mover a → a−1 es lo mismo que mover a−1 → a.
          if (b == a - 1 && sampled.contains(a - 1)) continue;
          if (timeUp()) return bestMove;

          final List<FlowShopInput> trial = List<FlowShopInput>.of(pi);
          final FlowShopInput moved = trial.removeAt(a);
          trial.insert(b, moved);
          final FlowShopInput neighbour = b > 0 ? trial[b - 1] : trial[1];

          // Antes de min(a, b) la permutación no cambia.
          bestMove = admit(trial, min(a, b), _tabuPair(moved, neighbour),
              _tabuPair(moved, originalNeighbour), bestMove);
        }
      }
      return bestMove;
    }

    /// Rama swap: m pares (a, b) cercanos en π (ventana max(5, 0,3·n)).
    _FlowShopTabuMove? bestSwapMove() {
      final List<FlowShopInput> pi = current.permutation;
      _FlowShopTabuMove? bestMove;
      final int window = max(5, (n * 0.3).round());
      final List<int> pairs = [
        for (int a = 0; a < n; a++)
          for (int b = a + 1; b <= min(a + window, n - 1); b++) a * n + b,
      ];

      for (final int pair in _tabuSample(pairs, swapSamples, random)) {
        final int a = pair ~/ n;
        final int b = pair % n;
        if (timeUp()) return bestMove;

        final List<FlowShopInput> trial = List<FlowShopInput>.of(pi);
        trial[a] = pi[b];
        trial[b] = pi[a];
        final String attribute = _tabuPair(pi[a], pi[b]);
        // Antes de a (a < b) la permutación no cambia.
        bestMove = admit(trial, a, attribute, attribute, bestMove);
      }
      return bestMove;
    }

    // Termina la preparación: desde aquí corre el presupuesto de tiempo.
    setupWatch.stop();
    watch.start();

    // Con menos de 2 trabajos no hay permutación que cambiar.
    while (n >= 2 && iter < maxIterations && !timeUp()) {
      final _FlowShopTabuMove? insertMove = bestInsertMove();
      final _FlowShopTabuMove? swapMove = bestSwapMove();

      // Mejor vecino admisible: insert vs swap; empate = insert.
      _FlowShopTabuMove? chosen;
      if (insertMove != null && swapMove != null) {
        chosen = swapMove.cost < insertMove.cost ? swapMove : insertMove;
      } else {
        chosen = insertMove ?? swapMove;
      }

      if (chosen == null) {
        noImprove++;
      } else {
        // Se vuelve a programar desde chosen.from para guardar los checkpoints
        // del nuevo current (da el mismo costo que al evaluarlo).
        current = solve(chosen.permutation, from: chosen.from, base: current);
        if (FlowShop.verifyCheckpoints &&
            current.cost.compareTo(chosen.cost) != 0) {
          throw StateError('[TABU FS] el movimiento aplicado no da el costo '
              'evaluado: ${current.cost.value} ≠ ${chosen.cost.value}');
        }

        final int tenure = intensifying
            ? shortTenure
            : minTenure + random.nextInt(maxTenure - minTenure + 1);
        tabuList[chosen.attribute] = iter + tenure;
        tabuList[chosen.tabuOnApply] = iter + tenure;
        moveFrequency[chosen.attribute] =
            (moveFrequency[chosen.attribute] ?? 0) + 1;
        if (iter % 25 == 0) {
          tabuList.removeWhere((_, expiration) => expiration <= iter);
        }

        if (current.cost < best.cost) {
          best = current;
          noImprove = 0;
          intensifying = false;
        } else {
          noImprove++;
        }
      }

      // ── Control de estancamiento ──
      if (noImprove == s1) {
        current = best; // volver a best, tenencia corta
        intensifying = true;
      } else if (noImprove >= s2) {
        // Penaliza los 5 atributos más frecuentes (2·maxTenure) y perturba
        // best con max(2, n/6) inserts aleatorios.
        tabuList.clear();
        final frequentAttributes = moveFrequency.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        for (final entry in frequentAttributes.take(5)) {
          tabuList[entry.key] = iter + maxTenure * 2;
        }
        moveFrequency.updateAll((_, count) => count ~/ 2);
        moveFrequency.removeWhere((_, count) => count == 0);

        final List<FlowShopInput> perturbed =
            List<FlowShopInput>.of(best.permutation);
        for (int p = 0; p < max(2, n ~/ 6); p++) {
          final FlowShopInput job = perturbed.removeAt(random.nextInt(n));
          perturbed.insert(random.nextInt(n), job);
        }
        try {
          current = solve(perturbed); // con checkpoints
        } on SchedulingHorizonException {
          current = best; // la perturbación no cabe: se sigue desde best
        }
        noImprove = 0;
        intensifying = false;
      }

      iter++;
    }
    watch.stop(); // solo cuenta la búsqueda, sin el commit final

    // ── Commit: decodifica best y deja output y el estado de las máquinas ──
    final _FlowShopTabuCost finalCost = decode(best.permutation);
    // El commit decodifica desde cero: si no da lo mismo que la búsqueda (con
    // checkpoints), algo se desalineó.
    if (finalCost.compareTo(best.cost) != 0) {
      print('[TABU FS] AVISO: el horario comiteado (${finalCost.value}) no '
          'coincide con el evaluado (${best.cost.value})');
      if (FlowShop.verifyCheckpoints) {
        throw StateError('[TABU FS] commit ${finalCost.value} ≠ búsqueda '
            '${best.cost.value}');
      }
    }
    

    tabuStats = TabuRunStats(
      iterations: iter,
      maxIterations: maxIterations,
      elapsedMs: watch.elapsedMilliseconds,
      timeBudgetMs: timeBudgetMs,
      objective: objective,
      initialValue: reported(initialCost),
      bestValue: reported(finalCost),
      stoppedByTime: iter < maxIterations && n >= 2,
    );
    final String mejora = tabuStats!.improvementPercent.toStringAsFixed(1);
    print('[TABU FS] n=$n · semilla ganadora=$seedBestName · '
        'iteraciones=$iter/$maxIterations · '
        'semillas ${setupWatch.elapsedMilliseconds} ms · '
        'busqueda ${watch.elapsedMilliseconds} ms');
    print('[TABU FS] ${objective.label}: ${reported(initialCost)} → '
        '${reported(finalCost)} ${objective.unit} ($mejora% de mejora)');
  }

  /// Costo del horario que está en [output] para [objective]. Ociosidad =
  /// m·Cmax − ocupación (procesamiento + alistamiento), como en
  /// flexible_flow_shop.dart.
  _FlowShopTabuCost _tabuCost(
    TabuObjective objective,
    Map<int, FlowShopInput> jobById,
    int machineCount,
  ) {
    Duration flow = Duration.zero;
    Duration tardiness = Duration.zero;
    Duration weightedTardiness = Duration.zero;
    Duration earliness = Duration.zero;
    Duration busy = Duration.zero;
    int? maxLatenessMinutes;
    int tardyJobs = 0;
    DateTime lastEnd = startDate;
    // Aporte de cada trabajo al objetivo (peso de la rama insert). Misma tabla
    // que flexible_flow_shop.dart: un trabajo a tiempo no aporta a los
    // objetivos de tardanza, uno tarde no aporta al adelanto, y
    // flujo/Cmax/ociosidad usan el flujo del trabajo.
    final Map<int, int> contribution = {};
    final Map<int, int> latenessByJob = {};

    for (final out in output) {
      final FlowShopInput? job = jobById[out.jobId];
      final DateTime release = job?.availableDate ?? startDate;
      flow += out.endTime.difference(release); // Cj − rj
      final int flowMinutesJob = out.endTime.difference(release).inMinutes;
      if (out.endTime.isAfter(out.dueDate)) {
        final Duration late = out.endTime.difference(out.dueDate);
        final int weight = job?.priority ?? 1;
        tardiness += late;
        weightedTardiness += late * weight;
        tardyJobs++;
        contribution[out.jobId] = switch (objective) {
          TabuObjective.totalTardiness ||
          TabuObjective.averageTardiness =>
            late.inMinutes,
          TabuObjective.totalWeightedTardiness => weight * late.inMinutes,
          TabuObjective.tardyJobs => 1,
          TabuObjective.totalEarliness => 0,
          _ => flowMinutesJob, // flujo, Cmax, ociosidad (Lmax: abajo)
        };
      } else {
        final Duration early = out.dueDate.difference(out.endTime);
        earliness += early;
        contribution[out.jobId] = switch (objective) {
          TabuObjective.totalEarliness => early.inMinutes,
          TabuObjective.totalTardiness ||
          TabuObjective.averageTardiness ||
          TabuObjective.totalWeightedTardiness ||
          TabuObjective.tardyJobs =>
            0,
          _ => flowMinutesJob, // flujo, Cmax, ociosidad (Lmax: abajo)
        };
      }
      final int lateness = out.endTime.difference(out.dueDate).inMinutes;
      latenessByJob[out.jobId] = lateness;
      if (maxLatenessMinutes == null || lateness > maxLatenessMinutes) {
        maxLatenessMinutes = lateness;
      }
      if (out.endTime.isAfter(lastEnd)) lastEnd = out.endTime;

      for (final segments in out.segmentsByMachine.values) {
        for (final s in segments) {
          busy += s.duration;
        }
      }
      for (final segments in out.setupSegmentsByMachine.values) {
        for (final s in segments) {
          busy += s.duration;
        }
      }
    }

    final int flowMinutes = flow.inMinutes;
    final int cmaxMinutes = lastEnd.difference(startDate).inMinutes;
    final int value = switch (objective) {
      TabuObjective.totalFlow => flowMinutes,
      TabuObjective.makespan => cmaxMinutes,
      TabuObjective.totalTardiness => tardiness.inMinutes,
      TabuObjective.tardyJobs => tardyJobs,
      TabuObjective.totalEarliness => earliness.inMinutes,
      TabuObjective.totalWeightedTardiness => weightedTardiness.inMinutes,
      TabuObjective.averageTardiness => tardiness.inMinutes,
      TabuObjective.maxLateness => maxLatenessMinutes ?? 0,
      TabuObjective.idle => machineCount * cmaxMinutes - busy.inMinutes,
    };

    // Lmax: pesa Lj − min Lj, así los trabajos más cerca de fijar el máximo se
    // mueven más, aunque todos terminen a tiempo.
    if (objective == TabuObjective.maxLateness && latenessByJob.isNotEmpty) {
      final int minLateness = latenessByJob.values.reduce(min);
      latenessByJob.forEach((jobId, lateness) {
        contribution[jobId] = lateness - minLateness;
      });
    }
    return _FlowShopTabuCost(value, flowMinutes, contribution);
  }

  /// Atributo tabú par:(Ja, Jb), sin orden, por jobId.
  String _tabuPair(FlowShopInput a, FlowShopInput b) {
    final int lo = min(a.jobId, b.jobId);
    final int hi = max(a.jobId, b.jobId);
    return 'par:${lo}_$hi';
  }

  /// Toma [k] elementos distintos de [items] (Fisher–Yates parcial con el
  /// [random] de la corrida) y los devuelve en orden ascendente. Con
  /// k ≥ items.length devuelve [items] tal cual.
  List<int> _tabuSample(List<int> items, int k, Random random) {
    if (k >= items.length) return items;
    final List<int> pool = List<int>.of(items);
    for (int i = 0; i < k; i++) {
      final int j = i + random.nextInt(pool.length - i);
      final int tmp = pool[i];
      pool[i] = pool[j];
      pool[j] = tmp;
    }
    return pool.sublist(0, k)..sort();
  }

  /// Toma [k] posiciones distintas de 0..n−1 (n = contribution.length) con
  /// probabilidad proporcional a contribution + 1 (el +1 para que ningún
  /// trabajo quede en probabilidad cero) y las devuelve en orden ascendente.
  /// Mismo esquema que _sampleWeightedPositions en flexible_flow_shop.dart. Con
  /// k ≥ n devuelve todas y no consume [random].
  List<int> _tabuSampleWeighted(List<int> contribution, int k, Random random) {
    final int n = contribution.length;
    if (k >= n) return List<int>.generate(n, (i) => i);

    final List<int> pool = List<int>.generate(n, (i) => i);
    // max(1, ·): un aporte negativo no puede dejar un peso ≤ 0.
    final List<int> weights = [for (final c in contribution) max(1, c + 1)];
    final List<int> chosen = [];
    for (int picked = 0; picked < k; picked++) {
      final int total = weights.fold(0, (sum, w) => sum + w);
      // nextDouble y no nextInt: nextInt solo acepta hasta 2^32, y la suma
      // de aportes en minutos podría pasarse en pedidos grandes.
      double target = random.nextDouble() * total;
      int idx = 0;
      while (idx < weights.length - 1 && target >= weights[idx]) {
        target -= weights[idx];
        idx++;
      }
      chosen.add(pool[idx]);
      pool.removeAt(idx);
      weights.removeAt(idx);
    }
    return chosen..sort();
  }
}

/// Punto de entrada del isolate (FlowShopAdapter lo corre con compute).
/// Recibe y devuelve solo tipos primitivos, igual que openShopSchedule y
/// flexibleJobShopSchedule: {'output': [...], 'tabuStats': {...} o null}.
Map<String, dynamic> flowShopSchedule(Map<String, dynamic> payload) {
  final startDate =
      DateTime.fromMillisecondsSinceEpoch(payload['startDate'] as int);
  final workingSchedule = Tuple2(
    TimeOfDay(
        hour: payload['workingStartHour'] as int,
        minute: payload['workingStartMinute'] as int),
    TimeOfDay(
        hour: payload['workingEndHour'] as int,
        minute: payload['workingEndMinute'] as int),
  );

  final List<FlowShopInput> inputJobs =
      (payload['inputJobs'] as List<dynamic>).map((jobData) {
    final jd = Map<String, dynamic>.from(jobData as Map);
    // La lista conserva el orden de las estaciones.
    final List<Tuple2<int, int>> taskSequence =
        (jd['taskSequence'] as List<dynamic>).map((taskData) {
      final td = Map<String, dynamic>.from(taskData as Map);
      return Tuple2(td['taskId'] as int, td['machineId'] as int);
    }).toList();
    final Map<int, Duration> taskTimes =
        (jd['taskTimes'] as Map<dynamic, dynamic>).map((key, value) =>
            MapEntry(key as int, Duration(milliseconds: value as int)));
    final Map<int, bool> interruptibleByTask =
        (jd['interruptibleByTask'] as Map<dynamic, dynamic>)
            .map((key, value) => MapEntry(key as int, value as bool));

    return FlowShopInput(
      jd['jobId'] as int,
      jd['sequenceId'] as int,
      DateTime.fromMillisecondsSinceEpoch(jd['dueDate'] as int),
      jd['priority'] as int,
      DateTime.fromMillisecondsSinceEpoch(jd['availableDate'] as int),
      taskSequence,
      taskTimes,
      interruptibleByTask: interruptibleByTask,
    );
  }).toList();

  final machinesAvailability =
      (payload['machinesAvailability'] as Map<dynamic, dynamic>).map(
          (key, value) => MapEntry(
              key as int, DateTime.fromMillisecondsSinceEpoch(value as int)));

  final machineInactivities = <int, List<MachineInactivityEntity>>{};
  for (final entry
      in (payload['machineInactivities'] as Map<dynamic, dynamic>).entries) {
    final machineId = entry.key as int;
    final list = (entry.value as List<dynamic>);
    machineInactivities[machineId] = list
        .map((item) {
          final map = Map<String, dynamic>.from(item as Map);
          return MachineInactivityEntity(
            machineId: map['machineId'] as int,
            name: map['name'] as String,
            weekdays: (map['weekdays'] as List<dynamic>)
                .map((w) => Weekday.values[w as int])
                .toSet(),
            startTime: Duration(minutes: map['startTimeMinutes'] as int),
            duration: Duration(minutes: map['durationMinutes'] as int),
          );
        })
        .cast<MachineInactivityEntity>()
        .toList();
  }

  final machineContinueCapacity =
      (payload['machineContinueCapacity'] as Map<dynamic, dynamic>)
          .map((key, value) => MapEntry(key as int, value as int));

  final machineRestTime = <int, Duration?>{};
  for (final entry
      in (payload['machineRestTime'] as Map<dynamic, dynamic>).entries) {
    machineRestTime[entry.key as int] =
        entry.value == null ? null : Duration(milliseconds: entry.value as int);
  }

  final stateSetupMatrix = payload['stateSetupMatrix'] == null
      ? null
      : (payload['stateSetupMatrix'] as Map<dynamic, dynamic>).map(
          (key, value) => MapEntry(
            key as int,
            (Map<dynamic, dynamic>.from(value as Map)).map(
              (prev, curr) => MapEntry(
                prev as String,
                (Map<dynamic, dynamic>.from(curr as Map)).map((next, minutes) =>
                    MapEntry(next as String, minutes as int)),
              ),
            ),
          ),
        );

  final jobStates = payload['jobStates'] == null
      ? null
      : (payload['jobStates'] as Map<dynamic, dynamic>).map(
          (key, value) => MapEntry(
            key as int,
            (Map<dynamic, dynamic>.from(value as Map))
                .map((mKey, state) => MapEntry(mKey as int, state as String)),
          ),
        );

  final initialMachineState = payload['initialMachineState'] == null
      ? const <int, String>{}
      : (payload['initialMachineState'] as Map<dynamic, dynamic>)
          .map((key, value) => MapEntry(key as int, value as String));

  // TabuParams viaja en primitivos, como el resto del payload.
  final rawTabu = payload['tabuParams'] as Map<dynamic, dynamic>?;
  final TabuParams tabuParams = rawTabu == null
      ? const TabuParams()
      : TabuParams(
          maxIterations: rawTabu['maxIterations'] as int,
          intraAttempts: rawTabu['intraAttempts'] as int,
          interJobSamples: rawTabu['interJobSamples'] as int,
          maxDestinations: rawTabu['maxDestinations'] as int,
          timeBudgetMs: rawTabu['timeBudgetMs'] as int,
          seed: rawTabu['seed'] as int,
          randomStart: rawTabu['randomStart'] as bool,
          objective:
              TabuObjective.values.byName(rawTabu['objective'] as String),
        );

  final FlowShop flowShop = FlowShop(
    startDate,
    workingSchedule,
    inputJobs,
    machinesAvailability,
    payload['rule'] as String,
    stateSetupMatrix: stateSetupMatrix,
    jobStates: jobStates,
    initialMachineState: initialMachineState,
    machineInactivities: machineInactivities,
    machineContinueCapacity: machineContinueCapacity,
    machineRestTime: machineRestTime,
    geneticParams: GeneticParams.fromMap(
        payload['geneticParams'] as Map<dynamic, dynamic>?),
    userSequence: (payload['userSequence'] as List<dynamic>?)?.cast<int>(),
    tabuParams: tabuParams,
  );
  final TabuRunStats? stats = flowShop.tabuStats;

  List<Map<String, dynamic>> segmentsPayload(
          List<ProcessingSegment> segments) =>
      segments
          .map((s) => {
                'start': s.start.millisecondsSinceEpoch,
                'end': s.end.millisecondsSinceEpoch,
              })
          .toList();

  final List<Map<String, dynamic>> outputPayload =
      flowShop.output.map<Map<String, dynamic>>((out) {
    return {
      'jobId': out.jobId,
      'startDate': out.startDate.millisecondsSinceEpoch,
      'dueDate': out.dueDate.millisecondsSinceEpoch,
      'endTime': out.endTime.millisecondsSinceEpoch,
      // El orden de las entradas es el de la ruta (numberProcess en el
      // adapter); los mapas lo conservan al copiarse entre isolates.
      'machinesScheduling': out.machinesScheduling
          .map((machineId, entry) => MapEntry(machineId.toString(), {
                'taskId': entry.value1,
                'start': entry.value2.startDate.millisecondsSinceEpoch,
                'end': entry.value2.endDate.millisecondsSinceEpoch,
              })),
      'segmentsByMachine': out.segmentsByMachine.map((machineId, segments) =>
          MapEntry(machineId.toString(), segmentsPayload(segments))),
      'setupSegmentsByMachine': out.setupSegmentsByMachine.map(
          (machineId, segments) =>
              MapEntry(machineId.toString(), segmentsPayload(segments))),
    };
  }).toList();

  return {
    'output': outputPayload,
    'tabuStats': stats == null
        ? null
        : {
            'iterations': stats.iterations,
            'maxIterations': stats.maxIterations,
            'elapsedMs': stats.elapsedMs,
            'timeBudgetMs': stats.timeBudgetMs,
            'objective': stats.objective.name,
            'initialValue': stats.initialValue,
            'bestValue': stats.bestValue,
            'stoppedByTime': stats.stoppedByTime,
          },
  };
}
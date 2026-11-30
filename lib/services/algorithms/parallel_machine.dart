import 'package:dartz/dartz.dart';
import 'package:flutter/material.dart';
import 'package:production_planning/entities/machine_inactivity_entity.dart';

import 'package:production_planning/entities/tabu_params.dart';
import 'package:production_planning/entities/tabu_run_stats.dart';
import 'package:production_planning/services/scheduling/dynamic_dispatch.dart';
import 'package:production_planning/services/scheduling/genetic_engine.dart';
import 'package:production_planning/services/scheduling/preemption_engine.dart';
import 'package:production_planning/services/scheduling/schedule_objective_value.dart';
import 'package:production_planning/services/scheduling/user_sequence.dart';
import 'dart:math';
import 'package:production_planning/entities/tabu_objective.dart';


class ParallelInput {
  final int jobId;
  final DateTime dueDate;
  final int priority;
  final DateTime availableDate;
  final Map<int, Duration> durationsInMachines;

  /// Product family / job-type label, e.g. "A", "B".
  /// Used as the row/column key in the state-based setup matrix.
  final String jobState;

  /// Optional per-machine state (machineId → state). Falls back to [jobState].
  final Map<int, String>? jobStatesByMachine;

  /// Default interruptibility (usually the task's own setting). Whether this
  /// job's processing may be split by a work-shift boundary, the
  /// continuous-use rest cap, or a maintenance window.
  final bool interruptible;

  /// Optional per-machine override (machineId → interruptible). Falls back
  /// to [interruptible].
  final Map<int, bool>? interruptibleByMachine;

  ParallelInput(
    this.jobId,
    this.dueDate,
    this.priority,
    this.availableDate,
    this.durationsInMachines, {
    this.jobState = 'A',
    this.jobStatesByMachine,
    this.interruptible = true,
    this.interruptibleByMachine,
  });

  String stateOnMachine(int machineId) =>
      jobStatesByMachine?[machineId] ?? jobState;

  bool isInterruptibleOnMachine(int machineId) =>
      interruptibleByMachine?[machineId] ?? interruptible;
}

class ParallelOutput {
  final int jobId;
  final int machineId;
  final DateTime startDate;
  final DateTime endDate;
  final Duration delay;
  final DateTime dueDate;
  final List<ProcessingSegment> segments;
  final List<ProcessingSegment> setupSegments;

  ParallelOutput(
    this.jobId,
    this.machineId,
    this.startDate,
    this.endDate,
    this.delay,
    this.dueDate, {
    List<ProcessingSegment>? segments,
    this.setupSegments = const [],
  }) : segments = segments ?? [ProcessingSegment(startDate, endDate)];
}

/// A candidate neighbourhood move (intra- or inter-machine) considered by the
/// tabu search. Carries the resulting sequences so the move can be applied
/// without recomputing anything extra.

class _TabuCost {
  /// Valor del objetivo elegido (minutos, o trabajos para Σ Uj).
  final int value;

  /// Flujo total Σ (Cj − rj) en minutos. Rompe los empates de [value].
  final int flow;

  /// Fin de la última tarea, en minutos desde startDate (Cmax de la máquina;
  /// en la solución, el Cmax global). Lo usa la ociosidad.
  final int end;

  /// Minutos ocupados (proceso + alistamiento). Lo usa la ociosidad.
  final int busy;

  const _TabuCost(this.value, this.flow, {this.end = 0, this.busy = 0});


  int compareTo(_TabuCost other) => value != other.value
      ? value.compareTo(other.value)
      : flow.compareTo(other.flow);

  bool operator <(_TabuCost other) => compareTo(other) < 0;

  bool operator <=(_TabuCost other) => compareTo(other) <= 0;

  @override
  String toString() => '$value (flujo $flow min)';

}

const int _kNoLateness = -(1 << 40);



class _TabuCandidate {
  final bool isIntra;
  final int machineA;
  final int? machineB;
  final List<ParallelInput> newSequenceA;
  final List<ParallelInput>? newSequenceB;
  final _TabuCost newCostA;       
  final _TabuCost? newCostB;      
  final String attribute;
  final String tabuOnApply; // se registra al aplicar: veta el movimiento inverso
  final _TabuCost costAfter;       

  _TabuCandidate({
    required this.isIntra,
    required this.machineA,
    this.machineB,
    required this.newSequenceA,
    this.newSequenceB,
    required this.newCostA,
    this.newCostB,
    required this.attribute,
    required this.tabuOnApply,
    required this.costAfter,
  });
}

/// One job priced on one machine, not yet committed.
///
/// Produced by `ParallelMachine._bestPlacementFor`, written by
/// `_commitPlacement`. Splitting evaluation from commitment is what lets the
/// dynamic rules compare jobs on their real cost — the same placement that
/// won the comparison is the one that gets scheduled.
class _ParallelPlacement {
  final ParallelInput job;
  final int machineId;

  /// Start of processing (after setup, if any).
  final DateTime processStart;

  final SegmentedSchedule schedule;
  final List<ProcessingSegment> setupSegments;

  /// Continuous-use streak once this job is done.
  final Duration continuousUsageAfter;

  final Duration delay;

  const _ParallelPlacement({
    required this.job,
    required this.machineId,
    required this.processStart,
    required this.schedule,
    required this.setupSegments,
    required this.continuousUsageAfter,
    required this.delay,
  });

  /// When the machine actually starts working: setup if there is one,
  /// otherwise processing.
  DateTime get start =>
      setupSegments.isNotEmpty ? setupSegments.first.start : processStart;

  DateTime get end => schedule.completionTime;

}

class ParallelMachine {


  final DateTime startDate;
  final Tuple2<TimeOfDay, TimeOfDay> workingSchedule;
  List<ParallelInput> inputJobs = [];
  Map<int, List<Tuple2<DateTime, DateTime>>> machines = {};
  List<ParallelOutput> output = [];

  /// Machine → ordered job sequence, as decided by [tabuSearchRule].
  Map<int, List<ParallelInput>> jobsInMachines = {};

  // ── Setup-time state ──────────────────────────────────────────────────────
  // stateSetupMatrix: machineId → fromState → toState → minutes
  // Mirrors the structure used by Flow Shop / Flexible Job Shop / Open Shop.
  final Map<int, Map<String, Map<String, int>>>? stateSetupMatrix;

  /// machineId → state letter (A-J) the machine starts this order in,
  /// before its first job.
  final Map<int, String> initialMachineState;

  // Tracks which job-state each machine processed last. Seeded from
  // [initialMachineState] below; null when a machine has no configured
  // initial state (cold start, same as before this field existed).
  final Map<int, String?> _machineLastState = {};

  // Machine inactivity support.
  // machineContinueCapacity is interpreted as MINUTES of continuous
  // processing allowed before a mandatory rest — not a job count — so a
  // single long job can be preempted mid-processing.
  final Map<int, List<MachineInactivityEntity>> machineInactivities;
  final Map<int, int> machineContinueCapacity;
  final Map<int, Duration?> machineRestTime;

  /// How long each machine has run continuously since its last pause.
  final Map<int, Duration> _machineContinuousUsage = {};
  final Map<int, PreemptionEngine> _engineByMachine = {};
  final TabuParams tabuParams;

  /// Settings and objective of GENETICS, chosen in the algorithm picker.
  final GeneticParams geneticParams;

  /// Job ids in the order the user chose (rule SECUENCIA_USUARIO).
  final List<int>? userSequence;

  /// Resumen de la ultima corrida de [tabuSearchRule] (iteraciones, tiempo
  /// y flujo). Null si no se corrio TABU o si habia menos de 2 jobs y no
  /// hubo busqueda. Lo lee el adapter para mostrarlo en la UI.
  TabuRunStats? tabuStats;
  TabuObjective _objective = TabuObjective.totalFlow;

  /// Earliest-free moment of each machine, as the schedule is built.
  ///
  /// A field rather than a local of the assignment loop because the dynamic
  /// rules need to read it to know WHEN the next decision happens — the
  /// earliest moment any machine frees up.
  final Map<int, DateTime> machineAvailable = {};

  ParallelMachine(
    this.startDate,
    this.workingSchedule,
    this.inputJobs,
    this.machines,
    String rule, {
    this.stateSetupMatrix,
    this.initialMachineState = const {},
    this.machineInactivities = const {},
    this.machineContinueCapacity = const {},
    this.machineRestTime = const {},
    this.tabuParams = const TabuParams(),
    this.geneticParams = const GeneticParams(),
    this.userSequence,
  }) {
    // Initialise cold-start tracking and a preemption engine per machine.
    for (final machineId in machines.keys) {
      _machineLastState[machineId] = initialMachineState[machineId];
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
      case "SPT":
        sptRule();
        break;
      case "LPT":
        lptRule();
        break;
      case "EDD":
        eddRule();
        break;
      case "FIFO":
        fcfsRule();
        break;
      case "MINSLACK":
        minslackRule();
        break;
      case "CR":
        crRule();
        break;
      case "ATCS":
        atcRule();
        break;
      case "WSPT":
        wsptRule();
        break;
      case "SPT_ADAPTADO":
        sptaRule();
        break;
      case "EDD_ADAPTADO":
        eddaRule();
        break;
      case "FIFO_ADAPTADO":
        fifoaRule();
        break;
      case "WSPT_ADAPTADO":
        wsptaRule();
        break;
      case "LPT_ADAPTADO":
        lptaRule();
        break;
      case "MS":
        msRule();
        break;
      case "GENETICS":
        geneticsRule(settings: geneticParams);
        break;
      case "SECUENCIA_USUARIO":
        userSequenceRule();
        break;
      case "TABU":        
        tabuSearchRule(params: tabuParams);
      break;


    }
  }

  // ── Setup-time helper ─────────────────────────────────────────────────────

  /// Returns the changeover duration required on [machineId] before processing
  /// [toJob], given that the machine's last job-state was [fromState].
  ///
  /// Returns [Duration.zero] when:
  ///   • no matrix is configured, or
  ///   • [fromState] is null (cold start / first job on this machine), or
  ///   • the specific (fromState, toState) cell is absent from the matrix.
  Duration _setupDuration(int machineId, String? fromState, String toState) {
    if (stateSetupMatrix == null || fromState == null) return Duration.zero;
    final minutes = stateSetupMatrix![machineId]?[fromState]?[toState];
    return minutes != null ? Duration(minutes: minutes) : Duration.zero;
  }

  // ── Dispatching rules ─────────────────────────────────────────────────────

  void sptRule()      => _schedule((a, b) => _averageProcessingTime(a).compareTo(_averageProcessingTime(b)));
  void lptRule()      => _schedule((a, b) => _averageProcessingTime(b).compareTo(_averageProcessingTime(a)));
  void eddRule()      => _schedule((a, b) => a.dueDate.compareTo(b.dueDate));
  void fcfsRule()     => _schedule((a, b) => a.availableDate.compareTo(b.availableDate));
  void wsptRule()     => _schedule((a, b) => calculateWSPT(b).compareTo(calculateWSPT(a)));

  // ── Dynamic (*_ADAPTADO) rules ────────────────────────────────────────────
  //
  // These previously partitioned jobs against `DateTime.now()` captured once
  // before the sort, which made the schedule depend on the wall clock at the
  // moment the button was pressed, and collapsed to `return 0` — discarding
  // the rule's own criterion — whenever two jobs were both unreleased.
  //
  // They are now real event-driven dispatch against the schedule's own
  // clock: see _runDynamic.

  void sptaRule() => _runDynamic(DispatchCriterion.spt);
  void eddaRule() => _runDynamic(DispatchCriterion.edd);
  void lptaRule() => _runDynamic(DispatchCriterion.lpt);
  void fifoaRule() => _runDynamic(DispatchCriterion.fifo);
  void wsptaRule() => _runDynamic(DispatchCriterion.wspt);

  // MS, CR and ATCS are dynamic by definition — their index depends on the
  // clock t — so they run through the same event-driven dispatch. They used
  // to be sorted once against each job's release date (MS, CR) or against
  // the schedule start (ATC, which also ignored priority and setups), which
  // froze the very quantity they measure.
  void msRule() => _runDynamic(DispatchCriterion.ms);
  void minslackRule() => _runDynamic(DispatchCriterion.ms);
  void crRule() => _runDynamic(DispatchCriterion.cr);
  void atcRule() => _runDynamic(DispatchCriterion.atcs);

  // ── Core scheduler ────────────────────────────────────────────────────────

  void _schedule(int Function(ParallelInput, ParallelInput) comparator) {
    inputJobs.sort(comparator);
    _assignJobsToMachines();
  }

  /// Event-driven dispatch across parallel machines.
  ///
  /// The decision point is the earliest moment ANY machine frees up. Every
  /// pending job is priced on its best machine (from its release, if later)
  /// and only those that can effectively start earliest compete (non-delay,
  /// see selectNext). Each is priced through
  /// [_bestPlacementFor] — which runs the preemption engine, so the span
  /// being compared already includes the changeover out of that machine's
  /// current state and any split caused by a shift end, maintenance window
  /// or rest cap.
  void _runDynamic(DispatchCriterion criterion) {
    output.clear();
    machines.updateAll((key, value) => []);
    _machineContinuousUsage.updateAll((key, value) => Duration.zero);
    // Back to each machine's configured INITIAL state, not to null: null
    // threw away the state the constructor had seeded, so under a dynamic
    // rule the first job on every machine never paid its changeover.
    _machineLastState
        .updateAll((machineId, value) => initialMachineState[machineId]);
    _resetMachineAvailability();

    if (inputJobs.isEmpty) return;

    final pending = List<ParallelInput>.from(inputJobs);
    final AtcsParameters? atcs =
        criterion == DispatchCriterion.atcs ? _atcsParameters() : null;
    final sequenced = <ParallelInput>[];

    while (pending.isNotEmpty) {
      // The next decision happens when the first machine becomes free.
      DateTime decisionTime = machineAvailable.values
          .reduce((a, b) => a.isBefore(b) ? a : b);

      _ParallelPlacement? chosen;

      final selected = selectNext<ParallelInput>(
        pending: pending,
        decisionTime: decisionTime,
        releaseTime: (job) => job.availableDate,
        criterion: criterion,
        atcs: atcs,
        evaluate: (job, at) {
          final placement = _bestPlacementFor(job, notBefore: at);
          if (placement == null) return null;
          final span = placement.end.difference(at);
          return DispatchCandidate(
            job: job,
            start: placement.start,
            end: placement.end,
            span: span.isNegative ? Duration.zero : span,
            dueDate: job.dueDate,
            releaseDate: job.availableDate,
            priority: job.priority,
            jobId: job.jobId,
            setup: segmentsDuration(placement.setupSegments),
          );
        },
      );

      if (selected == null) {
        // Unreachable in practice: selectNext only returns null for an empty
        // list or when no job has any machine. Guard anyway — this runs on
        // the UI isolate, so a spin here would freeze the app.
        for (final job in pending) {
          final fallback = _bestPlacementFor(job, notBefore: decisionTime);
          if (fallback != null) _commitPlacement(fallback);
          sequenced.add(job);
        }
        pending.clear();
        break;
      }

      // selectNext is non-delay on effective starts: the winner can really
      // begin at t*, the earliest instant any pending job can on its best
      // machine — a job an interruption would hold back does not get to
      // take a machine ahead of one that can run now, and when nothing can
      // start at decisionTime the clock jumps to t*. Re-price the winner
      // from the same instant it was judged from; _bestPlacementFor is
      // pure, so this recomputes rather than re-decides.
      chosen = _bestPlacementFor(
        selected.job,
        notBefore:
            evaluationTime(selected.job, decisionTime, (j) => j.availableDate),
      );
      if (chosen != null) _commitPlacement(chosen);

      sequenced.add(selected.job);
      pending.remove(selected.job);
    }

    inputJobs = sequenced;
  }
 // Temporal Reglas : 



  int _slack(ParallelInput job) {
    final remaining = job.dueDate.difference(job.availableDate).inMinutes;
    final processing = job.durationsInMachines.values.fold(0, (s, d) => s + d.inMinutes);
    return remaining - processing;
  }



  double _criticalRatio(ParallelInput job) {
    final remaining = job.dueDate.difference(job.availableDate).inMinutes;
    final processing = job.durationsInMachines.values.fold(0, (s, d) => s + d.inMinutes);
    return processing == 0 ? double.infinity : remaining / processing;
  }

  double _atcPriority(ParallelInput job, DateTime currentTime) {
    const k = 2.0;
    final avg = _averageProcessingTime(job);
    final processing = job.durationsInMachines.values.fold(0, (s, d) => s + d.inMinutes);
    final remaining = job.dueDate.difference(currentTime).inMinutes;
    final tardiness = remaining > 0 ? remaining / (k * avg) : 0;
    return (1 / processing) * exp(-tardiness);
  }










  /// Assigns each job to the machine that minimises tardiness after accounting
  /// for the sequence-dependent setup time on that machine.
  ///
  /// Key difference from the original: before committing a job to a machine we
  /// add the setup duration s_{lastState → jobState} to the candidate start
  /// time.  The "best" machine is still the one that produces the earliest
  /// (adjusted) end time, but now setup cost is part of that calculation.
  ///
  /// After a machine is chosen, [_machineLastState] is updated so the next job
  /// assigned to that machine sees the correct "from" state.
  void _assignJobsToMachines() {
    _resetMachineAvailability();

    for (final job in inputJobs) {
      final placement = _bestPlacementFor(job, notBefore: null);
      if (placement != null) _commitPlacement(placement);
    }
  }

  /// Resets the earliest-free clock of every machine to the schedule start.
  ///
  /// Kept separate because the genetic and tabu searches re-enter the
  /// scheduler repeatedly and each pass must start from idle machines.
  void _resetMachineAvailability() {
    machineAvailable
      ..clear()
      ..addEntries(machines.keys.map((id) => MapEntry(id, startDate)));
  }

  /// Evaluates [job] on every machine that can run it and returns the best
  /// placement, WITHOUT committing anything.
  ///
  /// Nothing here writes to [machineAvailable], [_machineLastState],
  /// [_machineContinuousUsage], [machines] or [output] — the engine's
  /// `computeSegments` is a pure function of its arguments, so a candidate
  /// can be priced and then discarded. [_commitPlacement] does the writing.
  ///
  /// [notBefore], when given, forces the job to start no earlier than that
  /// moment; the dynamic rules pass the decision time so every contender is
  /// priced from the same instant.
  _ParallelPlacement? _bestPlacementFor(
    ParallelInput job, {
    required DateTime? notBefore,
  }) {
    _ParallelPlacement? best;

    for (final entry in job.durationsInMachines.entries) {
      final int machineId = entry.key;
      final Duration processingTime = entry.value;
      final DateTime freeAt = machineAvailable[machineId] ?? startDate;

      // Earliest moment when machine, job and (for dynamic rules) the
      // decision clock are all ready.
      DateTime candidateStart =
          job.availableDate.isAfter(freeAt) ? job.availableDate : freeAt;
      if (notBefore != null && notBefore.isAfter(candidateStart)) {
        candidateStart = notBefore;
      }
      candidateStart = _adjustForWorkingSchedule(candidateStart);

      // ── Sequence-dependent setup time ─────────────────────────────────
      // The machine needs s_{prevState → jobState} minutes of preparation
      // before it can start processing this job. Setup and processing go
      // through the preemption engine together: the job's interruption flag
      // on this machine governs the pair (interruptible → each may be split;
      // not interruptible → one contiguous block, no gap between them).
      final String toState = job.stateOnMachine(machineId);
      final Duration setup = _setupDuration(
        machineId,
        _machineLastState[machineId],
        toState,
      );

      final placed = _engineByMachine[machineId]!.computeSetupAndProcessing(
        earliestStart: candidateStart,
        setupDuration: setup,
        processingDuration: processingTime,
        priorContinuousUsage:
            _machineContinuousUsage[machineId] ?? Duration.zero,
        interruptible: job.isInterruptibleOnMachine(machineId),
      );
      final schedule = placed.processing;
      final DateTime endTime = schedule.completionTime;
      final Duration delay = endTime.isAfter(job.dueDate)
          ? endTime.difference(job.dueDate)
          : Duration.zero;

      final candidate = _ParallelPlacement(
        job: job,
        machineId: machineId,
        processStart: schedule.startDate,
        schedule: schedule,
        setupSegments: placed.setupSegments,
        continuousUsageAfter: placed.continuousUsageAfter,
        delay: delay,
      );

      // Choose the machine that minimises delay, breaking ties on end time
      // and then on machine id, so the choice is deterministic.
      if (best == null ||
          delay < best.delay ||
          (delay == best.delay && endTime.isBefore(best.end)) ||
          (delay == best.delay &&
              endTime.isAtSameMomentAs(best.end) &&
              machineId < best.machineId)) {
        best = candidate;
      }
    }

    return best;
  }

  /// Writes a placement produced by [_bestPlacementFor] into the schedule.
  void _commitPlacement(_ParallelPlacement placement) {
    final job = placement.job;
    final machineId = placement.machineId;
    final schedule = placement.schedule;
    final DateTime endTime = placement.end;

    machineAvailable[machineId] = endTime;
    machines[machineId]?.add(Tuple2(placement.start, endTime));
    // ── Update last-state so the next job on this machine sees the correct
    //    "from" state in the setup matrix.
    _machineLastState[machineId] = job.stateOnMachine(machineId);
    _machineContinuousUsage[machineId] = placement.continuousUsageAfter;

    output.add(ParallelOutput(
      job.jobId,
      machineId,
      placement.processStart,
      endTime,
      placement.delay,
      job.dueDate,
      segments: schedule.segments,
      setupSegments: placement.setupSegments,
    ));
  }

  // ── Fitness / metric helpers ───────────────────────────────────────────────
  void _clearSchedule() {
      output.clear();
      machines.updateAll((key, value) => []);
    }

  double _averageProcessingTime(ParallelInput job) {
    return job.durationsInMachines.values.fold(0, (s, d) => s + d.inMinutes) /
        job.durationsInMachines.length;
  }

  /// Fits the ATCS parameters to this instance (see
  /// [AtcsParameters.calibrate]). Following Lee & Pinedo (1997) for
  /// parallel machines, the makespan estimate is the single-machine one
  /// spread over the m machines: (Σp̄_j + n·s̄) / m.
  AtcsParameters _atcsParameters() {
    final int n = inputJobs.length;
    final double meanProcessing = inputJobs.fold<double>(
            0,
            (sum, job) => sum +
                (job.durationsInMachines.isEmpty
                    ? 0
                    : _averageProcessingTime(job))) /
        n;
    // A pair's changeover depends on which machine they share, so it is
    // averaged over the machines both can run on; pairs with none are left
    // out — they can never follow each other.
    final double meanSetup = meanPairwiseSetupMinutes<ParallelInput>(
      inputJobs,
      (from, to) {
        final shared = to.durationsInMachines.keys
            .where(from.durationsInMachines.containsKey)
            .toList();
        if (shared.isEmpty) return null;
        final Duration total = shared.fold<Duration>(
          Duration.zero,
          (sum, m) =>
              sum +
              _setupDuration(m, from.stateOnMachine(m), to.stateOnMachine(m)),
        );
        return total ~/ shared.length;
      },
    );
    final int m = max(machines.length, 1);
    final double workMinutes = n * (meanProcessing + meanSetup) / m;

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



  double calculateWSPT(ParallelInput job) {
    final minMs = job.durationsInMachines.values
        .reduce((a, b) => a < b ? a : b)
        .inMilliseconds;
    return job.priority / minMs;
  }

  // ── Working-schedule helpers ───────────────────────────────────────────────

  DateTime _adjustForWorkingSchedule(DateTime start) {
    final ws = workingSchedule.value1;
    final we = workingSchedule.value2;
    if (start.hour < ws.hour || (start.hour == ws.hour && start.minute < ws.minute)) {
      return DateTime(start.year, start.month, start.day, ws.hour, ws.minute);
    } else if (start.hour > we.hour || (start.hour == we.hour && start.minute > we.minute)) {
      return DateTime(start.year, start.month, start.day + 1, ws.hour, ws.minute);
    }
    return start;
  }

  void printOutput() {
    for (final out in output) {
      print('Job ${out.jobId} → Machine ${out.machineId} | '
          'Start: ${out.startDate} | End: ${out.endDate} | '
          'Delay: ${out.delay.inMinutes} min | Due: ${out.dueDate}');
    }
  }

  // ── Genetic algorithm ─────────────────────────────────────────────────────

  /// Genetic algorithm on the job list, run by the shared engine: jobs are
  /// placed in chromosome order, each on the machine that finishes it first
  /// (list scheduling with setups, shifts, rests and maintenance), exactly
  /// as the rules place them. Fitness: the objective chosen in [settings]
  /// (makespan by default). It used to be a separate simplified simulation
  /// with 5 individuals and 10 generations.
  void geneticsRule({GeneticParams settings = const GeneticParams()}) {
    final jobs = List<ParallelInput>.of(inputJobs);
    if (jobs.isEmpty) return;
    final lastState0 = Map<int, String?>.of(_machineLastState);
    final usage0 = Map<int, Duration>.of(_machineContinuousUsage);

    void decode(List<int> permutation) {
      _clearSchedule();
      _machineLastState
        ..clear()
        ..addAll(lastState0);
      _machineContinuousUsage
        ..clear()
        ..addAll(usage0);
      inputJobs = [for (final i in permutation) jobs[i]];
      _assignJobsToMachines();
    }

    double fitness(List<int> permutation) {
      try {
        decode(permutation);
      } on SchedulingHorizonException {
        return double.infinity;
      }
      final done = completionByJob<ParallelOutput>(
          output, (o) => o.jobId, (o) => o.endDate);
      if (done.length < jobs.length) return double.infinity;
      return scheduleObjectiveValue(
        settings.objective,
        [
          for (final j in jobs)
            JobCompletion(j.availableDate, j.dueDate, done[j.jobId]!),
        ],
        startDate,
      );
    }

    // Seeds: the order received, EDD and SPT (mean time over machines).
    final identity = List<int>.generate(jobs.length, (i) => i);
    int byId(int a, int b) => jobs[a].jobId.compareTo(jobs[b].jobId);
    final edd = List<int>.of(identity)
      ..sort((a, b) {
        final c = jobs[a].dueDate.compareTo(jobs[b].dueDate);
        return c != 0 ? c : byId(a, b);
      });
    final spt = List<int>.of(identity)
      ..sort((a, b) {
        final c = _averageProcessingTime(jobs[a])
            .compareTo(_averageProcessingTime(jobs[b]));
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
    decode(result.best);
  }

  /// The user's job order as a priority list: each job, in that order, goes
  /// to the machine that finishes it first.
  void userSequenceRule() {
    inputJobs = orderByUserSequence(
        inputJobs, userSequence, (j) => j.jobId, (j) => j.availableDate);
    _clearSchedule();
    _assignJobsToMachines();
  }

   //[maquina donde procesa el trabajo]-[inico]-[final teorico]
  DateTime _adjustEndTimeWithInactivities(int machineId, DateTime start, DateTime naiveEnd) {
    final schedule = _engineByMachine[machineId]!.computeSegments(
      earliestStart: start,
      totalDuration: naiveEnd.difference(start),
      priorContinuousUsage: Duration.zero,
      interruptible: true, // se puede interumpir
    );
    return schedule.completionTime; // horario real de terminacion 
  }

  // Semillas ESTÁTICAS según la función objetivo (resultado de
  // test/tabu_seed_rules_benchmark_test.dart). Flujo y makespan no llevan:
  // sus versiones dinámicas les ganaron siempre. El orden recibido no va
  // aquí: tabuSearchRule lo evalúa siempre como línea base.
  List<List<ParallelInput>> _seedSolutions(TabuObjective objective) {
    List<ParallelInput> sortedBy(
        int Function(ParallelInput, ParallelInput) cmp) {
      return List<ParallelInput>.from(inputJobs)..sort(cmp);
    }

    List<ParallelInput> edd() =>
        sortedBy((a, b) => a.dueDate.compareTo(b.dueDate));
    List<ParallelInput> spt() => sortedBy((a, b) =>
        _averageProcessingTime(a).compareTo(_averageProcessingTime(b)));
    List<ParallelInput> lpt() => sortedBy((a, b) =>
        _averageProcessingTime(b).compareTo(_averageProcessingTime(a)));

    return switch (objective) {
      TabuObjective.totalFlow      => [],
      TabuObjective.makespan       => [],
      TabuObjective.totalTardiness => [edd()],
      TabuObjective.tardyJobs      => [edd()],
      TabuObjective.totalEarliness => [lpt(), spt()],
      TabuObjective.totalWeightedTardiness => [edd()],
      TabuObjective.averageTardiness       => [edd()],
      TabuObjective.maxLateness            => [edd()],
      TabuObjective.idle                   => [],

    };
  }

  List<DispatchCriterion> _dynamicSeedCriteria(TabuObjective objective) =>
    switch (objective) {
      TabuObjective.totalFlow      => [DispatchCriterion.spt, DispatchCriterion.atcs, DispatchCriterion.fifo],
      TabuObjective.makespan       => [DispatchCriterion.atcs, DispatchCriterion.edd, DispatchCriterion.fifo],
      TabuObjective.totalTardiness => [DispatchCriterion.edd, DispatchCriterion.ms],
      TabuObjective.tardyJobs      => [DispatchCriterion.edd, DispatchCriterion.ms],
      TabuObjective.totalEarliness => [DispatchCriterion.cr],
      TabuObjective.totalWeightedTardiness => [DispatchCriterion.wspt, DispatchCriterion.atcs, DispatchCriterion.edd],
      TabuObjective.averageTardiness => [DispatchCriterion.edd, DispatchCriterion.ms],
      TabuObjective.maxLateness=> [DispatchCriterion.edd, DispatchCriterion.ms],
      TabuObjective.idle => [DispatchCriterion.atcs, DispatchCriterion.edd, DispatchCriterion.fifo],
    };
    

  

  // Semillas DINÁMICAS: el reparto por máquina que produce cada regla
  // dinámica (SPT/LPT/EDD/FIFO/WSPT_ADAPTADO, MS, CR, ATCS).
  //
  // Estas reglas deciden en cada momento qué trabajo sigue según el reloj,
  // así que su horario NO se puede reproducir ordenando una lista y
  // asignando con _greedyAssign (que es lo que hace _seedSolutions). Aquí se
  // corre la regla y se lee el reparto resultante de su propio output; luego
  // la búsqueda lo mide con _totalFlow como a cualquier otra semilla.
  //
  // Devuelve Map<máquina, trabajos en orden de ejecución>, el mismo formato
  // que _greedyAssign.
  //
  // _runDynamic escribe en output, machines, machineAvailable,
  // _machineLastState, _machineContinuousUsage e inputJobs. Todo eso se
  // restaura al terminar (también si lanza una excepción) para que la
  // búsqueda y _commitBestAssignment arranquen de un estado limpio.
  List<Map<int, List<ParallelInput>>> _dynamicSeedAssignments(
      TabuObjective objective) {
    final List<ParallelInput> savedJobs = List<ParallelInput>.from(inputJobs);
    final Map<int, ParallelInput> jobById = {
      for (final job in savedJobs) job.jobId: job,
    };
    final Map<int, String?> savedLastState =
        Map<int, String?>.from(_machineLastState);
    final Map<int, Duration> savedUsage =
        Map<int, Duration>.from(_machineContinuousUsage);
    final Map<int, DateTime> savedAvailable =
        Map<int, DateTime>.from(machineAvailable);

    final List<Map<int, List<ParallelInput>>> seeds = [];
    try {
      for (final criterion in _dynamicSeedCriteria(objective)) {
        _runDynamic(criterion);

        final Map<int, List<ParallelInput>> assignment = {
          for (final id in machines.keys) id: <ParallelInput>[],
        };
        // output queda en el orden en que se fue comprometiendo cada trabajo
        // y, dentro de una misma máquina, ese es su orden de ejecución.
        for (final out in output) {
          final job = jobById[out.jobId];
          if (job != null) assignment[out.machineId]?.add(job);
        }
        // DIAGNÓSTICO (temporal, se puede borrar): flujo REAL de la regla,
        // leído de su propio output, frente al que da re-simular su reparto.
        // Si difieren, la semilla no reproduce a la regla y TABU puede quedar
        // por detrás de ella.
        Duration ruleFlow = Duration.zero;
        for (final out in output) {
          final job = jobById[out.jobId];
          if (job != null) {
            ruleFlow += out.endDate.difference(job.availableDate);
          }
        }
        String minutes2(Duration d) =>
            (d.inMilliseconds / 60000).toStringAsFixed(2);
        print('[TABU semilla ${criterion.name}] regla=${minutes2(ruleFlow)} min · '
            're-simulada=${minutes2(_totalFlow(assignment))} min');

        seeds.add(assignment);
      }
    } finally {
      _clearSchedule();
      inputJobs = savedJobs;
      _machineLastState
        ..clear()
        ..addAll(savedLastState);
      _machineContinuousUsage
        ..clear()
        ..addAll(savedUsage);
      machineAvailable
        ..clear()
        ..addAll(savedAvailable);
    }
    return seeds;
  }

  /// Cuántos trabajos quedaron repartidos en [assignment].
  int _assignedJobs(Map<int, List<ParallelInput>> assignment) =>
      assignment.values.fold(0, (sum, seq) => sum + seq.length);

  // ----------------------------------------------------------------------------
  // Modelo de tiempos del TABU = el mismo de las reglas (_bestPlacementFor).
  // _placeOnMachine coloca UN job en UNA máquina dada su situación actual
  // (libre desde, último estado, racha de uso continuo):
  //   • setup por el PreemptionEngine como bloque propio (setupSegments)
  //   • proceso partido en segmentos por fin de turno, mantenimiento o tope
  //     de uso continuo, respetando si el job es interrumpible
  //   • la racha de uso continuo pasa de un job al siguiente
  // Es pura: no escribe ningún campo de la clase.
  // ----------------------------------------------------------------------------
  _ParallelPlacement _placeOnMachine(
    ParallelInput job,
    int machineId, {
    required DateTime freeAt,
    required String? lastState,
    required Duration continuousUsage,
  }) {
    final Duration processingTime = job.durationsInMachines[machineId]!;

    DateTime candidateStart =
        job.availableDate.isAfter(freeAt) ? job.availableDate : freeAt;
    candidateStart = _adjustForWorkingSchedule(candidateStart);

    final Duration setup = _setupDuration(
      machineId,
      lastState,
      job.stateOnMachine(machineId),
    );

    // Setup + proceso por el motor, igual que _bestPlacementFor: la bandera de
    // interrupción del job gobierna el par (setup adjunto si no es
    // interrumpible).
    final placed = _engineByMachine[machineId]!.computeSetupAndProcessing(
      earliestStart: candidateStart,
      setupDuration: setup,
      processingDuration: processingTime,
      priorContinuousUsage: continuousUsage,
      interruptible: job.isInterruptibleOnMachine(machineId),
    );
    final schedule = placed.processing;
    final DateTime endTime = schedule.completionTime;
    final Duration delay = endTime.isAfter(job.dueDate)
        ? endTime.difference(job.dueDate)
        : Duration.zero;

    return _ParallelPlacement(
      job: job,
      machineId: machineId,
      processStart: schedule.startDate,
      schedule: schedule,
      setupSegments: placed.setupSegments,
      continuousUsageAfter: placed.continuousUsageAfter,
      delay: delay,
    );
  }

  /// Racha de uso continuo con la que queda la máquina después de [p]
  /// (la misma que guarda _commitPlacement).
  Duration _usageAfter(_ParallelPlacement p) => p.continuousUsageAfter;

  /// Simula una secuencia fija en una máquina y devuelve la colocación de
  /// cada job, en orden. La usan _machineFlow (evaluar) y
  /// _commitBestAssignment (escribir el output): lo que se evalúa es
  /// exactamente lo que se dibuja.
  List<_ParallelPlacement> _simulateMachine(
      int machineId, List<ParallelInput> sequence) {
    final List<_ParallelPlacement> placements = [];
    DateTime freeAt = startDate;
    String? lastState = initialMachineState[machineId];
    Duration usage = Duration.zero;

    for (final job in sequence) {
      if (!job.durationsInMachines.containsKey(machineId)) continue;

      final placement = _placeOnMachine(
        job,
        machineId,
        freeAt: freeAt,
        lastState: lastState,
        continuousUsage: usage,
      );
      placements.add(placement);

      freeAt = placement.end;
      lastState = job.stateOnMachine(machineId);
      usage = _usageAfter(placement);
    }
    return placements;
  }

  // Total flow de una sola maquina Σ (Cj - rj)
  Duration _machineFlow(int machineId, List<ParallelInput> sequence) {
    Duration flow = Duration.zero;
    for (final placement in _simulateMachine(machineId, sequence)) {
      flow += placement.end.difference(placement.job.availableDate); // C_j − r_j
    }
    return flow;
  }


  /// ¿Cuánto mejora el OBJETIVO ELEGIDO si saco cada job de esta máquina?
  ///
  /// Ganancia de remoción: costo de la máquina con el job menos costo sin
  /// él, con la misma simulación que _machineCost (setups, turnos,
  /// inactividades, racha de uso). Incluye lo que el job empuja a los que
  /// van detrás, no solo su propio C_j. La usa la rama inter (jobDelay)
  /// para decidir qué jobs probar primero.
  ///   value = ganancia en el objetivo · flow = ganancia en flujo (desempate)
  ///
  /// Makespan no es aditivo (max entre máquinas): acortar una máquina que
  /// no define el C_max no mejora la solución. Por eso, con makespan,
  /// value = C_max de la máquina si el job la acorta (0 si no): los jobs de
  /// la máquina cuello de botella quedan primero y el flujo los desempata.
  Map<ParallelInput, _TabuCost> _machineRemovalGains(
      int machineId, List<ParallelInput> sequence) {
    final _TabuCost base = _machineCost(machineId, sequence);
    final Map<ParallelInput, _TabuCost> gains = {};
    for (int k = 0; k < sequence.length; k++) {
      final List<ParallelInput> without = List<ParallelInput>.from(sequence)
        ..removeAt(k);
      final _TabuCost rest = _machineCost(machineId, without);
      final int flowGain = base.flow - rest.flow;
      final int valueGain = switch (_objective) {
        TabuObjective.makespan =>
          rest.value < base.value ? base.value : 0,
        TabuObjective.maxLateness =>
          rest.value < base.value ? base.value - _kNoLateness : 0,
        TabuObjective.idle => rest.end < base.end ? base.end : 0,
        _ => base.value - rest.value,
      };
      gains[sequence[k]] = _TabuCost(valueGain, flowGain);
    }
    return gains;
  }


Duration _totalFlow(Map<int, List<ParallelInput>> assignment) {
  Duration total = Duration.zero;
  for (final entry in assignment.entries) {
    total += _machineFlow(entry.key, entry.value);
  }
  return total;
}

// ----------------------------------------------------------------------------
// FUNCION OBJETIVO DEL TABU
// _machineCost evalua UNA maquina con la misma simulacion de _machineFlow
// (_simulateMachine) y devuelve el objetivo elegido + el flujo (desempate).
_TabuCost _machineCost(int machineId, List<ParallelInput> sequence) {
  Duration flow = Duration.zero;
  Duration tardiness = Duration.zero;
  Duration weightedTardiness = Duration.zero;
  Duration earliness = Duration.zero;
  Duration busy = Duration.zero;
  int? maxLatenessMinutes;
  int tardyJobs = 0;
  DateTime lastEnd = startDate;
  for (final placement in _simulateMachine(machineId, sequence)) {
    flow += placement.end.difference(placement.job.availableDate); // C_j − r_j
    tardiness += placement.delay; // max(0, C_j − d_j)
    weightedTardiness += placement.delay * placement.job.priority; // w_j·T_j
    if (placement.delay > Duration.zero) tardyJobs++; // U_j
    if (placement.end.isAfter(lastEnd)) lastEnd = placement.end; // C_max
    final early = placement.job.dueDate.difference(placement.end);
    if (early > Duration.zero) earliness += early; // max(0, d_j − C_j)
    final int lateness =
        placement.end.difference(placement.job.dueDate).inMinutes; // L_j
    if (maxLatenessMinutes == null || lateness > maxLatenessMinutes) {
      maxLatenessMinutes = lateness;
    }
    // Ocupación = proceso + alistamiento (como getMetricts); las pausas no cuentan.
    busy += placement.schedule.totalProcessingDuration;
    for (final s in placement.setupSegments) {
      busy += s.duration;
    }
  }
  final int flowMinutes = flow.inMinutes;
  final int endMinutes = lastEnd.difference(startDate).inMinutes;
  final int busyMinutes = busy.inMinutes;
  final int value = switch (_objective) {
    TabuObjective.totalFlow => flowMinutes,
    TabuObjective.makespan => endMinutes,
    TabuObjective.totalTardiness => tardiness.inMinutes,
    TabuObjective.tardyJobs => tardyJobs,
    TabuObjective.totalEarliness => earliness.inMinutes,
    TabuObjective.totalWeightedTardiness => weightedTardiness.inMinutes,
    TabuObjective.averageTardiness => tardiness.inMinutes, // /n al reportar
    TabuObjective.maxLateness => maxLatenessMinutes ?? _kNoLateness,
    TabuObjective.idle => endMinutes - busyMinutes, // _combineCosts la rehace
  };
  return _TabuCost(value, flowMinutes, end: endMinutes, busy: busyMinutes);
}

_TabuCost _combineCosts(Iterable<_TabuCost> perMachine) {
  final bool useMax = _objective == TabuObjective.makespan ||
      _objective == TabuObjective.maxLateness;
  int value = _objective == TabuObjective.maxLateness ? _kNoLateness : 0;
  int flow = 0;
  int end = 0;
  int busy = 0;
  int machineCount = 0;
  for (final cost in perMachine) {
    value = useMax ? max(value, cost.value) : value + cost.value;
    flow += cost.flow;
    end = max(end, cost.end);
    busy += cost.busy;
    machineCount++;
  }
  if (_objective == TabuObjective.idle) {
    value = machineCount * end - busy;
  }
  return _TabuCost(value, flow, end: end, busy: busy);
}

/// Valor que ve el usuario: la tardanza promedio se divide entre n aquí.
int _reportedValue(_TabuCost cost) =>
    _objective == TabuObjective.averageTardiness && inputJobs.isNotEmpty
        ? (cost.value / inputJobs.length).round()
        : cost.value;

/// Costo exacto de una asignacion completa (simula todas las maquinas).
_TabuCost _totalCost(Map<int, List<ParallelInput>> assignment) =>
_combineCosts(assignment.entries.map((e) => _machineCost(e.key, e.value)));

/// Costo de la solucion cuando solo cambian las maquinas de [changed]; el
/// resto sale de [costCache]. No simula nada: O(maquinas).
_TabuCost _costWith(
        Map<int, _TabuCost> costCache, Map<int, _TabuCost> changed) =>
    _combineCosts(costCache.keys.map((m) => changed[m] ?? costCache[m]!));







// ----------------------------------------------------------------------------
// Construye el output real (ParallelOutput por job) directamente desde una
// asignación por máquina ya decidida (bestAssignment). A diferencia de
// _assignJobsToMachines(), aquí NO se vuelve a elegir la máquina de cada
// job: se respeta la que decidió la búsqueda y solo se recalculan los
// tiempos (setup / horario laboral / inactividades / descanso), con la
// misma lógica que _machineFlow. Esto es lo que evita que las reubicaciones
// inter-máquina del TS se pierdan al comitear.
// ----------------------------------------------------------------------------


// mejor solucion encontrada por el tabu 
void _commitBestAssignment(Map<int, List<ParallelInput>> assignment) {
  for (final entry in assignment.entries) {
    // La secuencia ya decidida se simula con el mismo modelo de la búsqueda
    // y cada colocación se escribe con _commitPlacement, el mismo método que
    // usan las reglas: así el output lleva segments y setupSegments y el
    // Gantt dibuja los cortes (fin de turno, mantenimiento, uso continuo).
    for (final placement in _simulateMachine(entry.key, entry.value)) {
      _commitPlacement(placement);
    }
  }



  for (final out in output) {
    print('[TABU out] job=${out.jobId} maq=${out.machineId} '
        'ini=${out.startDate} fin=${out.endDate} '
        'segs=${out.segments.length} '
        '${out.segments.map((s) => "${s.start}→${s.end}").join(" | ")}');
  }
  
  }


// ----------------------------------------------------------------------------
// Asignación greedy por máquina a partir de una secuencia global — mismo
// criterio que evaluateFlujoTotalParallel (menor retraso, desempate por fin
// más temprano). Solo se usa para construir el punto de partida (semillas)
// en formato "assignment" (Map<int, List<ParallelInput>>).
// ----------------------------------------------------------------------------
Map<int, List<ParallelInput>> _greedyAssign(List<ParallelInput> sequence) {
  final Map<int, DateTime> machineAvailable = {
    for (final id in machines.keys) id: startDate,
  };
    final Map<int, String?> lastState = {
    for (final id in machines.keys) id: initialMachineState[id],
  };
  // Racha de uso continuo por máquina, en minutos reales como en las reglas
  // (reemplaza al antiguo conteo de jobs processedCount).
  final Map<int, Duration> continuousUsage = {
    for (final id in machines.keys) id: Duration.zero,
  };
  final Map<int, List<ParallelInput>> assignment = {
    for (final id in machines.keys) id: <ParallelInput>[], // Se guardan los jobs asigandos a cada maquina 
  };

  for (final job in sequence) {
    _ParallelPlacement? best;

    for (final machineId in job.durationsInMachines.keys) { // probar todas las maquinas donde se puede procesar el job 
      final DateTime? freeAt = machineAvailable[machineId];
      if (freeAt == null) continue;

      final _ParallelPlacement candidate = _placeOnMachine(
        job,
        machineId,
        freeAt: freeAt,
        lastState: lastState[machineId],
        continuousUsage: continuousUsage[machineId]!,
      );

      if (best == null ||
          candidate.delay < best.delay ||
          (candidate.delay == best.delay && candidate.end.isBefore(best.end))) { // revisa el delay y el criterio de desempate es el fin mas temprano 
        best = candidate;
      }
    }

    if (best == null) continue;

    final int machineId = best.machineId;
    assignment[machineId]!.add(job); // se le asigna el job a esa maquina 
    machineAvailable[machineId] = best.end;
    lastState[machineId] = job.stateOnMachine(machineId);
    continuousUsage[machineId] = _usageAfter(best); // el descanso lo aplica el motor
  }

  return assignment;
}


Map<int, List<ParallelInput>> _randomAssign(
    List<ParallelInput> jobs, Random random) {
  final Map<int, List<ParallelInput>> assignment = {
    for (final id in machines.keys) id: <ParallelInput>[],
  };

  final shuffled = List<ParallelInput>.from(jobs)..shuffle(random);

  for (final job in shuffled) {
    // CRÍTICO: solo máquinas donde el job realmente puede procesarse.
    final eligible = job.durationsInMachines.keys
        .where((m) => assignment.containsKey(m))
        .toList();
    if (eligible.isEmpty) continue;

    final int machineId = eligible[random.nextInt(eligible.length)];
    final seq = assignment[machineId]!;
    seq.insert(random.nextInt(seq.length + 1), job);
  }

  return assignment;
}


Map<int, List<ParallelInput>> _deepCopyAssignment(
    Map<int, List<ParallelInput>> assignment) {
  return {
    for (final entry in assignment.entries)
      entry.key: List<ParallelInput>.from(entry.value),
  };
}

bool _sameOrder(List<ParallelInput> a, List<ParallelInput> b) {
  if (a.length != b.length) return false;
  for (int k = 0; k < a.length; k++) {
    if (a[k] != b[k]) return false;
  }
  return true;
}

// ----------------------------------------------------------------------------
// RAMA INTRA-MÁQUINA — estrategia de primera mejora.
// Reubica un job dentro de la misma máquina y se detiene en el primer
// movimiento admisible que mejore el F(current) actual.
// ----------------------------------------------------------------------------


//Primera mejora No busca obligatoriamente el mejor movimiento posible.Busca el primer movimiento válido que mejore la solución actual.
_TabuCandidate? _bestIntraMove({
  required Map<int, List<ParallelInput>> assignment, // trabajos de cada maquina 
  required Map<int, _TabuCost> costCache, // costo de cada maquina 
  required _TabuCost currentCost,
  required Map<String, int> tabuList,
  required int iter, 
  required _TabuCost bestCost,
  required Map<ParallelInput, int> uid, //Asigna un identificador único a cada trabaj
  required Random random,
  required int maxAttempts, // maximo numero que se puede probar 
  required bool Function() timeUp, // reloj de la búsqueda (presupuesto)
}) {
  final machineIds =
      assignment.keys.where((m) => assignment[m]!.length > 1).toList() ..shuffle(random); // Filtra únicamente las máquinas que tienen más de un trabajo. y mezla el orden de las maquinas  
  if (machineIds.isEmpty) return null;

  // Mejor vecino admisible que NO mejora a current. Solo se devuelve si
  // ningún intento mejora: así intra también puede salir de un óptimo local.
  _TabuCandidate? bestNonImproving;

  int usedAttempts = 0;
  machineLoop:
  for (int idx = 0; idx < machineIds.length; idx++) {
    final int remainingAttempts = maxAttempts - usedAttempts;
    if (remainingAttempts <= 0) break;
    final int machinesLeft = machineIds.length - idx;
    final int machineBudget =(remainingAttempts + machinesLeft - 1) ~/ machinesLeft; // ceil
    int machineAttempts = 0;

    final int machineId = machineIds[idx];
    final List<ParallelInput> seq = assignment[machineId]!; // obtiene los jobs de la maquina actual 
    final positions = List<int>.generate(seq.length, (i) => i)..shuffle(random); // revuelve los jobs 

    for (final i in positions) { // apenas encuntra una mejora deja esa iteracion 
      final ParallelInput moved = seq[i]; // elige mover un job extra ese job 
      final List<ParallelInput> without = List<ParallelInput>.from(seq) // crea una copia donde de los jobs y elimina el seq[i]
        ..removeAt(i);
      final slots = List<int>.generate(without.length + 1, (k) => k)..shuffle(random); // lista de las posiciones donde se podria insertar 

      for (final j in slots) {
        // Reinsertar en su propia posición (j == i) reproduce la secuencia
        // original: se descarta antes de gastar un intento.
        if (j == i) continue;

        // Se acabó el presupuesto: no hubo mejora (si la hubiera, ya se
        // habría devuelto); se entrega el menos malo visto, si hay.
        if (timeUp()) return bestNonImproving;

        if (machineAttempts >= machineBudget) continue machineLoop;
        machineAttempts++;
        usedAttempts++;

        final List<ParallelInput> trial = List<ParallelInput>.from(without) // guarda la secuencia en trial 
        ..insert(j, moved); // se inserta el job en la posicion indicada 

        final _TabuCost newCost = _machineCost(machineId, trial); // calculo el costo de la maquina 
        final _TabuCost candidateCost = _costWith(costCache, {machineId: newCost}); // costo de la solucion con esta maquina cambiada y las otras igual 

        final int jobA = uid[moved]!; // conseguir el id 
        final int jobB = j > 0
            ? uid[trial[j - 1]]! // busca un trabajo adyacente  si es mayor el de atras si es menos y si es 0 el de adelante 
            : (trial.length > 1 ? uid[trial[1]]! : jobA);
        final String attribute =
            jobA < jobB ? 'intra:${jobA}_$jobB' : 'intra:${jobB}_$jobA'; // crea movimento tabu 

        // Vecino que tenía antes de moverse (el de atrás; si era el primero,
        // el de adelante). Al aplicar se veta volver a juntarlos: deshacer.
        final int jobC = i > 0 ? uid[seq[i - 1]]! : uid[seq[1]]!;
        final String tabuOnApply =
            jobA < jobC ? 'intra:${jobA}_$jobC' : 'intra:${jobC}_$jobA';

        final bool isTabu = (tabuList[attribute] ?? -1) > iter;  // revisa si es un mov tabu 
        final bool aspiration = candidateCost < bestCost; // permite aunque sea tabu 
        if (isTabu && !aspiration) continue;

        final candidate = _TabuCandidate(
          isIntra: true,
          machineA: machineId,
          newSequenceA: trial,
          newCostA: newCost,
          attribute: attribute,
          tabuOnApply: tabuOnApply,
          costAfter: candidateCost,
        );

        // Primera mejora: el primero que supera a current se devuelve ya.
        if (candidateCost < currentCost) return candidate;

        // No mejora: se guarda si es el menos malo hasta ahora.
        if (bestNonImproving == null ||
            candidateCost < bestNonImproving.costAfter) {
          bestNonImproving = candidate;
        }
      }
    }
  }
  return bestNonImproving; // null si todos los intentos eran tabú

}
// ----------------------------------------------------------------------------
// RAMA INTER-MÁQUINA — estrategia de mejor mejora.
// Saca un job de su máquina origen, prueba las máquinas destino elegibles
// ordenadas por apalancamiento (menor carga primero) y, para cada una,
// todos los k+1 huecos de inserción. Se queda con el mejor candidato
// admisible; si todos están vetados, aplica la aspiración de "todo es tabú".
// ----------------------------------------------------------------------------
_TabuCandidate? _bestInterMove({
  required Map<int, List<ParallelInput>> assignment,
  required Map<int, _TabuCost> costCache, // costo de las maquinas previas 
  required Map<String, int> tabuList,
  required int iter,
  required _TabuCost bestCost,
  required Map<ParallelInput, int> uid,
  required Map<ParallelInput, int> currentMachineOf,
  required Map<ParallelInput, _TabuCost> jobDelay, // ganancia de remoción por job
  required Random random,
  required int jobSamples,
  required int maxDestinations,
  required bool Function() timeUp, // reloj de la búsqueda (presupuesto)
}) {
  const _TabuCost noGain = _TabuCost(0, 0);
  final allJobs = currentMachineOf.keys.toList()..shuffle(random); // saca todos los jobs y los mezcla (empates al azar)
  allJobs.sort((a, b) =>
      (jobDelay[b] ?? noGain).compareTo(jobDelay[a] ?? noGain)); // mayor ganancia en el objetivo primero; desempata el flujo
  final sampled = allJobs.take(jobSamples); // los jobSamples jobs que más pesan en el objetivo

  _TabuCandidate? bestAdmissible;
  _TabuCandidate? bestOverall; // ignorando tabú, para el fallback "todo es tabú"

  for (final job in sampled) {
    // Sin tiempo: se devuelve el mejor admisible visto. El fallback "todo
    // es tabú" (bestOverall) solo vale si se recorrió la lista completa.
    if (timeUp()) return bestAdmissible;
    final int machineFrom = currentMachineOf[job]!; // de que maquina viene 
    final List<ParallelInput> seqFrom = assignment[machineFrom]!; // secuencia de orrigen 
    final List<ParallelInput> without = List<ParallelInput>.from(seqFrom) // quita el job 
      ..remove(job);
    final _TabuCost newCostFrom = _machineCost(machineFrom, without); // calcula el costo de la maquina 

    // Carga del destino: con makespan su C_max (value); con los demás objetivos, su flujo.
    int load(int m) => switch (_objective) {
          TabuObjective.makespan => costCache[m]?.value ?? 0,
          TabuObjective.idle => costCache[m]?.end ?? 0,
          _ => costCache[m]?.flow ?? 0,
        };
    final eligible = job.durationsInMachines.keys.where((m) => m != machineFrom && assignment.containsKey(m)).toList()..sort((a, b) => load(a)
          .compareTo(load(b))); // apalancamiento: máquinas destino elegibles, menos cargadas primero

    for (final machineTo in eligible.take(maxDestinations)) { // cuantas maquinas de destino probar 
      final List<ParallelInput> seqTo = assignment[machineTo]!; // obtiene la secuencia de destino 
 // prueba todas las combinaciones del job extraido 
      for (int slot = 0; slot <= seqTo.length; slot++) {
        if (timeUp()) return bestAdmissible;
        final List<ParallelInput> trialTo = List<ParallelInput>.from(seqTo) // crear la secuencia final
          ..insert(slot, job);
        final _TabuCost newCostTo = _machineCost(machineTo, trialTo); // se calcula el costo 

        final _TabuCost candidateCost = _costWith(costCache, { // costo de la solucion con origen y destino cambiados 
          machineFrom: newCostFrom,
          machineTo: newCostTo,
        });

        final String attribute = 'inter:${uid[job]}:$machineTo'; // llevar el job a machineTo
        final String tabuOnApply = 'inter:${uid[job]}:$machineFrom'; // al aplicar: vetar que regrese
        final bool isTabu = (tabuList[attribute] ?? -1) > iter; // se guarda como la id maquina y id job 
        final bool aspiration = candidateCost < bestCost;

        final candidate = _TabuCandidate(
          isIntra: false,
          machineA: machineFrom,
          machineB: machineTo,
          newSequenceA: without,
          newSequenceB: trialTo,
          newCostA: newCostFrom,
          newCostB: newCostTo,
          attribute: attribute,
          tabuOnApply: tabuOnApply,
          costAfter: candidateCost,
        );

        if (bestOverall == null ||
            candidate.costAfter < bestOverall.costAfter) {
          bestOverall = candidate;
        }
        if ((!isTabu || aspiration) &&
            (bestAdmissible == null ||
                candidate.costAfter < bestAdmissible.costAfter)) {
          bestAdmissible = candidate;
        }
      }
    }
  }

  // Aspiración por "todo es tabú".
  return bestAdmissible ?? bestOverall;
}

// ----------------------------------------------------------------------------
// BUCLE PRINCIPAL
// ----------------------------------------------------------------------------
void tabuSearchRule({TabuParams params = const TabuParams()}){ // busacr hasta 4 segundos 
  if (inputJobs.length < 2) {
    _clearSchedule();
    _assignJobsToMachines();  // busac donde hayan varios trabajo
    return;
  }

  _objective = params.objective; // funcion objetivo elegida en TabuParamsDialog 
  final int n = inputJobs.length; // tamalno de jobs 
  final Random random = Random(params.seed);
  final Random startRandom = Random(params.seed + 1);
  // Dos relojes. [setupWatch] mide la preparación (semillas, incluidas las
  // reglas dinámicas, y estado inicial). [watch] mide SOLO la búsqueda y
  // arranca justo antes del bucle: el presupuesto de tiempo se cuenta sobre
  // él, así las semillas no le quitan tiempo a la búsqueda.
  final Stopwatch setupWatch = Stopwatch()..start();
  final Stopwatch watch = Stopwatch();


    // Llegan desde la interfaz. Se acotan aqui para que un valor invalido
  // no desactive silenciosamente una rama completa.
  final int maxIterations   = params.maxIterations.clamp(1, 100000);
  final int intraAttempts   = params.intraAttempts.clamp(1, 100000);
  final int interJobSamples = params.interJobSamples.clamp(1, n);
  final int maxDestinations = params.maxDestinations.clamp(1, 100);
  final int timeBudgetMs    = params.timeBudgetMs.clamp(100, 600000);
  final bool randomStart    = params.randomStart;

  const int minTenure = 5;
  const int maxTenure = 12;
  const int shortTenure = 2;



  const int s1 = 10; // estancamiento -> intensificar
  const int s2 = 25; // estancamiento -> diversificar

  final Map<ParallelInput, int> uid = {
    for (int k = 0; k < n; k++) inputJobs[k]: k, // se le asigan ids unicos a cada trabajos 
  };

   // --- Semillas: se evalúan las 9 reglas de despacho + orden recibido ---
  // Siempre se calculan, se usen o no como arranque: sirven de referencia.
  Map<int, List<ParallelInput>> seedAssignment = _greedyAssign(inputJobs);
  _TabuCost seedCost = _totalCost(seedAssignment);

  for (final seedSequence in _seedSolutions(_objective)) {
    final candidateAssignment = _greedyAssign(seedSequence);
    final candidateCost = _totalCost(candidateAssignment);
    if (candidateCost < seedCost) {
      seedAssignment = candidateAssignment;
      seedCost = candidateCost;
    }
  }

  // Semillas dinámicas: horarios que ningún ordenamiento estático + greedy
  // reproduce. Se miden con el mismo _totalCost, así TABU nunca arranca peor
  // que la mejor regla dinámica en el objetivo elegido.
  final int seededJobs = _assignedJobs(seedAssignment);
  for (final candidateAssignment in _dynamicSeedAssignments(_objective)) {
    // Una semilla que coloca menos trabajos tendría menos flujo solo por
    // eso: no es comparable, se descarta.
    if (_assignedJobs(candidateAssignment) != seededJobs) continue;
    final candidateCost = _totalCost(candidateAssignment);
    if (candidateCost < seedCost) {
      seedAssignment = candidateAssignment;
      seedCost = candidateCost;
    }
  }

  // --- Punto de partida efectivo ---
  Map<int, List<ParallelInput>> bestAssignment;
  _TabuCost bestCost;

  if (randomStart) {
    bestAssignment = _randomAssign(inputJobs, startRandom);
    bestCost = _totalCost(bestAssignment);
  } else {
    bestAssignment = seedAssignment;
    bestCost = seedCost;
  }

  final _TabuCost initialCost = bestCost;



  Map<int, List<ParallelInput>> currentAssignment = // copia 
      _deepCopyAssignment(bestAssignment);
  _TabuCost currentCost = bestCost;

  final Map<int, _TabuCost> costCache = { 
    for (final entry in currentAssignment.entries)
      entry.key: _machineCost(entry.key, entry.value),
  }; // el costo (objetivo + flujo) de cada maquina 

  final Map<ParallelInput, int> currentMachineOf = {
    for (final entry in currentAssignment.entries)
      for (final job in entry.value) job: entry.key,
  };
// en que job esta cada maquina 
  final Map<ParallelInput, _TabuCost> jobDelay = {}; // ganancia de remoción por job (ver _machineRemovalGains)
  for (final entry in currentAssignment.entries) {
    jobDelay.addAll(_machineRemovalGains(entry.key, entry.value));
  }
  // calculo del retraso de cada Job

  final Map<String, int> tabuList = {};
  final Map<String, int> moveFrequency = {}; // memoria de largo plazo
  int noImprove = 0;
  int iter = 0;
  bool intensifying = false;

  // Termina la preparación: desde aquí corre el presupuesto de tiempo.
  setupWatch.stop();
  watch.start();
  bool timeUp() => watch.elapsedMilliseconds >= timeBudgetMs;

  while (iter < maxIterations && watch.elapsedMilliseconds < timeBudgetMs) { // tiempo menor y iteraciones menor misma iteracion saca dos rams 
    final intraCandidate = _bestIntraMove(
      assignment: currentAssignment,
      costCache: costCache,
      currentCost: currentCost,
      tabuList: tabuList,
      iter: iter,
      bestCost: bestCost,
      uid: uid,
      random: random,
      maxAttempts: intraAttempts,
      timeUp: timeUp,
    );

    final interCandidate = _bestInterMove(
      assignment: currentAssignment,
      costCache: costCache,
      tabuList: tabuList,
      iter: iter,
      bestCost: bestCost,
      uid: uid,
      currentMachineOf: currentMachineOf,
      jobDelay: jobDelay,
      random: random,
      jobSamples: interJobSamples,
      maxDestinations: maxDestinations,
      timeUp: timeUp,
    );

    _TabuCandidate? chosen;
    if (intraCandidate != null && interCandidate != null) { // escoje el menor de ambos candidatos 
      chosen = intraCandidate.costAfter <= interCandidate.costAfter
          ? intraCandidate
          : interCandidate;
    } else {
      chosen = intraCandidate ?? interCandidate;
    }

    if (chosen == null) {
      // Sin vecino aplicable: cuenta como iteración sin mejora y, a diferencia
      // de antes (iter++ + continue), cae igual al control de estancamiento,
      // para que la intensificación (s1) y la diversificación (s2) se disparen.
      noImprove++;
    } else {
      // --- Aplicar el movimiento elegido ---
      currentAssignment[chosen.machineA] = chosen.newSequenceA; // Actualiza la maquina 
      costCache[chosen.machineA] = chosen.newCostA; // actualiza el costo 
      jobDelay.addAll(_machineRemovalGains(chosen.machineA, chosen.newSequenceA)); // Actualiza los retrasos 
      if (!chosen.isIntra) {
        currentAssignment[chosen.machineB!] = chosen.newSequenceB!;
        costCache[chosen.machineB!] = chosen.newCostB!; // Actualiza la lamquina a la que se le saca 
        jobDelay.addAll(_machineRemovalGains(chosen.machineB!, chosen.newSequenceB!));
        for (final job in chosen.newSequenceB!) {
          currentMachineOf[job] = chosen.machineB!;
        }
      }
      currentCost = chosen.costAfter; // actualiza el total de la solcion global 

      // --- Registrar atributo tabú (tenencia dinámica ~ √n) ---
      final int tenure = intensifying // verifica si esta intensificando 
          ? shortTenure
          : minTenure + random.nextInt(maxTenure - minTenure + 1); // en el ternure puede salir cualquiera entre maximo y minimo 
      tabuList[chosen.attribute] = iter + tenure;
      tabuList[chosen.tabuOnApply] = iter + tenure;
      moveFrequency[chosen.attribute] =(moveFrequency[chosen.attribute] ?? 0) + 1; //  Guardar la frecuencia de los moviminetos tabu 
      if (iter % 25 == 0) {
        tabuList.removeWhere((_, expiration) => expiration <= iter);
      } // eliminan movimientso tabu expirados 

      // --- ¿F(S') < F(best)? ---
      if (currentCost < bestCost) {
        // Recalcular exacto antes de aceptar (protege contra deriva de caché).
        final verified = _totalCost(currentAssignment); // revisa el nuevo costo ganador 
        currentCost = verified;
        if (verified < bestCost) {
          bestCost = verified; // guarda la nueva solucion 
          bestAssignment = _deepCopyAssignment(currentAssignment);
          noImprove = 0;
          intensifying = false;
        } else {
          noImprove++;
        }
      } else {
        noImprove++;
      }
    }

    // --- Control de estancamiento ---
    if (noImprove == s1) {
      // Intensificar: current <- best, tenencia corta.
      currentAssignment = _deepCopyAssignment(bestAssignment);
      currentCost = bestCost;
      for (final entry in currentAssignment.entries) {
        costCache[entry.key] = _machineCost(entry.key, entry.value);
        jobDelay.addAll(_machineRemovalGains(entry.key, entry.value));
        for (final job in entry.value) {
          currentMachineOf[job] = entry.key;
        }
      }
      intensifying = true;
    } else if (noImprove >= s2) { 
      tabuList.clear();
      // Diversificar: penaliza los atributos más frecuentes y perturba.
      final frequentAttributes = moveFrequency.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      for (final entry in frequentAttributes.take(5)) { // penaliza los 5 movimiento mas usados 
        tabuList[entry.key] = iter + maxTenure * 2;
      } // penaliza los movimientos muy frecuentes 

      moveFrequency.updateAll((_, count) => count ~/ 2);
      moveFrequency.removeWhere((_, count) => count == 0);

      currentAssignment = _deepCopyAssignment(bestAssignment);
      final machineIds = currentAssignment.keys.toList();
      for (int p = 0; p < max(2, n ~/ 6); p++) { // perturba la solucion  saca y mete jobs de usu maquinas en otras 
        final from = machineIds[random.nextInt(machineIds.length)];// maquinas 
        if (currentAssignment[from]!.isEmpty) continue;
        final job = currentAssignment[from]! // los jobs 
            .removeAt(random.nextInt(currentAssignment[from]!.length)); // remueve uno 
        final eligibleTargets =job.durationsInMachines.keys.where((m) => m != from  && currentAssignment.containsKey(m)).toList(); // mauinas donde se pueda trabajar 
        if (eligibleTargets.isEmpty) {
          currentAssignment[from]!.add(job);
          continue;
        }
        final to = eligibleTargets[random.nextInt(eligibleTargets.length)]; // eleige una mauina destino aleatoriamente 
        final insertAt = random.nextInt(currentAssignment[to]!.length + 1); // posicion aleatoria 
        currentAssignment[to]!.insert(insertAt, job); // inserta 
      }

      for (final entry in currentAssignment.entries) { // actualiza todo 
        costCache[entry.key] = _machineCost(entry.key, entry.value); 
        jobDelay.addAll(_machineRemovalGains(entry.key, entry.value));
        for (final job in entry.value) {
          currentMachineOf[job] = entry.key;
        }
      }
      // recalcula el total 
      currentCost = _totalCost(currentAssignment);
      noImprove = 0;
      intensifying = false;
    }

    iter++;
  }
  watch.stop(); // solo cuenta la búsqueda, sin el commit final
  // _assignJobsToMachines() would re-pick each job's machine on its own
  // greedy logic, discarding the inter-machine moves the search just made —
  // so the output is built directly from bestAssignment instead.
  _clearSchedule();
  jobsInMachines = bestAssignment;
  inputJobs = [
    for (final machineId in bestAssignment.keys) ...bestAssignment[machineId]!
  ];
  _commitBestAssignment(bestAssignment);

  // El bucle sale por iter >= maxIterations o por tiempo; si quedaron
  // iteraciones sin hacer, la causa fue el presupuesto de tiempo.
  tabuStats = TabuRunStats(
    iterations: iter,
    maxIterations: maxIterations,
    elapsedMs: watch.elapsedMilliseconds,
    timeBudgetMs: timeBudgetMs,
    objective: _objective,
    initialValue: _reportedValue(initialCost),
    bestValue: _reportedValue(bestCost),
    stoppedByTime: iter < maxIterations,
  );
  final String mejora = tabuStats!.improvementPercent.toStringAsFixed(1);
  print('[TABU parallel intra/inter] n=$n · iteraciones=$iter · '
      'semillas ${setupWatch.elapsedMilliseconds} ms · '
      'busqueda ${watch.elapsedMilliseconds} ms');

  print('[Iteraciones totales Criterio de parada] = $maxIterations ');

  print('Randomizacion Activada: $randomStart');

  print('[TABU parallel intra/inter] ${_objective.label}: '
      '${_reportedValue(initialCost)} → ${_reportedValue(bestCost)} ${_objective.unit} '
      '($mejora% de mejora) · flujo total: ${initialCost.flow} → '
      '${bestCost.flow} min');
}
}
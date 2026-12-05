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
import 'dart:math';

class SingleMachineInput {
  final int jobId;
  final Duration machineDuration;
  final DateTime dueDate;
  final int priority;
  final DateTime availableDate;

  /// Product family / job-type label used as the row/column key in the
  /// state-based setup matrix (e.g. "A", "B", "C").
  final String jobState;

  /// Whether this job's processing on this machine may be split by a
  /// work-shift boundary, the continuous-use rest cap, or a maintenance
  /// window. False means its start is delayed until a window opens up that
  /// fits the whole duration uninterrupted.
  final bool interruptible;

  SingleMachineInput(
    this.jobId,
    this.machineDuration,
    this.dueDate,
    this.priority,
    this.availableDate, {
    this.jobState = 'A',
    this.interruptible = true,
  });
}

class SingleMachineOutput {
  final int jobId;
  final Duration processingTime;
  final DateTime startDate;
  final DateTime endDate;
  final DateTime dueDate;
  final Duration delay;
  final List<ProcessingSegment> segments;
  final List<ProcessingSegment> setupSegments;

  SingleMachineOutput(
    this.jobId,
    this.processingTime,
    this.startDate,
    this.endDate,
    this.dueDate,
    this.delay, {
    List<ProcessingSegment>? segments,
    this.setupSegments = const [],
  }) : segments = segments ?? [ProcessingSegment(startDate, endDate)];
}

/// A fully computed placement for one job that has NOT been committed yet.
///
/// Produced by `SingleMachine._trial`, consumed by `SingleMachine._commit`.
/// Keeping the two apart is what lets the dynamic rules compare several
/// contenders and then schedule the winner with exactly the placement it was
/// judged on, instead of computing it twice and hoping the two agree.
class _SingleMachineTrial {
  final SingleMachineInput job;
  final List<ProcessingSegment> setupSegments;
  final SegmentedSchedule schedule;

  /// The machine's continuous-use streak once this job is done — carried
  /// into the next job on commit.
  final Duration continuousUsageAfter;

  const _SingleMachineTrial({
    required this.job,
    required this.setupSegments,
    required this.schedule,
    required this.continuousUsageAfter,
  });

  /// Where the machine actually starts working for this job: the setup, when
  /// there is one, otherwise the processing itself.
  DateTime get start =>
      setupSegments.isNotEmpty ? setupSegments.first.start : schedule.startDate;

  DateTime get end => schedule.completionTime;
}

// ── TABU Single Machine: tipos ──────────────────────────────────────────────

/// Costo de una secuencia en el TABU Single Machine: valor del objetivo
/// (minutos, o trabajos en tardyJobs) y flujo total ΣFj como desempate.
class _SingleMachineTabuCost {
  final int value;
  final int flow;

  /// Aporte de cada trabajo al objetivo (jobId → minutos, o 1 en tardyJobs). La
  /// rama insert lo usa como peso al sortear qué trabajos mover, igual que
  /// jobContribution en flexible_flow_shop.dart.
  final Map<int, int> contributionByJob;

  const _SingleMachineTabuCost(this.value, this.flow,
      [this.contributionByJob = const {}]);

  int compareTo(_SingleMachineTabuCost other) => value != other.value
      ? value.compareTo(other.value)
      : flow.compareTo(other.flow);

  bool operator <(_SingleMachineTabuCost other) => compareTo(other) < 0;
}

/// Una secuencia ya evaluada y su costo.
class _SingleMachineTabuSolution {
  final List<SingleMachineInput> sequence;
  final _SingleMachineTabuCost cost;

  const _SingleMachineTabuSolution(this.sequence, this.cost);
}

/// Mejor vecino de una rama (insert o swap). El filtro tabú revisa
/// [attribute]; al aplicarlo se vetan [attribute] y [tabuOnApply].
class _SingleMachineTabuMove {
  final List<SingleMachineInput> sequence;
  final _SingleMachineTabuCost cost;
  final String attribute;
  final String tabuOnApply;

  const _SingleMachineTabuMove({
    required this.sequence,
    required this.cost,
    required this.attribute,
    required this.tabuOnApply,
  });
}

class SingleMachine {


  final int machineId;
  final DateTime startDate;

  /// Settings and objective of GENETICS, chosen in the algorithm picker.
  final GeneticParams geneticParams;

  /// Job ids in the order the user chose (rule SECUENCIA_USUARIO).
  final List<int>? userSequence;

  /// Parámetros del TABU, desde la interfaz (TabuParamsDialog).
  final TabuParams tabuParams;

  /// Resumen de la corrida del TABU (TabuStatsCard); null si la regla no fue
  /// TABU.
  TabuRunStats? tabuStats;

  final Tuple2<TimeOfDay, TimeOfDay> workingSchedule; // like 8-17

  List<SingleMachineInput> input = [];
  List<SingleMachineOutput> output = [];

  // ── Setup-time state ──────────────────────────────────────────────────────
  // stateSetupMatrix: machineId → fromState → toState → minutes.
  // Only the entry for [machineId] is used; the map wrapper is kept so the
  // structure is identical to every other environment and the same
  // buildMachineStateSetupMatrix helper can populate it.
  final Map<int, Map<String, Map<String, int>>>? stateSetupMatrix;

  /// machineId → state letter (A-J) the machine starts this order in,
  /// before its first job.
  final Map<int, String> initialMachineState;

  // Tracks the job-state of the job that last ran on the machine.
  // Starts as the machine's configured initial state, so its first job can
  // pay a real changeover instead of always zero; with no initial state
  // configured, starts null (cold start → no setup cost for the first job),
  // same as before this field existed.
  late String? _lastJobState;

  // Machine inactivity support.
  // continueCapacity is interpreted as MINUTES of continuous processing
  // allowed before a mandatory rest of restTime — not a job count — so a
  // single long job can be preempted mid-processing, same as a run of
  // several short jobs.
  final List<MachineInactivityEntity> machineInactivities;
  final int continueCapacity;
  final Duration? restTime;

  /// How long the machine has been running continuously since its last
  /// pause (of any kind — rest, work-shift end, or maintenance).
  Duration _continuousUsage = Duration.zero;
  late final PreemptionEngine _preemptionEngine;

  SingleMachine(
    this.machineId,
    this.startDate,
    this.workingSchedule,
    this.input,
    String rule, {
    this.stateSetupMatrix,
    this.initialMachineState = const {},
    this.machineInactivities = const [],
    this.continueCapacity = 0,
    this.restTime,
    this.geneticParams = const GeneticParams(),
    this.userSequence,
    this.tabuParams = const TabuParams(),
  }) {
    _lastJobState = initialMachineState[machineId];
    _preemptionEngine = PreemptionEngine(
      workingSchedule: workingSchedule,
      maintenanceWindows: machineInactivities,
      continuousUseCap:
          continueCapacity > 0 ? Duration(minutes: continueCapacity) : Duration.zero,
      restDuration: restTime ?? Duration.zero,
    );
    switch (rule) {
      //case "JHONSON":jhonsonRule();break;
      case "EDD": eddRule(); break;
      case "SPT": sptRule(); break;
      case "LPT": lptRule(); break;
      case "FIFO": fifoRule(); break;
      case "WSPT": wsptRule(); break;
      case "EDD_ADAPTADO": eddRuleAdapted(); break;
      case "SPT_ADAPTADO": sptRuleAdapted(); break;
      case "LPT_ADAPTADO": lptRuleAdapted(); break;
      case "FIFO_ADAPTADO": fifoRuleAdapted(); break;
      case "WSPT_ADAPTADO": wsptRuleAdapted(); break;
      case "MINSLACK": scheduleMinimumSlack(); break;
      case "MS": scheduleMinimumSlack(); break;
      case "CR": scheduleCriticalRatio(); break;
      case "ATCS": scheduleATCS(); break;
      case "GENETICS": scheduleGeneticAlgorithm(settings: geneticParams); break;
      case "SECUENCIA_USUARIO": scheduleUserSequence(); break;
      case "TABU": tabuSearchRule(params: tabuParams); break;
      default:
        // Without this an unknown rule silently produced an empty schedule,
        // which the UI renders as "no hay nada que programar" rather than as
        // the configuration error it is.
        throw ArgumentError('Regla de despacho desconocida: "$rule"');
    }
  }

  // ── Setup-time helper ─────────────────────────────────────────────────────

  /// Returns s_{fromState → toState} for [machineId].
  /// Returns [Duration.zero] on cold start (null fromState) or missing cell.
  Duration _setupDuration(String? fromState, String toState) {
    if (stateSetupMatrix == null || fromState == null) return Duration.zero;
    final minutes = stateSetupMatrix![machineId]?[fromState]?[toState];
    return minutes != null ? Duration(minutes: minutes) : Duration.zero;
  }

  // ── Working-schedule helpers ───────────────────────────────────────────────

  DateTime _getStartTime(DateTime availableDate) {
    final workStart = DateTime(
      startDate.year, startDate.month, startDate.day,
      workingSchedule.value1.hour, workingSchedule.value1.minute,
    );
    return availableDate.isBefore(workStart) ? workStart : availableDate;
  }

  /// Pushes [current] to the next working-day start if adding [duration]
  /// would exceed the end of the current working day.
  DateTime _getAvailableStartTime(DateTime current, Duration duration) {
    final endMinutes =
        workingSchedule.value2.hour * 60 + workingSchedule.value2.minute;
    final currentMinutes =
        current.hour * 60 + current.minute + duration.inMinutes;
    if (currentMinutes > endMinutes) {
      final next = current.add(const Duration(days: 1));
      return DateTime(next.year, next.month, next.day,
          workingSchedule.value1.hour, workingSchedule.value1.minute);
    }
    return current;
  }

  // ── Core assignment ───────────────────────────────────────────────────────

  /// Simulates [job] starting no earlier than [at], WITHOUT committing
  /// anything — no field of this class is written, nothing is appended to
  /// [output].
  ///
  /// This is safe to call repeatedly on competing candidates because
  /// [PreemptionEngine.computeSegments] is a pure function of its arguments;
  /// all the state that evolves during scheduling lives here and is passed
  /// in explicitly ([_lastJobState], [_continuousUsage]).
  ///
  /// The dynamic (*_ADAPTADO) rules use it to compare contenders; [_assignJob]
  /// uses it to compute the placement it then commits, so the schedule a
  /// candidate was chosen for is exactly the schedule it gets.
  _SingleMachineTrial _trial(SingleMachineInput job, DateTime at) {
    // 1. Setup for the transition out of the machine's current state.
    final setup = _setupDuration(_lastJobState, job.jobState);

    // 2. Setup then processing, both through the preemption engine. The
    //    job's interruption flag governs the pair: interruptible → each may
    //    be split by a shift end / maintenance / rest cap; not
    //    interruptible → one contiguous block, processing starting the
    //    instant setup ends.
    final placed = _preemptionEngine.computeSetupAndProcessing(
      earliestStart: at,
      setupDuration: setup,
      processingDuration: job.machineDuration,
      priorContinuousUsage: _continuousUsage,
      interruptible: job.interruptible,
    );

    return _SingleMachineTrial(
      job: job,
      setupSegments: placed.setupSegments,
      schedule: placed.processing,
      continuousUsageAfter: placed.continuousUsageAfter,
    );
  }

  /// Commits a placement produced by [_trial]: appends the output row and
  /// advances the machine's state. Returns the new schedule pointer.
  DateTime _commit(_SingleMachineTrial trial) {
    final job = trial.job;
    final schedule = trial.schedule;
    final DateTime end = schedule.completionTime;
    final Duration delay = end.isAfter(job.dueDate)
        ? end.difference(job.dueDate)
        : Duration.zero;

    output.add(SingleMachineOutput(
      job.jobId, job.machineDuration, schedule.startDate, end, job.dueDate,
      delay,
      segments: schedule.segments,
      setupSegments: trial.setupSegments,
    ));

    // Remember this job's state and continuous-usage streak for the next
    // iteration (a pause during this job already reset the streak).
    _lastJobState = job.jobState;
    _continuousUsage = trial.continuousUsageAfter;

    return end;
  }

  /// Schedules [job] at [scheduleTime], prepending the setup duration
  /// s_{_lastJobState → job.jobState} before processing.
  ///
  /// Returns the updated schedule pointer (= end of this job's processing).
  DateTime _assignJob(SingleMachineInput job, DateTime scheduleTime) =>
      _commit(_trial(job, scheduleTime));

  // ── Dispatching rules ─────────────────────────────────────────────────────

  void eddRule() {
    input.sort((a, b) => a.dueDate.compareTo(b.dueDate));
    _runSequence();
  }

  void sptRule() {
    input.sort((a, b) => a.machineDuration.compareTo(b.machineDuration));
    _runSequence();
  }

  void lptRule() {
    input.sort((a, b) => b.machineDuration.compareTo(a.machineDuration));
    _runSequence();
  }

  void fifoRule() {
    input.sort((a, b) => a.availableDate.compareTo(b.availableDate));
    _runSequence();
  }

  void wsptRule() {
    input.sort((a, b) =>
        (b.priority / b.machineDuration.inMinutes)
            .compareTo(a.priority / a.machineDuration.inMinutes));
    _runSequence();
  }

  // ── Dynamic rules ─────────────────────────────────────────────────────────
  //
  // These do NOT pre-sort. They decide one job at a time, at the moment the
  // machine frees up, among the jobs released by then, comparing each
  // contender's EFFECTIVE span — setup out of the machine's current state
  // plus processing plus whatever the preemption engine stretches it by. See
  // _runDynamic and lib/services/scheduling/dynamic_dispatch.dart.
  //
  // MS, CR and ATCS belong here too: the literature defines their index in
  // terms of the clock t. They used to be sorted once — MS and CR against
  // each job's release date, ATCS against nominal processing times with no
  // release gate and no setup term — which froze the very quantity they
  // measure. Now t is the schedule's clock at each decision, so a machine
  // paused for maintenance eats into every pending job's slack.

  void eddRuleAdapted() => _runDynamic(DispatchCriterion.edd);
  void sptRuleAdapted() => _runDynamic(DispatchCriterion.spt);
  void lptRuleAdapted() => _runDynamic(DispatchCriterion.lpt);
  void fifoRuleAdapted() => _runDynamic(DispatchCriterion.fifo);
  void wsptRuleAdapted() => _runDynamic(DispatchCriterion.wspt);

  void scheduleMinimumSlack() => _runDynamic(DispatchCriterion.ms);
  void scheduleCriticalRatio() => _runDynamic(DispatchCriterion.cr);
  void scheduleATCS() => _runDynamic(DispatchCriterion.atcs);

  // ── Sequential runner ─────────────────────────────────────────────────────

  /// Walks the (already-sorted) [input] list in order, calling [_assignJob]
  /// for each job and threading the schedule-time pointer through.
  ///
  /// This is the single place where setup times are injected: [_assignJob]
  /// prepends s_{prev → current} before every job's processing window.
  void _runSequence() {
    // Reset state tracking so re-entrant calls (e.g. from genetics) start clean.
    _lastJobState = initialMachineState[machineId];
    _continuousUsage = Duration.zero;
    output.clear();

    if (input.isEmpty) return;
    DateTime scheduleTime = _getStartTime(input.first.availableDate);

    for (final job in input) {
      // Un trabajo no puede empezar antes de llegar: arranca en
      // max(fin del anterior, availableDate), así ningún trabajo queda
      // programado antes de existir (Fj = Cj − rj nunca es negativo). Es la
      // misma regla que usan _runDynamic (evaluationTime) y flow_shop.dart
      // (_simulateJob).
      final DateTime at = job.availableDate.isAfter(scheduleTime)
          ? job.availableDate
          : scheduleTime;
      scheduleTime = _assignJob(job, at);
    }
  }

  // ── Dynamic runner ────────────────────────────────────────────────────────

  /// Event-driven dispatch: instead of freezing an order up front, decide the
  /// next job each time the machine frees up.
  ///
  /// At every decision point only the jobs that can EFFECTIVELY start
  /// earliest compete (see selectNext), and each contender is simulated
  /// through the preemption engine so the quantity
  /// being compared is its real occupancy of the machine — including the
  /// changeover out of whatever state the previous job left, and including
  /// any split caused by a shift boundary, maintenance window or rest cap.
  /// That is what makes a job with a short nominal processing time but an
  /// expensive setup lose to one that runs clean.
  void _runDynamic(DispatchCriterion criterion) {
    // Same reset as _runSequence: the genetic and tabu searches re-enter the
    // scheduler repeatedly and must each start from a clean machine.
    _lastJobState = initialMachineState[machineId];
    _continuousUsage = Duration.zero;
    output.clear();

    if (input.isEmpty) return;

    final pending = List<SingleMachineInput>.from(input);
    final DateTime firstRelease =
        earliestRelease(pending, (job) => job.availableDate)!;
    DateTime scheduleTime = _getStartTime(firstRelease);
    final AtcsParameters? atcs = criterion == DispatchCriterion.atcs
        ? _atcsParameters(scheduleTime)
        : null;

    // Rebuilt in dispatch order so `input` reflects the sequence actually
    // scheduled — callers (and the genetic algorithm) read it as the result.
    final sequenced = <SingleMachineInput>[];

    while (pending.isNotEmpty) {
      final selected = selectNext<SingleMachineInput>(
        pending: pending,
        decisionTime: scheduleTime,
        releaseTime: (job) => job.availableDate,
        criterion: criterion,
        atcs: atcs,
        evaluate: (job, at) {
          final trial = _trial(job, at);
          return DispatchCandidate(
            job: job,
            start: trial.start,
            end: trial.end,
            span: trial.end.difference(at).isNegative
                ? Duration.zero
                : trial.end.difference(at),
            dueDate: job.dueDate,
            releaseDate: job.availableDate,
            priority: job.priority,
            jobId: job.jobId,
            setup: segmentsDuration(trial.setupSegments),
          );
        },
      );

      if (selected == null) {
        // Unreachable in practice: selectNext only returns null for an empty
        // list (it throws when every job is unplaceable). Guard anyway —
        // this runs on the UI isolate, so a spin here would freeze the app.
        // Schedule what is left in order rather than looping or dropping it.
        for (final job in pending) {
          scheduleTime = _assignJob(job, scheduleTime);
          sequenced.add(job);
        }
        pending.clear();
        break;
      }

      // selectNext is non-delay on effective starts: the winner is a job
      // that can really begin at t* = the earliest instant any job can, so
      // if the rule's favourite was held back by an interruption another
      // job took the machine, and if nobody could start at scheduleTime the
      // clock has jumped to t*. Re-run the trial from the same instant it
      // was judged from, so the committed placement is the one compared.
      final job = selected.job;
      scheduleTime = _assignJob(
        job,
        evaluationTime(job, scheduleTime, (j) => j.availableDate),
      );
      sequenced.add(job);
      pending.remove(job);
    }

    input = sequenced;
  }

  // ── Metric helpers ────────────────────────────────────────────────────────

  /// Fits the ATCS parameters to this instance (see
  /// [AtcsParameters.calibrate]). The makespan estimate is the textbook
  /// single-machine one, Σp_j + n·s̄, turned into calendar time on this
  /// machine so it is comparable with the due dates.
  AtcsParameters _atcsParameters(DateTime start) {
    final int n = input.length;
    final double meanProcessing = input.fold<double>(
            0, (sum, job) => sum + job.machineDuration.inSeconds / 60.0) /
        n;
    final double meanSetup = meanPairwiseSetupMinutes<SingleMachineInput>(
      input,
      (from, to) => _setupDuration(from.jobState, to.jobState),
    );
    final double workMinutes = n * (meanProcessing + meanSetup);

    return AtcsParameters.calibrate(
      start: start,
      dueDates: input.map((job) => job.dueDate),
      meanProcessingMinutes: meanProcessing,
      meanSetupMinutes: meanSetup,
      makespanMinutes: calendarMinutes(
        _preemptionEngine,
        start,
        Duration(minutes: workMinutes.round()),
      ),
    );
  }

  // ── Genetic algorithm ─────────────────────────────────────────────────────

  /// Genetic algorithm on the job sequence, run by the shared engine. Each
  /// sequence is decoded with [_runSequence] itself (setups, shifts, rests,
  /// maintenance), so the GA evaluates exactly what gets scheduled. Fitness:
  /// the objective chosen in [settings] (makespan by default). It used to be
  /// a separate simplified simulation that minimised Σ Cj only.
  void scheduleGeneticAlgorithm({GeneticParams settings = const GeneticParams()}) {
    final jobs = List<SingleMachineInput>.of(input);
    if (jobs.isEmpty) return;

    void decode(List<int> permutation) {
      input = [for (final i in permutation) jobs[i]];
      _runSequence();
    }

    double fitness(List<int> permutation) {
      try {
        decode(permutation);
      } on SchedulingHorizonException {
        return double.infinity;
      }
      final done = completionByJob<SingleMachineOutput>(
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

    // Seeds: the order received, EDD and SPT.
    final identity = List<int>.generate(jobs.length, (i) => i);
    int byId(int a, int b) => jobs[a].jobId.compareTo(jobs[b].jobId);
    final edd = List<int>.of(identity)
      ..sort((a, b) {
        final c = jobs[a].dueDate.compareTo(jobs[b].dueDate);
        return c != 0 ? c : byId(a, b);
      });
    final spt = List<int>.of(identity)
      ..sort((a, b) {
        final c = jobs[a].machineDuration.compareTo(jobs[b].machineDuration);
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

  /// The sequence the user chose; jobs left out of [userSequence] follow in
  /// arrival order.
  void scheduleUserSequence() {
    input = orderByUserSequence(
        input, userSequence, (j) => j.jobId, (j) => j.availableDate);
    _runSequence();
  }

  /// Búsqueda tabú sobre la secuencia de la máquina (ramas insert y swap).
  void tabuSearchRule({required TabuParams params}) {
    final TabuObjective objective = params.objective;
    final List<SingleMachineInput> receivedJobs =
        List<SingleMachineInput>.of(input);
    final int n = receivedJobs.length;
    if (n == 0) return;

    final Random random = Random(params.seed);

    // [setupWatch] mide las semillas y [watch] SOLO la búsqueda; el
    // presupuesto de tiempo corre sobre [watch].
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

    final Map<int, SingleMachineInput> jobById = {
      for (final job in receivedJobs) job.jobId: job,
    };

    /// Programa [sequence] desde el estado inicial (_runSequence lo
    /// reinicia) y devuelve su costo. Lanza SchedulingHorizonException si
    /// no cabe en el calendario.
    _SingleMachineTabuCost decode(List<SingleMachineInput> sequence) {
      input = List<SingleMachineInput>.of(sequence);
      _runSequence();
      return _tabuCost(objective, jobById);
    }

    // Tardanza promedio se busca como Σ Tj y solo se divide entre n al
    // mostrarla.
    int reported(_SingleMachineTabuCost cost) =>
        objective == TabuObjective.averageTardiness
            ? (cost.value / n).round()
            : cost.value;

    bool isFullSequence(List<SingleMachineInput> sequence) =>
        sequence.length == n &&
        sequence.map((j) => j.jobId).toSet().length == n;

    // ── Semillas: cada regla corre sobre el orden recibido ─────────────────
    // Su secuencia (input después de la regla) entra como semilla.
    final Map<String, void Function()> rules = {
      'SPT': sptRule,
      'LPT': lptRule,
      'EDD': eddRule,
      'FIFO': fifoRule,
      'WSPT': wsptRule,
      'MS': scheduleMinimumSlack,
      'CR': scheduleCriticalRatio,
      'ATCS': scheduleATCS,
    };

    final Map<String, List<SingleMachineInput>> seeds = {
      'RECIBIDO': List<SingleMachineInput>.of(receivedJobs),
    };

    for (final rule in rules.entries) {
      input = List<SingleMachineInput>.of(receivedJobs);
      try {
        rule.value();
      } on SchedulingHorizonException {
        print('[TABU SM] regla ${rule.key} no cabe en el calendario, se descarta');
        continue;
      }
      if (!isFullSequence(input) || output.length != n) continue;
      seeds[rule.key] = List<SingleMachineInput>.of(input);
    }

    // ── Decodificar cada semilla con _runSequence · gana la mejor ──────────
    _SingleMachineTabuSolution? seedBest;
    String? seedBestName;
    for (final seed in seeds.entries) {
      try {
        final _SingleMachineTabuCost cost = decode(seed.value);
        print('[TABU SM semilla] ${seed.key} · '
            '${objective.label}=${reported(cost)} ${objective.unit} '
            '(flujo ${cost.flow} min)');
        if (seedBest == null || cost < seedBest.cost) {
          seedBest = _SingleMachineTabuSolution(seed.value, cost);
          seedBestName = seed.key;
        }
      } on SchedulingHorizonException {
        print('[TABU SM semilla] ${seed.key} · no cabe en el calendario, se descarta');
      }
    }

    // Ninguna semilla cabe: se programa el orden recibido y se deja que la
    // excepción suba, igual que con cualquier otra regla.
    final _SingleMachineTabuSolution? seedWinner = seedBest;
    if (seedWinner == null) {
      input = List<SingleMachineInput>.of(receivedJobs);
      _runSequence();
      return;
    }

    // ── Punto de partida: mejor semilla o secuencia aleatoria ──────────────
    // Con randomStart se usa Random(seed + 1), aparte del de la búsqueda,
    // para que la secuencia sea reproducible.
    _SingleMachineTabuSolution best = seedWinner;
    if (params.randomStart) {
      final List<SingleMachineInput> randomSequence =
          List<SingleMachineInput>.of(receivedJobs)
            ..shuffle(Random(params.seed + 1));
      try {
        best = _SingleMachineTabuSolution(
            randomSequence, decode(randomSequence));
        seedBestName = 'ALEATORIA';
        print('[TABU SM] arranque aleatorio · '
            '${objective.label}=${reported(best.cost)} ${objective.unit}');
      } on SchedulingHorizonException {
        print('[TABU SM] la secuencia aleatoria no cabe en el calendario; '
            'arranca desde la mejor semilla');
      }
    }

    _SingleMachineTabuSolution current = best;
    final _SingleMachineTabuCost initialCost = best.cost;

    final Map<String, int> tabuList = {};
    final Map<String, int> moveFrequency = {}; // memoria de largo plazo
    int noImprove = 0;
    int iter = 0;
    bool intensifying = false;
    bool timeUp() => watch.elapsedMilliseconds >= timeBudgetMs;

    /// Evalúa un vecino y le aplica el filtro tabú con aspiración. Devuelve
    /// el mejor admisible entre [bestSoFar] y este.
    _SingleMachineTabuMove? admit(
      List<SingleMachineInput> trial,
      String attribute,
      String tabuOnApply,
      _SingleMachineTabuMove? bestSoFar,
    ) {
      final _SingleMachineTabuCost cost;
      try {
        cost = decode(trial);
      } on SchedulingHorizonException {
        return bestSoFar; // no cabe en el calendario: vecino no factible
      }
      final bool isTabu = (tabuList[attribute] ?? -1) > iter;
      final bool aspiration = cost < best.cost;
      if (isTabu && !aspiration) return bestSoFar;
      if (bestSoFar != null && !(cost < bestSoFar.cost)) return bestSoFar;
      return _SingleMachineTabuMove(
        sequence: trial,
        cost: cost,
        attribute: attribute,
        tabuOnApply: tabuOnApply,
      );
    }

    /// Rama insert: k trabajos (sorteados con peso = su aporte al objetivo
    /// + 1) prueban todas las demás posiciones.
    _SingleMachineTabuMove? bestInsertMove() {
      final List<SingleMachineInput> seq = current.sequence;
      _SingleMachineTabuMove? bestMove;
      // Sorteo ponderado: con tardanza, los trabajos tarde entran más
      // seguido que los que ya van a tiempo.
      final List<int> positions = _tabuSampleWeighted(
          [for (final job in seq) current.cost.contributionByJob[job.jobId] ?? 0],
          jobSamples,
          random);
      final Set<int> sampled = positions.toSet();

      for (final int a in positions) {
        final SingleMachineInput originalNeighbour =
            a > 0 ? seq[a - 1] : seq[1];
        for (int b = 0; b < n; b++) {
          if (b == a) continue;
          // Mover a → a−1 es lo mismo que mover a−1 → a.
          if (b == a - 1 && sampled.contains(a - 1)) continue;
          if (timeUp()) return bestMove;

          final List<SingleMachineInput> trial =
              List<SingleMachineInput>.of(seq);
          final SingleMachineInput moved = trial.removeAt(a);
          trial.insert(b, moved);
          final SingleMachineInput neighbour = b > 0 ? trial[b - 1] : trial[1];

          bestMove = admit(trial, _tabuPair(moved, neighbour),
              _tabuPair(moved, originalNeighbour), bestMove);
        }
      }
      return bestMove;
    }

    /// Rama swap: m pares (a, b) cercanos en la secuencia
    /// (ventana max(5, 0,3·n)).
    _SingleMachineTabuMove? bestSwapMove() {
      final List<SingleMachineInput> seq = current.sequence;
      _SingleMachineTabuMove? bestMove;
      final int window = max(5, (n * 0.3).round());
      final List<int> pairs = [
        for (int a = 0; a < n; a++)
          for (int b = a + 1; b <= min(a + window, n - 1); b++) a * n + b,
      ];

      for (final int pair in _tabuSample(pairs, swapSamples, random)) {
        final int a = pair ~/ n;
        final int b = pair % n;
        if (timeUp()) return bestMove;

        final List<SingleMachineInput> trial = List<SingleMachineInput>.of(seq);
        trial[a] = seq[b];
        trial[b] = seq[a];
        final String attribute = _tabuPair(seq[a], seq[b]);
        bestMove = admit(trial, attribute, attribute, bestMove);
      }
      return bestMove;
    }

    // Termina la preparación: desde aquí corre el presupuesto de tiempo.
    setupWatch.stop();
    watch.start();

    // Con menos de 2 trabajos no hay secuencia que cambiar.
    while (n >= 2 && iter < maxIterations && !timeUp()) {
      final _SingleMachineTabuMove? insertMove = bestInsertMove();
      final _SingleMachineTabuMove? swapMove = bestSwapMove();

      // Mejor vecino admisible: insert vs swap; empate = insert.
      _SingleMachineTabuMove? chosen;
      if (insertMove != null && swapMove != null) {
        chosen = swapMove.cost < insertMove.cost ? swapMove : insertMove;
      } else {
        chosen = insertMove ?? swapMove;
      }

      if (chosen == null) {
        noImprove++;
      } else {
        current = _SingleMachineTabuSolution(chosen.sequence, chosen.cost);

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

        final List<SingleMachineInput> perturbed =
            List<SingleMachineInput>.of(best.sequence);
        for (int p = 0; p < max(2, n ~/ 6); p++) {
          final SingleMachineInput job = perturbed.removeAt(random.nextInt(n));
          perturbed.insert(random.nextInt(n), job);
        }
        try {
          current = _SingleMachineTabuSolution(perturbed, decode(perturbed));
        } on SchedulingHorizonException {
          current = best; // la perturbación no cabe: se sigue desde best
        }
        noImprove = 0;
        intensifying = false;
      }

      iter++;
    }
    watch.stop(); // solo cuenta la búsqueda, sin el commit final

    final _SingleMachineTabuCost finalCost = decode(best.sequence);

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
    print('[TABU SM] n=$n · semilla ganadora=$seedBestName · '
        'iteraciones=$iter/$maxIterations · '
        'semillas ${setupWatch.elapsedMilliseconds} ms · '
        'busqueda ${watch.elapsedMilliseconds} ms');
    print('[TABU SM] ${objective.label}: ${reported(initialCost)} → '
        '${reported(finalCost)} ${objective.unit} ($mejora% de mejora)');
  }

  /// Costo del horario que está en [output] para [objective]. Ociosidad =
  /// Cmax − ocupación (procesamiento + alistamiento): una sola máquina.
  _SingleMachineTabuCost _tabuCost(
    TabuObjective objective,
    Map<int, SingleMachineInput> jobById,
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
      final SingleMachineInput? job = jobById[out.jobId];
      final DateTime release = job?.availableDate ?? startDate;
      flow += out.endDate.difference(release); // Cj − rj
      final int flowMinutesJob = out.endDate.difference(release).inMinutes;
      if (out.endDate.isAfter(out.dueDate)) {
        final Duration late = out.endDate.difference(out.dueDate);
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
        final Duration early = out.dueDate.difference(out.endDate);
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
      final int lateness = out.endDate.difference(out.dueDate).inMinutes;
      latenessByJob[out.jobId] = lateness;
      if (maxLatenessMinutes == null || lateness > maxLatenessMinutes) {
        maxLatenessMinutes = lateness;
      }
      if (out.endDate.isAfter(lastEnd)) lastEnd = out.endDate;

      for (final s in out.segments) {
        busy += s.duration;
      }
      for (final s in out.setupSegments) {
        busy += s.duration;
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
      TabuObjective.idle => cmaxMinutes - busy.inMinutes,
    };

    // Lmax: pesa Lj − min Lj, así los trabajos más cerca de fijar el máximo se
    // mueven más, aunque todos terminen a tiempo.
    if (objective == TabuObjective.maxLateness && latenessByJob.isNotEmpty) {
      final int minLateness = latenessByJob.values.reduce(min);
      latenessByJob.forEach((jobId, lateness) {
        contribution[jobId] = lateness - minLateness;
      });
    }
    return _SingleMachineTabuCost(value, flowMinutes, contribution);
  }

  /// Atributo tabú par:(Ja, Jb), sin orden, por jobId.
  String _tabuPair(SingleMachineInput a, SingleMachineInput b) {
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
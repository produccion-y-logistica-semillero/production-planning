// lib/shared/tutorial/tutorial_controller.dart
//
// Interactive, game-style tutorial: the app darkens the screen, lights up
// the exact button or field to use, says what to do and waits until the
// user really does it. Widgets mark themselves with TutorialTarget (an id);
// a tour is a list of TutorialStep naming those ids. TutorialLayer (above
// every route and dialog) draws the spotlight and the instructions.
import 'package:flutter/material.dart';

/// What completes a step.
enum TutorialAdvance {
  /// The user taps the lit target.
  tap,

  /// The user types in the lit field and presses "Listo"; with
  /// [TutorialStep.expectText] the text must match it.
  text,

  /// The step ends by itself when [TutorialStep.waitFor] appears on screen
  /// (e.g. the station just created shows up in the list).
  visible,

  /// The step ends when the app reports [TutorialStep.event] (e.g. the
  /// program was saved).
  event,

  /// Explanation only: the user presses "Entendido".
  button,

  /// Practice exercise: the user does it on their own and presses "Revisar".
  /// [TutorialStep.exercise] reads what they built and lists what is wrong;
  /// the step advances only when nothing is.
  exercise,
}

/// The practice exercise that closes a short tutorial. The statement is the
/// step's text; [verify] inspects the real data of the tutorial workspace and
/// returns what is wrong (empty when the exercise is right).
class TutorialExercise {
  final Future<List<String>> Function() verify;
  const TutorialExercise(this.verify);
}

class TutorialStep {
  final String chapter;
  final String title;
  final String text;

  /// Target to light up; null shows the message without a spotlight.
  final String? target;
  final TutorialAdvance advance;

  /// For [TutorialAdvance.text]: what to type (case and spaces ignored).
  final String? expectText;

  /// For [TutorialAdvance.visible]: target whose appearance ends the step.
  final String? waitFor;

  /// For [TutorialAdvance.event].
  final String? event;

  /// false lets the user touch the whole screen (date and time pickers,
  /// drop-down menus) and does not darken it.
  final bool blockOutside;

  /// For [TutorialAdvance.exercise]: how the result is checked.
  final TutorialExercise? exercise;

  const TutorialStep({
    required this.chapter,
    required this.title,
    required this.text,
    this.target,
    this.advance = TutorialAdvance.tap,
    this.expectText,
    this.waitFor,
    this.event,
    this.blockOutside = true,
    this.exercise,
  });
}

class TutorialTour {
  final String id;
  final String title;
  final List<TutorialStep> steps;

  /// Family the example belongs to (e.g. "Una máquina por estación"). The
  /// manual groups the tours by it: each tour is an EXAMPLE of its family, not
  /// "the" tutorial of one environment.
  final String category;

  /// Environments this example also teaches (the app detects the environment
  /// from the program, so the same screens apply to all of them).
  final List<String> environments;

  /// Short description shown on the manual card.
  final String blurb;
  final IconData icon;

  /// Module of the learning path this tutorial belongs to (see
  /// [TutorialModule]) and its number inside the path, e.g. "1.2".
  final String moduleId;
  final String number;

  /// Ids of the tutorials whose content this one assumes already learned.
  final List<String> requires;

  /// Leaves in the (empty) tutorial workspace what the earlier tutorials
  /// would have built, so this one can skip those steps.
  final Future<void> Function()? setup;

  const TutorialTour({
    required this.id,
    required this.title,
    required this.steps,
    this.category = '',
    this.environments = const [],
    this.blurb = '',
    this.icon = Icons.school_outlined,
    this.moduleId = '',
    this.number = '',
    this.requires = const [],
    this.setup,
  });

  /// The practice exercise of the tutorial, if its last step is one.
  TutorialExercise? get exercise =>
      steps.isEmpty ? null : steps.last.exercise;

  /// Chapter names in order, without repeats.
  List<String> get chapters {
    final out = <String>[];
    for (final s in steps) {
      if (out.isEmpty || out.last != s.chapter) out.add(s.chapter);
    }
    return out;
  }
}

/// A module of the learning path: a group of short tutorials on one topic.
/// A [placeholder] module is shown dashed: its content depends on what the
/// tool offers and may still be defined.
class TutorialModule {
  final String id;
  final int number;
  final String title;
  final List<String> tourIds;
  final bool placeholder;

  const TutorialModule({
    required this.id,
    required this.number,
    required this.title,
    required this.tourIds,
    this.placeholder = false,
  });
}

/// A registered target: the element and, for text fields, its controller.
class TutorialAnchor {
  final GlobalKey key;
  final TextEditingController? text;
  final EdgeInsets inflate;
  TutorialAnchor(this.key, this.text, this.inflate);
}

class TutorialController extends ChangeNotifier {
  TutorialController._();
  static final TutorialController instance = TutorialController._();

  TutorialTour? _tour;
  int _index = 0;

  /// Called when the tour ends (finished or abandoned), e.g. to leave the
  /// tutorial workspace.
  Future<void> Function(bool finished)? onEnd;

  TutorialTour? get tour => _tour;
  int get index => _index;
  bool get active => _tour != null;
  TutorialStep? get step => _tour?.steps[_index];

  final Map<String, List<TutorialAnchor>> _anchors = {};

  void register(String id, TutorialAnchor anchor) {
    final list = _anchors.putIfAbsent(id, () => []);
    list.remove(anchor);
    list.add(anchor);
  }

  void unregister(String id, TutorialAnchor anchor) {
    _anchors[id]?.remove(anchor);
  }

  /// The visible element registered as [id] (the most recent one that is
  /// on stage), or null.
  TutorialAnchor? anchor(String id) {
    final list = _anchors[id];
    if (list == null) return null;
    for (final a in list.reversed) {
      final ctx = a.key.currentContext;
      if (ctx == null || !ctx.mounted) continue;
      if (!TickerMode.of(ctx)) continue; // covered route
      final box = ctx.findRenderObject();
      if (box is RenderBox && box.attached && box.hasSize) return a;
    }
    return null;
  }

  /// Events the app reported while the current step has been on screen (an
  /// exercise can then check that the user did something that leaves no data
  /// behind, like configuring an algorithm).
  final Set<String> _stepEvents = {};

  /// True if the app reported [event] during the current step.
  bool sawEvent(String event) => _stepEvents.contains(event);

  void start(TutorialTour tour) {
    _tour = tour;
    _index = 0;
    _stepEvents.clear();
    notifyListeners();
  }

  void next() {
    final t = _tour;
    if (t == null) return;
    if (_index >= t.steps.length - 1) {
      _finish(true);
      return;
    }
    _index++;
    _stepEvents.clear();
    notifyListeners();
  }

  void back() {
    if (_tour == null || _index == 0) return;
    _index--;
    _stepEvents.clear();
    notifyListeners();
  }

  void exit() => _finish(false);

  void _finish(bool finished) {
    if (_tour == null) return;
    _tour = null;
    _index = 0;
    notifyListeners();
    onEnd?.call(finished);
  }

  /// Something happened in the app ("orderSaved", "timePicked", ...).
  void emit(String event) {
    if (_tour != null) _stepEvents.add(event);
    final s = step;
    if (s != null && s.advance == TutorialAdvance.event && s.event == event) {
      next();
    }
  }
}

/// Shorthand for app code: `tutorial.emit('orderSaved')`.
final TutorialController tutorial = TutorialController.instance;

/// Marks [child] as the tutorial target [id]. Costs nothing while no tour
/// runs. [text] lets a step check what the user typed; [inflate] grows the
/// lit area (e.g. to cover a whole menu row, not only its icon).
class TutorialTarget extends StatefulWidget {
  final String id;
  final TextEditingController? text;
  final EdgeInsets inflate;
  final Widget child;

  const TutorialTarget({
    super.key,
    required this.id,
    this.text,
    this.inflate = EdgeInsets.zero,
    required this.child,
  });

  @override
  State<TutorialTarget> createState() => _TutorialTargetState();
}

class _TutorialTargetState extends State<TutorialTarget> {
  final GlobalKey _key = GlobalKey();
  late TutorialAnchor _anchor;

  @override
  void initState() {
    super.initState();
    _anchor = TutorialAnchor(_key, widget.text, widget.inflate);
    tutorial.register(widget.id, _anchor);
  }

  @override
  void didUpdateWidget(TutorialTarget old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id ||
        old.text != widget.text ||
        old.inflate != widget.inflate) {
      tutorial.unregister(old.id, _anchor);
      _anchor = TutorialAnchor(_key, widget.text, widget.inflate);
      tutorial.register(widget.id, _anchor);
    }
  }

  @override
  void dispose() {
    tutorial.unregister(widget.id, _anchor);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      KeyedSubtree(key: _key, child: widget.child);
}

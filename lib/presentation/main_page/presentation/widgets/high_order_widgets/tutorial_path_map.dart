// lib/presentation/main_page/presentation/widgets/high_order_widgets/tutorial_path_map.dart
//
// The map shown before the first tutorial: the three phases of the tool
// (configure machines and jobs, run the models, read the results) and the
// learning path of short tutorials that goes from one machine to the work
// systems. Each tutorial of the path starts from here.
import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';
import 'package:production_planning/shared/tutorial/tutorial_controller.dart';
import 'package:production_planning/shared/tutorial/tutorial_path.dart';
import 'package:production_planning/shared/tutorial/tutorial_progress.dart';
import 'package:production_planning/shared/tutorial/tutorial_workspace.dart';

/// Phases of the tool, with the screen where each one happens.
const List<({IconData icon, String title, String text})> kPhases = [
  (
    icon: Icons.settings_applications_outlined,
    title: '1 · Configurar',
    text: 'Creas las estaciones y sus máquinas, dibujas las rutas y armas el '
        'programa de trabajos con sus tiempos.',
  ),
  (
    icon: Icons.play_circle_outline,
    title: '2 · Ejecutar los modelos',
    text: 'Eliges con qué reglas y algoritmos se ordena el programa y los '
        'calculas.',
  ),
  (
    icon: Icons.insights_outlined,
    title: '3 · Leer los resultados',
    text: 'Comparas los algoritmos en la tabla de métricas, el Gantt y el '
        'dashboard, y escoges el plan.',
  ),
];

/// The three phases of the tool as a short flow, and the final goal.
class TutorialPhasesIntro extends StatelessWidget {
  const TutorialPhasesIntro({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Cómo está organizada la herramienta',
            style: theme.textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text(
          'Todo el trabajo sigue tres fases, cada una alimenta a la siguiente. '
          'Cada tutorial corto se ubica en una de ellas.',
          style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (var i = 0; i < kPhases.length; i++) ...[
              SizedBox(
                width: 260,
                child: Card(
                  elevation: 0,
                  color: theme.colorScheme.surfaceContainerLow,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(kPhases[i].icon,
                            color: theme.colorScheme.primary, size: 28),
                        const SizedBox(height: 6),
                        Text(kPhases[i].title,
                            style: theme.textTheme.titleSmall
                                ?.copyWith(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 4),
                        Text(kPhases[i].text),
                      ],
                    ),
                  ),
                ),
              ),
              if (i < kPhases.length - 1)
                Icon(Icons.arrow_forward,
                    color: theme.colorScheme.onSurfaceVariant),
            ],
          ],
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.flag_outlined,
                size: 18, color: theme.colorScheme.tertiary),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'Objetivo final: obtener un plan de producción —qué trabajo '
                'va en qué máquina y cuándo— y saber cuál algoritmo lo '
                'logra mejor.',
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Consecutive modules whose content the developers define are drawn as one
/// dashed card ("Módulos 3 a 5").
class _Group {
  final List<TutorialModule> modules;
  const _Group(this.modules);
  bool get placeholder => modules.first.placeholder;
  bool get highlighted => modules.first.number == kModules.last.number;
  String get label => modules.length == 1
      ? 'Módulo ${modules.first.number}'
      : 'Módulos ${modules.first.number} a ${modules.last.number}';
  String get title =>
      modules.length == 1 ? modules.first.title : 'Temas intermedios';
}

List<_Group> _groups() {
  final out = <_Group>[];
  var run = <TutorialModule>[];
  void flush() {
    if (run.isNotEmpty) out.add(_Group(run));
    run = <TutorialModule>[];
  }

  for (final m in kModules) {
    if (m.placeholder) {
      run.add(m);
    } else {
      flush();
      out.add(_Group([m]));
    }
  }
  flush();
  return out;
}

/// The learning path: modules in order, each with its short tutorials.
class TutorialPathMap extends StatefulWidget {
  /// Index in [kTours] of the tutorial to highlight, if any.
  final int? highlightedTour;
  const TutorialPathMap({super.key, this.highlightedTour});

  @override
  State<TutorialPathMap> createState() => _TutorialPathMapState();
}

class _TutorialPathMapState extends State<TutorialPathMap> {
  @override
  void initState() {
    super.initState();
    loadTutorialProgress();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final groups = _groups();
    final highlightedId = widget.highlightedTour != null &&
            widget.highlightedTour! >= 0 &&
            widget.highlightedTour! < kTours.length
        ? kTours[widget.highlightedTour!].id
        : null;

    return ValueListenableBuilder<Set<String>>(
      valueListenable: completedTutorials,
      builder: (context, done, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Ruta de tutoriales',
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(
            'Cada tutorial enseña un solo tema, de una máquina a los sistemas '
            'de trabajo. Recórrelos en orden; los de borde punteado son temas '
            'intermedios.',
            style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.start,
            children: [
              for (var i = 0; i < groups.length; i++) ...[
                _ModuleCard(
                    group: groups[i], done: done, highlightedId: highlightedId),
                if (i < groups.length - 1)
                  Padding(
                    padding: const EdgeInsets.only(top: 60),
                    child: Icon(Icons.arrow_forward,
                        color: theme.colorScheme.onSurfaceVariant),
                  ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: .5),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Column(
              children: [
                Text(
                  'Cada tutorial: un ejemplo resuelto y un ejercicio que la '
                  'herramienta revisa',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: 2),
                Text(
                  'Se omiten los pasos que ya aprendiste en los tutoriales '
                  'anteriores',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ModuleCard extends StatelessWidget {
  final _Group group;
  final Set<String> done;
  final String? highlightedId;

  const _ModuleCard({
    required this.group,
    required this.done,
    required this.highlightedId,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tours = <TutorialTour>[
      for (final m in group.modules)
        for (final id in m.tourIds) kTours.firstWhere((t) => t.id == id),
    ];

    final content = Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(group.label,
              style: theme.textTheme.labelMedium
                  ?.copyWith(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 2),
          Text(group.title,
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w700)),
          const Divider(height: 20),
          for (final t in tours)
            _TourRow(
              tour: t,
              completed: done.contains(t.id),
              highlighted: t.id == highlightedId,
            ),
          if (group.placeholder) ...[
            const SizedBox(height: 6),
            Text('Ejemplos por definir según la herramienta',
                style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontStyle: FontStyle.italic)),
          ],
        ],
      ),
    );

    return SizedBox(
      width: 250,
      child: group.placeholder
          ? CustomPaint(
              foregroundPainter: _DashedBorderPainter(scheme.outline),
              child: content,
            )
          : DecoratedBox(
              decoration: BoxDecoration(
                color: group.highlighted
                    ? scheme.primaryContainer.withValues(alpha: .5)
                    : scheme.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: group.highlighted
                      ? scheme.primary
                      : scheme.outlineVariant,
                  width: group.highlighted ? 2 : 1,
                ),
              ),
              child: content,
            ),
    );
  }
}

class _TourRow extends StatelessWidget {
  final TutorialTour tour;
  final bool completed;
  final bool highlighted;

  const _TourRow({
    required this.tour,
    required this.completed,
    required this.highlighted,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Tooltip(
      message: tour.blurb,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => startGuidedTour(tour),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: highlighted
                ? scheme.secondaryContainer.withValues(alpha: .6)
                : null,
          ),
          child: Row(
            children: [
              Icon(
                completed ? Icons.check_circle : Icons.play_circle_outline,
                size: 18,
                color: completed ? Colors.green.shade700 : scheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  tour.number.isEmpty
                      ? tour.title
                      : '${tour.number} ${tour.title}',
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A dashed rounded rectangle, for the modules whose content is still open.
class _DashedBorderPainter extends CustomPainter {
  final Color color;
  const _DashedBorderPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(
          Offset.zero & size, const Radius.circular(16)));
    const dash = 7.0;
    const gap = 5.0;
    for (final PathMetric metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        canvas.drawPath(
            metric.extractPath(
                distance, math.min(distance + dash, metric.length)),
            paint);
        distance += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter old) => old.color != color;
}

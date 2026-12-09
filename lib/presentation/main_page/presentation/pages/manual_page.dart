import 'package:flutter/material.dart';
import 'package:production_planning/presentation/main_page/presentation/widgets/high_order_widgets/tutorial_path_map.dart';

/// In-app user manual. Before the first tutorial it shows how the tool is
/// organized (its three phases) and the learning path: short, game-style
/// tutorials, each teaching one topic with a worked example and an exercise
/// the tool checks. The app lights up the exact button or field to use, says
/// what to do and waits until the user does it, in a "Tutorial" workspace
/// that never touches the user's own data.
class ManualPage extends StatelessWidget {
  /// Index of the tutorial to highlight on the map (0: the first one).
  final int initialCase;

  const ManualPage({super.key, this.initialCase = 0});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text('Manual de usuario',
              style: theme.textTheme.headlineSmall
                  ?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(
            'Tutoriales cortos y guiados: la plataforma te dice qué tocar en '
            'cada momento y avanza cuando lo haces. Se trabaja en un espacio '
            'de prueba ("Tutorial"), vacío al empezar; tus datos reales no se '
            'tocan y vuelven al terminar o al salir.',
            style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 20),
          const TutorialPhasesIntro(),
          const SizedBox(height: 24),
          TutorialPathMap(highlightedTour: initialCase),
          const SizedBox(height: 12),
          Row(
            children: [
              Icon(Icons.lightbulb_outline,
                  size: 18, color: theme.colorScheme.tertiary),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                    'En cualquier paso puedes usar "Atrás", "Saltar" o '
                    '"Salir". La plataforma detecta sola el ambiente (máquina '
                    'única, paralelas, Flow Shop, Job Shop, Open Shop, '
                    'Recurrente y sus variantes flexibles) a partir de tus '
                    'rutas y de cuántas máquinas tiene cada estación.'),
              ),
            ],
          ),
          const SizedBox(height: 24),
          Text('Trabajar el mismo workspace en otro equipo',
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Card(
            elevation: 0,
            color: theme.colorScheme.surfaceContainerLow,
            child: const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Abre "Configuración" › "Workspace". En el equipo donde '
                'trabajaste pulsa "Exportar…" y guarda el archivo .ppws; '
                'envíalo como quieras (correo, USB, nube). En el otro equipo '
                'pulsa "Importar desde archivo…" y elígelo, aunque esté en '
                'Descargas: la aplicación guarda una copia propia (el archivo '
                'oficial, cuya ubicación te muestra) y sigues trabajando allí '
                'con los mismos datos, horario y formato de tiempos. Para '
                'volver, exporta en ese equipo e importa en el primero '
                'eligiendo "Reemplazar".',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// lib/shared/tutorial/tutorial_path.dart
//
// The learning path: short tutorials grouped in modules, from one machine to
// the work systems. Each tutorial teaches ONE thing in a few steps (a worked
// example), closes with an exercise the tool checks, and starts from a
// workspace that already holds what the earlier tutorials built, so nothing
// is repeated.
import 'package:flutter/material.dart' show Icons;
import 'package:production_planning/shared/tutorial/tutorial_controller.dart';
import 'package:production_planning/shared/tutorial/tutorial_exercises.dart';
import 'package:production_planning/shared/tutorial/tutorial_helpers.dart';
import 'package:production_planning/shared/tutorial/tutorial_seeds.dart';

// ═════════════════════════════════════════════════════════════════════════
// Module 1 · Programar una máquina
// ═════════════════════════════════════════════════════════════════════════

const _m1 = 'Módulo 1 · Programar una máquina';

const _oneStation = [
  SeedStation('Mezcla', ['Mezcladora'], description: 'Amasado'),
  SeedStation('Horno', ['Horno A'], description: 'Horneado'),
  SeedStation('Empaque', ['Empacadora'], description: 'Empacado'),
];

final TutorialTour tourSingleMachine = TutorialTour(
  id: 'm1_una_maquina',
  moduleId: 'm1',
  number: '1.1',
  title: 'Una máquina sola',
  category: _m1,
  icon: Icons.precision_manufacturing,
  environments: const ['Máquina única'],
  blurb: 'Una estación con una máquina y un programa de trabajos: de la '
      'máquina al diagrama de Gantt.',
  steps: [
    infoStep(
        'Preparar la máquina',
        'Una máquina, varios trabajos',
        'Programar es decidir en qué orden hace sus trabajos una máquina. En '
            'este tutorial creas la máquina, una ruta de una sola estación y '
            'un programa con dos trabajos, y lees el resultado. Trabajas en '
            'un espacio de prueba ("Tutorial"): tus datos reales no se '
            'tocan.'),
    ...stationSteps('Preparar la máquina', 'Corte', description: 'Corte de piezas'),
    ...machineSteps('Preparar la máquina', 'Corte', 'Cortadora'),
    ...routeSteps('Ruta de una estación', 'Corte simple', ['Corte']),
    ...programSteps('Programa de trabajos', 'Corte simple', const [
      JobSpec('Pedido A', '2', [('Corte', '30')]),
      JobSpec('Pedido B', '1', [('Corte', '20')]),
    ]),
    ...algorithmSteps('Calcular y leer', const [
      ('SPT', 'Primero el más corto (min pj).'),
    ]),
    ...resultsSteps('Calcular y leer', 'SPT'),
    exerciseStep(
        'Ejercicio',
        'Ahora hazlo tú',
        'Crea un programa nuevo con 3 trabajos en la ruta "Corte simple" '
            '(los tiempos los eliges tú).',
        exSingleMachineProgram),
  ],
);

final TutorialTour tourWithPrecedences = TutorialTour(
  id: 'm1_con_precedencias',
  moduleId: 'm1',
  number: '1.2',
  title: 'Con precedencias',
  category: _m1,
  icon: Icons.trending_flat,
  requires: const ['m1_una_maquina'],
  environments: const ['Flow Shop', 'Job Shop'],
  blurb: 'Una ruta en la que cada operación espera a la anterior, dibujada '
      'con flechas (precedencias).',
  setup: () => seedWorkspace(stations: _oneStation),
  steps: [
    infoStep(
        'Precedencias',
        'Qué es una precedencia',
        'Una precedencia dice que una operación no puede empezar hasta que '
            'termine otra, por ejemplo hornear antes de empacar. Ya tienes '
            'las estaciones Mezcla, Horno y Empaque con su máquina; solo '
            'falta dibujar el orden en una ruta.'),
    ...routeSteps('Precedencias', 'Pan', const ['Mezcla', 'Horno', 'Empaque']),
    infoStep(
        'Precedencias',
        'Cada flecha es una regla',
        'Los trabajos que usen esta ruta pasan por Mezcla, luego Horno y '
            'luego Empaque, siempre en ese orden. Puedes abrir la ruta '
            'guardada para verla o duplicarla.'),
    exerciseStep(
        'Ejercicio',
        'Ahora hazlo tú',
        'Crea una ruta nueva con las tres estaciones en este orden: Mezcla, '
            'Empaque, Horno, cada una conectada con la siguiente.',
        exChainedRoute),
  ],
);

final TutorialTour tourWithoutPrecedences = TutorialTour(
  id: 'm1_sin_precedencias',
  moduleId: 'm1',
  number: '1.3',
  title: 'Sin precedencias',
  category: _m1,
  icon: Icons.shuffle,
  requires: const ['m1_con_precedencias'],
  environments: const ['Open Shop'],
  blurb: 'Una ruta sin flechas: el orden de las operaciones es libre y lo '
      'decide el algoritmo.',
  setup: () => seedWorkspace(stations: _oneStation),
  steps: [
    infoStep(
        'Sin precedencias',
        'Orden libre',
        'Cuando las operaciones no tienen un orden obligatorio, no se '
            'dibujan flechas: el algoritmo decide en qué orden hacerlas. '
            'Tienes las mismas tres estaciones del tutorial anterior.'),
    ...routeSteps('Sin precedencias', 'Pan libre',
        const ['Mezcla', 'Horno', 'Empaque'],
        connect: false),
    exerciseStep(
        'Ejercicio',
        'Ahora hazlo tú',
        'Crea otra ruta con Horno y Empaque, sin ninguna flecha entre ellas.',
        exFreeRoute),
  ],
);

// ═════════════════════════════════════════════════════════════════════════
// Module 2 · Crear una estación
// ═════════════════════════════════════════════════════════════════════════

const _m2 = 'Módulo 2 · Crear una estación';

const _emptyStations = [
  SeedStation('Corte', [], description: 'Corte de piezas'),
  SeedStation('Pintura', [], description: 'Pintado'),
];

final TutorialTour tourCreateStation = TutorialTour(
  id: 'm2_crear_estacion',
  moduleId: 'm2',
  number: '2.1',
  title: 'Crear la estación',
  category: _m2,
  icon: Icons.add_business,
  requires: const ['m1_una_maquina'],
  blurb: 'Una estación agrupa las máquinas que hacen la misma operación.',
  steps: [
    infoStep(
        'Crear la estación',
        'Qué es una estación',
        'Una estación es un grupo de máquinas que hacen la misma operación. '
            'Antes de agregar máquinas hay que crear la estación.'),
    ...stationSteps('Crear la estación', 'Corte', description: 'Corte de piezas'),
    exerciseStep(
        'Ejercicio',
        'Ahora hazlo tú',
        'Crea otra estación llamada Pintura.',
        exStationPintura),
  ],
);

final TutorialTour tourAssignMachines = TutorialTour(
  id: 'm2_asignar_maquinas',
  moduleId: 'm2',
  number: '2.2',
  title: 'Asignar máquinas',
  category: _m2,
  icon: Icons.precision_manufacturing_outlined,
  requires: const ['m2_crear_estacion'],
  blurb: 'Cada estación necesita al menos una máquina para poder programar.',
  setup: () => seedWorkspace(stations: _emptyStations),
  steps: [
    infoStep(
        'Asignar máquinas',
        'Las estaciones ya existen',
        'Tienes las estaciones Corte y Pintura, todavía sin máquinas. Una '
            'estación sin máquinas no puede recibir trabajos.'),
    ...machineSteps('Asignar máquinas', 'Corte', 'Cortadora'),
    exerciseStep(
        'Ejercicio',
        'Ahora hazlo tú',
        'Agrega una máquina a la estación Pintura.',
        exMachineInPintura),
  ],
);

final TutorialTour tourParallelMachines = TutorialTour(
  id: 'm2_maquinas_paralelas',
  moduleId: 'm2',
  number: '2.3',
  title: 'Máquinas en paralelo',
  category: _m2,
  icon: Icons.account_tree_outlined,
  requires: const ['m2_asignar_maquinas'],
  environments: const ['Máquinas paralelas'],
  blurb: 'Varias máquinas iguales en una estación: el algoritmo reparte los '
      'trabajos entre ellas.',
  setup: () => seedWorkspace(stations: _emptyStations),
  steps: [
    infoStep(
        'Máquinas en paralelo',
        'Varias máquinas, una estación',
        'Si una estación tiene varias máquinas, el algoritmo decide en cuál '
            'procesar cada trabajo. Puedes crearlas todas de una vez '
            'indicando la cantidad.'),
    ...machineSteps('Máquinas en paralelo', 'Corte', 'Cortadora',
        quantity: '2'),
    exerciseStep(
        'Ejercicio',
        'Ahora hazlo tú',
        'Agrega 3 máquinas en paralelo a la estación Pintura.',
        exParallelPintura),
  ],
);

// ═════════════════════════════════════════════════════════════════════════
// Modules 3 to 5 · Intermediate topics (what the tool offers: jobs and
// routes, models and rules, reading the results)
// ═════════════════════════════════════════════════════════════════════════

const _m3 = 'Módulo 3 · Trabajos y rutas';
const _m4 = 'Módulo 4 · Modelos y reglas';
const _m5 = 'Módulo 5 · Lectura de resultados';

const _rulesBasic = [
  ('EDD', 'Primero la entrega más próxima (min dj).'),
  ('SPT', 'Primero el más corto (min pj).'),
  ('WSPT', 'Más prioridad por minuto (max wj/pj).'),
];

const _panRoute = SeedRoute('Pan', ['Mezcla', 'Horno', 'Empaque']);

/// A program of three jobs on the "Pan" route, ready to be scheduled.
const _panProgram = SeedProgram('Pan', [
  SeedJob('Lote 1', 2, [30, 45, 15]),
  SeedJob('Lote 2', 1, [20, 50, 10]),
  SeedJob('Lote 3', 3, [40, 30, 20]),
]);

final TutorialTour tourJobsAndRoutes = TutorialTour(
  id: 'm3_trabajos_rutas',
  moduleId: 'm3',
  number: '3',
  title: 'Trabajos y rutas',
  category: _m3,
  icon: Icons.alt_route,
  requires: const ['m1_con_precedencias'],
  environments: const ['Job Shop'],
  blurb: 'Un programa con trabajos que siguen rutas distintas: la '
      'plataforma deduce sola el tipo de sistema.',
  setup: () => seedWorkspace(
      stations: _oneStation,
      routes: const [_panRoute, SeedRoute('Empaque directo', ['Empaque'])]),
  steps: [
    infoStep(
        'Trabajos y rutas',
        'Cada trabajo, su ruta',
        'Un trabajo elige la ruta que sigue. Si todos siguen la misma, es un '
            'flow shop; si cada uno sigue la suya, es un job shop. Ya tienes '
            'las rutas "Pan" y "Empaque directo".'),
    ...programSteps(
        'Trabajos y rutas',
        'Pan',
        const [
          JobSpec('Lote 1', '2',
              [('Mezcla', '30'), ('Horno', '45'), ('Empaque', '15')]),
          JobSpec('Pedido directo', '1', [('Empaque', '10')],
              route: 'Empaque directo'),
        ]),
    infoStep(
        'Trabajos y rutas',
        'El sistema se deduce solo',
        'Aquí está tu programa. Como sus trabajos siguen rutas distintas, la '
            'plataforma detectó un JOB SHOP: tú no eliges el ambiente, lo '
            'deduce de las rutas.',
        target: 'order.card.latest'),
    exerciseStep(
        'Ejercicio',
        'Ahora hazlo tú',
        'Crea un programa nuevo con dos trabajos: uno en la ruta "Pan" y '
            'otro en "Empaque directo".',
        exTwoRoutesProgram),
  ],
);

final TutorialTour tourModelsAndRules = TutorialTour(
  id: 'm4_modelos_reglas',
  moduleId: 'm4',
  number: '4',
  title: 'Modelos y reglas',
  category: _m4,
  icon: Icons.tune,
  requires: const ['m3_trabajos_rutas'],
  blurb: 'Elegir con qué reglas y algoritmos se ordena un programa, y '
      'ajustar el genético.',
  setup: () => seedWorkspace(
      stations: _oneStation, routes: const [_panRoute], programs: const [_panProgram]),
  steps: [
    infoStep(
        'Modelos y reglas',
        'Cada regla ordena a su manera',
        'Un programa se ordena con reglas de despacho (como EDD o SPT) o con '
            'un algoritmo (como el genético). Puedes marcar varios y '
            'comparar. Ya tienes un programa de tres lotes.'),
    ...algorithmSteps('Modelos y reglas', _rulesBasic, calculate: false),
    infoStep(
        'Modelos y reglas',
        'Guía de reglas',
        'Este botón explica todas las reglas del ambiente; el ícono ? de '
            'cada regla explica solo esa.',
        target: 'picker.guide'),
    TutorialStep(
      chapter: _m4,
      title: 'Marca GENETICS',
      text: 'Algoritmo genético: evoluciona secuencias. Marca la casilla.',
      target: 'picker.rule:GENETICS',
    ),
    ...geneticSteps('Modelos y reglas', '0.2'),
    exerciseStep(
        'Ejercicio',
        'Ahora hazlo tú',
        'Abre otra vez el ajuste del genético (ícono de ajustes de '
            'GENETICS), cambia la mutación a 0.3 y pulsa "Guardar '
            'Configuracion".',
        exGeneticConfigured),
  ],
);

final TutorialTour tourReadingResults = TutorialTour(
  id: 'm5_lectura_resultados',
  moduleId: 'm5',
  number: '5',
  title: 'Lectura de resultados',
  category: _m5,
  icon: Icons.bar_chart,
  requires: const ['m4_modelos_reglas'],
  blurb: 'Comparar algoritmos en la tabla de métricas, leer el Gantt y usar '
      'el dashboard.',
  setup: () => seedWorkspace(
      stations: _oneStation, routes: const [_panRoute], programs: const [_panProgram]),
  steps: [
    infoStep(
        'Lectura de resultados',
        'Calcular y comparar',
        'Con el programa de tres lotes ya creado, calcularás dos reglas y '
            'compararás lo que cada una logra.'),
    ...algorithmSteps('Lectura de resultados', const [
      ('EDD', 'Primero la entrega más próxima (min dj).'),
      ('SPT', 'Primero el más corto (min pj).'),
    ]),
    ...resultsSteps('Lectura de resultados', 'EDD'),
    infoStep(
        'Lectura de resultados',
        'Controles del Gantt',
        'Aquí cambias de algoritmo sin volver atrás y alternas la vista '
            '"Por Máquina" o "Por Job".',
        target: 'gantt.controls',
        blockOutside: false),
    const TutorialStep(
      chapter: _m5,
      title: 'Volver',
      text: 'Pulsa la flecha ← de arriba a la izquierda para volver a las '
          'métricas.',
      advance: TutorialAdvance.visible,
      waitFor: 'metrics.tabs',
      blockOutside: false,
    ),
    const TutorialStep(
      chapter: _m5,
      title: 'Dashboard',
      text: 'Pulsa la pestaña "Dashboard".',
      target: 'metrics.tabs',
    ),
    infoStep(
        'Lectura de resultados',
        'Ranking y recomendado',
        'Marca o desmarca los indicadores que te importan: las filas se '
            'ordenan por puesto promedio y la primera es la "Recomendada".',
        target: 'dashboard.scoreChips',
        blockOutside: false),
    exerciseStep(
        'Ejercicio',
        'Ahora hazlo tú',
        'Vuelve a la tabla de métricas, abre el diagrama de Gantt de la '
            'regla SPT y déjalo en pantalla.',
        exGanttOpen),
  ],
);

// ═════════════════════════════════════════════════════════════════════════
// Module 6 · Work systems: everything learned, combined into each system
// ═════════════════════════════════════════════════════════════════════════

const _m6 = 'Módulo 6 · Sistemas de trabajo';

const _panFlow = SeedRoute('Pan', ['Mezcla', 'Horno', 'Empaque']);

final TutorialTour tourSingleMachineSystem = TutorialTour(
  id: 'm6_single_machine',
  moduleId: 'm6',
  number: '6.1',
  title: 'Single machine',
  category: _m6,
  icon: Icons.looks_one_outlined,
  requires: const ['m5_lectura_resultados'],
  environments: const ['Máquina única'],
  blurb: 'Todos los trabajos pasan por una sola máquina.',
  setup: () => seedWorkspace(
      stations: const [SeedStation('Corte', ['Cortadora'])],
      routes: const [SeedRoute('Corte simple', ['Corte'])]),
  steps: [
    infoStep(
        'Single machine',
        'Una sola máquina',
        'En un single machine todos los trabajos se procesan en la misma '
            'máquina y programar es decidir el orden. Ya tienes la estación '
            'Corte y la ruta "Corte simple".'),
    ...programSteps('Single machine', 'Corte simple', const [
      JobSpec('Pedido A', '2', [('Corte', '30')]),
      JobSpec('Pedido B', '1', [('Corte', '20')]),
    ]),
    infoStep(
        'Single machine',
        'El sistema detectado',
        'La plataforma detectó un SINGLE MACHINE: una sola estación con una '
            'sola máquina.',
        target: 'order.card.latest'),
    exerciseStep(
        'Ejercicio',
        'Ahora hazlo tú',
        'Crea un programa nuevo con 3 trabajos en la ruta "Corte simple".',
        exSingleMachineSystem),
  ],
);

final TutorialTour tourFlowShopSystem = TutorialTour(
  id: 'm6_flow_shop',
  moduleId: 'm6',
  number: '6.2',
  title: 'Flow shop',
  category: _m6,
  icon: Icons.linear_scale,
  requires: const ['m6_single_machine'],
  environments: const ['Flow Shop'],
  blurb: 'Todos los trabajos pasan por las máquinas en el mismo orden.',
  setup: () => seedWorkspace(stations: _oneStation, routes: const [_panFlow]),
  steps: [
    infoStep(
        'Flow shop',
        'El mismo orden para todos',
        'En un flow shop todos los trabajos pasan por las máquinas en el '
            'mismo orden: aquí, Mezcla → Horno → Empaque. Ya tienes las '
            'estaciones y la ruta "Pan".'),
    ...programSteps('Flow shop', 'Pan', const [
      JobSpec('Lote 1', '2',
          [('Mezcla', '30'), ('Horno', '45'), ('Empaque', '15')]),
      JobSpec('Lote 2', '1',
          [('Mezcla', '20'), ('Horno', '45'), ('Empaque', '15')]),
    ]),
    infoStep(
        'Flow shop',
        'El sistema detectado',
        'La plataforma detectó un FLOW SHOP: todos los trabajos siguen la '
            'misma ruta y cada estación tiene una sola máquina.',
        target: 'order.card.latest'),
    exerciseStep(
        'Ejercicio',
        'Ahora hazlo tú',
        'Crea un programa nuevo con 3 trabajos, todos en la ruta "Pan".',
        exFlowShopSystem),
  ],
);

final TutorialTour tourJobShopSystem = TutorialTour(
  id: 'm6_job_shop',
  moduleId: 'm6',
  number: '6.3',
  title: 'Job shop',
  category: _m6,
  icon: Icons.alt_route,
  requires: const ['m6_flow_shop'],
  environments: const ['Job Shop'],
  blurb: 'Cada trabajo tiene su propia ruta.',
  setup: () => seedWorkspace(
      stations: _oneStation,
      routes: const [_panFlow, SeedRoute('Horno y empaque', ['Horno', 'Empaque'])]),
  steps: [
    infoStep(
        'Job shop',
        'Cada trabajo, su ruta',
        'En un job shop cada trabajo tiene su propia ruta: pasan por las '
            'mismas máquinas, pero no todos por las mismas ni en el mismo '
            'orden. Ya tienes las rutas "Pan" y "Horno y empaque".'),
    ...programSteps('Job shop', 'Pan', const [
      JobSpec('Lote 1', '2',
          [('Mezcla', '30'), ('Horno', '45'), ('Empaque', '15')]),
      JobSpec('Lote 2', '1', [('Horno', '25'), ('Empaque', '10')],
          route: 'Horno y empaque'),
    ]),
    infoStep(
        'Job shop',
        'El sistema detectado',
        'La plataforma detectó un JOB SHOP: los trabajos siguen rutas '
            'distintas.',
        target: 'order.card.latest'),
    exerciseStep(
        'Ejercicio',
        'Ahora hazlo tú',
        'Crea un programa nuevo con dos trabajos: uno en la ruta "Pan" y '
            'otro en "Horno y empaque".',
        exJobShopSystem),
  ],
);

final TutorialTour tourOpenShopSystem = TutorialTour(
  id: 'm6_open_shop',
  moduleId: 'm6',
  number: '6.4',
  title: 'Open shop',
  category: _m6,
  icon: Icons.shuffle,
  requires: const ['m6_job_shop'],
  environments: const ['Open Shop'],
  blurb: 'El orden de las operaciones de cada trabajo es libre y lo decide '
      'el algoritmo.',
  setup: () => seedWorkspace(
      stations: _oneStation,
      routes: const [SeedRoute('Pan libre', ['Mezcla', 'Horno', 'Empaque'], connected: false)]),
  steps: [
    infoStep(
        'Open shop',
        'Orden libre',
        'En un open shop el orden de las operaciones de cada trabajo es '
            'libre y lo decide el algoritmo. Ya tienes la ruta "Pan libre", '
            'sin flechas entre sus estaciones.'),
    ...programSteps('Open shop', 'Pan libre', const [
      JobSpec('Lote 1', '2',
          [('Mezcla', '30'), ('Horno', '45'), ('Empaque', '15')]),
      JobSpec('Lote 2', '1',
          [('Mezcla', '20'), ('Horno', '45'), ('Empaque', '15')]),
    ]),
    infoStep(
        'Open shop',
        'El sistema detectado',
        'La plataforma detectó un OPEN SHOP: la ruta no tiene precedencias, '
            'así que el orden de las operaciones es libre.',
        target: 'order.card.latest'),
    exerciseStep(
        'Ejercicio',
        'Ahora hazlo tú',
        'Crea un programa nuevo con 2 trabajos en la ruta "Pan libre".',
        exOpenShopSystem),
  ],
);

/// Every tutorial of the path, in the order they are taken.
final List<TutorialTour> kPathTours = [
  tourSingleMachine,
  tourWithPrecedences,
  tourWithoutPrecedences,
  tourCreateStation,
  tourAssignMachines,
  tourParallelMachines,
  tourJobsAndRoutes,
  tourModelsAndRules,
  tourReadingResults,
  tourSingleMachineSystem,
  tourFlowShopSystem,
  tourJobShopSystem,
  tourOpenShopSystem,
];

/// The tutorials the manual offers (the whole path).
final List<TutorialTour> kTours = kPathTours;

/// The modules of the path (module 6 gathers what the earlier ones teach).
const List<TutorialModule> kModules = [
  TutorialModule(
    id: 'm1',
    number: 1,
    title: 'Programar una máquina',
    tourIds: [
      'm1_una_maquina',
      'm1_con_precedencias',
      'm1_sin_precedencias',
    ],
  ),
  TutorialModule(
    id: 'm2',
    number: 2,
    title: 'Crear una estación',
    tourIds: [
      'm2_crear_estacion',
      'm2_asignar_maquinas',
      'm2_maquinas_paralelas',
    ],
  ),
  TutorialModule(
    id: 'm3',
    number: 3,
    title: 'Trabajos y rutas',
    tourIds: ['m3_trabajos_rutas'],
    placeholder: true,
  ),
  TutorialModule(
    id: 'm4',
    number: 4,
    title: 'Modelos y reglas',
    tourIds: ['m4_modelos_reglas'],
    placeholder: true,
  ),
  TutorialModule(
    id: 'm5',
    number: 5,
    title: 'Lectura de resultados',
    tourIds: ['m5_lectura_resultados'],
    placeholder: true,
  ),
  TutorialModule(
    id: 'm6',
    number: 6,
    title: 'Sistemas de trabajo',
    tourIds: [
      'm6_single_machine',
      'm6_flow_shop',
      'm6_job_shop',
      'm6_open_shop',
    ],
  ),
];

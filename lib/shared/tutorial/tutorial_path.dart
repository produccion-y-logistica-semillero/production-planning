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

/// Every tutorial of the path, in the order they are taken.
final List<TutorialTour> kPathTours = [
  tourSingleMachine,
  tourWithPrecedences,
  tourWithoutPrecedences,
  tourCreateStation,
  tourAssignMachines,
  tourParallelMachines,
];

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
];

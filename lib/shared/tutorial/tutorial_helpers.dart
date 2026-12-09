// lib/shared/tutorial/tutorial_helpers.dart
//
// Building blocks of the short tutorials: each function returns the steps of
// one thing the tool lets you do (create a station, add a machine, draw a
// route, build a program, run algorithms, read the results). A tutorial only
// lists what it teaches; whatever it already learned is skipped.
import 'package:production_planning/shared/tutorial/tutorial_controller.dart';

const _text = TutorialAdvance.text;
const _seen = TutorialAdvance.visible;
const _event = TutorialAdvance.event;
const _ok = TutorialAdvance.button;

/// A message without spotlight: the user presses "Entendido".
TutorialStep infoStep(String chapter, String title, String text,
        {String? target, bool blockOutside = true}) =>
    TutorialStep(
      chapter: chapter,
      title: title,
      text: text,
      target: target,
      advance: _ok,
      blockOutside: blockOutside,
    );

/// The practice exercise that closes a tutorial. [text] is the statement.
TutorialStep exerciseStep(
        String chapter, String title, String text, TutorialExercise exercise) =>
    TutorialStep(
      chapter: chapter,
      title: title,
      text: '$text\n\nHazlo por tu cuenta, sin ayuda de las flechas; cuando '
          'termines pulsa "Revisar".',
      advance: TutorialAdvance.exercise,
      blockOutside: false,
      exercise: exercise,
    );

/// Steps to create a station (a group of machines doing the same operation).
List<TutorialStep> stationSteps(String chapter, String name,
        {String description = '', bool openScreen = true}) =>
    [
      if (openScreen)
        TutorialStep(
          chapter: chapter,
          title: 'Estaciones de trabajo',
          text: 'Una estación agrupa máquinas que hacen la misma operación. '
              'Abre "Estaciones de Trabajo".',
          target: 'menu/machines',
        ),
      TutorialStep(
        chapter: chapter,
        title: 'Nueva estación: $name',
        text: 'Pulsa "Agregar estacion de trabajo".',
        target: 'machines.addStation',
      ),
      TutorialStep(
        chapter: chapter,
        title: 'Nombre de la estación',
        text: 'Escribe el nombre y pulsa "Listo".',
        target: 'station.name',
        advance: _text,
        expectText: name,
      ),
      if (description.isNotEmpty)
        TutorialStep(
          chapter: chapter,
          title: 'Descripción (opcional)',
          text: 'Escribe una descripción corta, por ejemplo "$description", '
              'y pulsa "Listo".',
          target: 'station.desc',
          advance: _text,
        ),
      TutorialStep(
        chapter: chapter,
        title: 'Agregar',
        text: 'Pulsa "Agregar". La estación aparecerá en la lista.',
        target: 'station.add',
        advance: _seen,
        waitFor: 'station:$name',
      ),
    ];

/// Steps to add machine(s) to a station. With [quantity] the same form
/// creates several identical machines (parallel machines).
List<TutorialStep> machineSteps(String chapter, String station, String machine,
        {String? quantity}) =>
    [
      TutorialStep(
        chapter: chapter,
        title: 'Máquina para $station',
        text: 'Cada estación necesita al menos una máquina. Pulsa + en la fila '
            'de $station.',
        target: 'station.addMachine:$station',
      ),
      TutorialStep(
        chapter: chapter,
        title: 'Nombre de la máquina',
        text: quantity == null
            ? 'Escribe el nombre y pulsa "Listo".'
            : 'Escribe el nombre base y pulsa "Listo": con varias máquinas se '
                'numeran solas.',
        target: 'machine.name',
        advance: _text,
        expectText: machine,
      ),
      TutorialStep(
        chapter: chapter,
        title: 'Disponible desde ahora',
        text: 'Elige "Ahora": la máquina está disponible desde hoy. Con '
            '"Fecha específica" indicarías desde cuándo (dd/mm/aaaa hh:mm).',
        target: 'machine.startMode',
      ),
      if (quantity != null)
        TutorialStep(
          chapter: chapter,
          title: 'Cantidad: $quantity',
          text: 'Escribe cuántas máquinas iguales quieres y pulsa "Listo".',
          target: 'machine.quantity',
          advance: _text,
          expectText: quantity,
        ),
      TutorialStep(
        chapter: chapter,
        title: 'Agregar la máquina',
        text: 'Pulsa "Agregar" (abajo del formulario).',
        target: 'machine.add',
        advance: _event,
        event: 'machineAdded',
      ),
    ];

/// Steps to draw and save a route over [stations]. With [connect] the
/// consecutive stations are joined by arrows (precedences); without them the
/// order of the operations is free.
List<TutorialStep> routeSteps(String chapter, String name, List<String> stations,
        {bool connect = true, bool openScreen = true}) =>
    [
      if (openScreen)
        TutorialStep(
          chapter: chapter,
          title: 'Rutas de proceso',
          text: 'La ruta es el orden de estaciones que recorre el producto. '
              'Abre "Rutas de Proceso".',
          target: 'menu/sequences',
        ),
      TutorialStep(
        chapter: chapter,
        title: 'Nueva ruta',
        text: 'Pulsa "Nueva ruta de proceso".',
        target: 'routes.new',
      ),
      for (final s in stations)
        TutorialStep(
          chapter: chapter,
          title: 'Agregar $s a la ruta',
          text: 'Haz clic en $s para ponerla en el tablero.',
          target: 'routes.station:$s',
          advance: _event,
          event: 'stationAddedToRoute',
        ),
      if (connect && stations.length > 1) ...[
        TutorialStep(
          chapter: chapter,
          title: 'Modo Conectar',
          text: 'Elige la herramienta "Conectar": una flecha de A a B indica '
              'que B no empieza hasta que A termina (precedencia).',
          target: 'routes.tools',
        ),
        for (var i = 0; i + 1 < stations.length; i++)
          TutorialStep(
            chapter: chapter,
            title: '${stations[i]} → ${stations[i + 1]}',
            text: 'Haz clic en ${stations[i]} y luego en ${stations[i + 1]}.',
            target: 'routes.canvas',
            advance: _event,
            event: 'edgeAdded',
          ),
      ],
      if (!connect && stations.length > 1)
        infoStep(
            chapter,
            'Sin flechas, sin orden',
            'No conectes las estaciones: sin precedencias cada trabajo puede '
                'hacer sus operaciones en cualquier orden.',
            target: 'routes.canvas'),
      TutorialStep(
        chapter: chapter,
        title: 'Nombre de la ruta',
        text: 'Escribe el nombre de la ruta y pulsa "Listo".',
        target: 'routes.name',
        advance: _text,
        expectText: name,
      ),
      TutorialStep(
        chapter: chapter,
        title: 'Guardar la ruta',
        text: 'Pulsa "Guardar". La ruta aparecerá en la lista.',
        target: 'routes.save',
        advance: _seen,
        waitFor: 'route:$name',
      ),
    ];

/// Steps to enter one processing time: open the station's clock, type the
/// minutes and accept.
List<TutorialStep> stationTimeSteps(
    String chapter, int job, int station, String stationName, String minutes,
    {bool severalMachines = false}) {
  final id = 'job$job.station$station';
  return [
    TutorialStep(
      chapter: chapter,
      title: 'Tiempo en $stationName',
      text: 'Pulsa el reloj de la estación $stationName para escribir su '
          'tiempo de proceso (pij).',
      target: '$id.time',
    ),
    if (severalMachines)
      TutorialStep(
        chapter: chapter,
        title: 'Una estación, varias máquinas',
        text: 'Esta estación tiene varias máquinas. Aquí eliges cuál editar: '
            'cada una guarda su propio tiempo. El algoritmo decide en cuál '
            'procesar cada trabajo.',
        target: 'times.machine',
        advance: _ok,
      ),
    TutorialStep(
      chapter: chapter,
      title: 'Minutos de proceso',
      text: 'Escribe el tiempo en minutos y pulsa "Listo" aquí abajo.',
      target: 'times.processing',
      advance: _text,
      expectText: minutes,
    ),
    TutorialStep(
      chapter: chapter,
      title: 'Aceptar',
      text: 'Pulsa "Aceptar" para guardar el tiempo.',
      target: 'times.ok',
      advance: _event,
      event: 'stationTimesAccepted',
    ),
  ];
}

/// One job of a program: its name and priority, and the processing time
/// (minutes) at each station of its route, in route order.
class JobSpec {
  final String name;
  final String priority;
  final List<(String station, String minutes)> times;

  /// Route of this job when it is not the program's main one: the job picks
  /// it and enters its own times.
  final String? route;
  const JobSpec(this.name, this.priority, this.times, {this.route});
}

/// Steps to create a program with [jobs] on [route]. The first job is built
/// from scratch; each following one is a duplicate of the previous with its
/// own name and times.
List<TutorialStep> programSteps(String chapter, String route, List<JobSpec> jobs,
    {bool severalMachines = false, bool openScreen = true}) {
  final first = jobs.first;
  return [
    if (openScreen)
      TutorialStep(
        chapter: chapter,
        title: 'Programas',
        text: 'Un programa reúne los trabajos que se van a producir. Abre '
            '"Programas de produccion".',
        target: 'menu/orders',
      ),
    TutorialStep(
      chapter: chapter,
      title: 'Nuevo programa',
      text: 'Pulsa "Nuevo Programa de Producción".',
      target: 'orders.new',
    ),
    TutorialStep(
      chapter: chapter,
      title: 'Fechas automáticas',
      text: 'Elige "Automático": solo indicas horas y las fechas se calculan '
          'al guardar.',
      target: 'order.dateMode',
    ),
    TutorialStep(
      chapter: chapter,
      title: 'Primer trabajo',
      text: 'Pulsa "Agregar Job".',
      target: 'order.addJob',
    ),
    TutorialStep(
      chapter: chapter,
      title: 'Nombre',
      text: 'Borra el número y escribe el nombre.',
      target: 'job1.id',
      advance: _text,
      expectText: first.name,
    ),
    TutorialStep(
      chapter: chapter,
      title: 'Prioridad',
      text: 'Escribe la prioridad (wj): a mayor número, más importante.',
      target: 'job1.priority',
      advance: _text,
      expectText: first.priority,
    ),
    TutorialStep(
      chapter: chapter,
      title: 'Hora de inicio',
      text: 'Pulsa "Hora actual" junto a "Hora de inicio".',
      target: 'job1.autoStart',
    ),
    TutorialStep(
      chapter: chapter,
      title: 'Escribe 07:00',
      text: 'Escribe 07:00 y pulsa "Aceptar".',
      advance: _event,
      event: 'timePicked',
      blockOutside: false,
    ),
    TutorialStep(
      chapter: chapter,
      title: 'Ruta "$route"',
      text: 'Abre "Seleccionar ruta de proceso" y elige "$route".',
      target: 'job1.route',
      advance: _event,
      event: 'routeSelected',
      blockOutside: false,
    ),
    for (var s = 0; s < first.times.length; s++)
      ...stationTimeSteps(chapter, 1, s, first.times[s].$1, first.times[s].$2,
          severalMachines: severalMachines && s == 0),
    for (var k = 1; k < jobs.length; k++) ...[
      TutorialStep(
        chapter: chapter,
        title: 'Duplicar el trabajo',
        text: 'Duplica el trabajo: se copian su ruta y sus tiempos.',
        target: 'job$k.duplicate',
      ),
      TutorialStep(
        chapter: chapter,
        title: jobs[k].name,
        text: 'Cambia el nombre a "${jobs[k].name}".',
        target: 'job${k + 1}.id',
        advance: _text,
        expectText: jobs[k].name,
      ),
      if (jobs[k].route != null) ...[
        TutorialStep(
          chapter: chapter,
          title: 'Otra ruta: "${jobs[k].route}"',
          text: 'Cada trabajo puede seguir su propia ruta. Abre "Seleccionar '
              'ruta de proceso" de este trabajo y elige "${jobs[k].route}".',
          target: 'job${k + 1}.route',
          advance: _event,
          event: 'routeSelected',
          blockOutside: false,
        ),
        for (var s = 0; s < jobs[k].times.length; s++)
          ...stationTimeSteps(
              chapter, k + 1, s, jobs[k].times[s].$1, jobs[k].times[s].$2),
      ] else
        for (var s = 0; s < jobs[k].times.length; s++)
          if (jobs[k].times[s].$2 != first.times[s].$2)
            ...stationTimeSteps(
                chapter, k + 1, s, jobs[k].times[s].$1, jobs[k].times[s].$2),
    ],
    TutorialStep(
      chapter: chapter,
      title: 'Crear el programa',
      text: 'Pulsa "Crear programa de produccion". Si falta algo, la app te '
          'dirá qué completar.',
      target: 'order.save',
      advance: _event,
      event: 'orderSaved',
    ),
    TutorialStep(
      chapter: chapter,
      title: '¡Programa guardado!',
      text: 'Pulsa "OK" para volver a la lista.',
      target: 'order.savedOk',
    ),
  ];
}

/// Steps to open the algorithm picker of the newest program, mark [rules]
/// and calculate.
List<TutorialStep> algorithmSteps(String chapter, List<(String, String)> rules,
        {bool openPicker = true, bool calculate = true}) =>
    [
      if (openPicker)
        TutorialStep(
          chapter: chapter,
          title: 'Programar',
          text: 'Pulsa "programar" para elegir con qué algoritmos ordenarlo.',
          target: 'order.programar.latest',
        ),
      for (final r in rules)
        TutorialStep(
          chapter: chapter,
          title: 'Marca ${r.$1}',
          text: '${r.$2} Marca la casilla.',
          target: 'picker.rule:${r.$1}',
        ),
      if (calculate)
        TutorialStep(
          chapter: chapter,
          title: 'Calcular',
          text: 'Pulsa "Calcular".',
          target: 'picker.calc',
        ),
    ];

/// Steps to open the genetic algorithm's settings, pick the objective and
/// save a new mutation rate.
List<TutorialStep> geneticSteps(String chapter, String mutation) => [
      TutorialStep(
        chapter: chapter,
        title: 'Configurar el genético',
        text: 'Pulsa el ícono de ajustes de GENETICS.',
        target: 'picker.tune:GENETICS',
      ),
      TutorialStep(
        chapter: chapter,
        title: 'Función objetivo',
        text: 'Abre la lista y elige "Tardanza total · Σ Tj": el genético '
            'buscará la secuencia con menos retraso. Luego pulsa "Entendido".',
        target: 'ga.objective',
        advance: _ok,
        blockOutside: false,
      ),
      TutorialStep(
        chapter: chapter,
        title: 'Parámetros',
        text: 'También puedes cambiar población, generaciones, cruce, '
            'elitismo y semilla. Escribe la mutación $mutation.',
        target: 'ga.mutation',
        advance: _text,
        expectText: mutation,
      ),
      TutorialStep(
        chapter: chapter,
        title: 'Guardar configuración',
        text: 'Pulsa "Guardar Configuracion".',
        target: 'ga.save',
        advance: _event,
        event: 'geneticConfigured',
      ),
    ];

/// Steps to read the comparison table and open the Gantt chart of [rule].
List<TutorialStep> resultsSteps(String chapter, String rule) => [
      TutorialStep(
        chapter: chapter,
        title: 'Tabla de métricas',
        text: 'Cada fila es un algoritmo y cada columna un indicador '
            '(makespan, flujo, tardanza, anticipo…). Verde es el mejor valor '
            'y rojo el peor.',
        target: 'metrics.tabs',
        advance: _ok,
      ),
      TutorialStep(
        chapter: chapter,
        title: 'Diagrama de Gantt',
        text: 'Pulsa el ícono de barras de la fila $rule.',
        target: 'metrics.gantt:$rule',
      ),
      TutorialStep(
        chapter: chapter,
        title: 'Leer el Gantt',
        text: 'Cada barra es una operación en su máquina, a lo largo del '
            'tiempo. Las partes de alistamiento e interrupciones se ven '
            'diferenciadas.',
        target: 'gantt.chart',
        advance: _ok,
      ),
    ];

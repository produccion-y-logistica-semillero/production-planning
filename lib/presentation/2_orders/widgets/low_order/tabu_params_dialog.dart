import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:production_planning/entities/tabu_objective.dart';
import 'package:production_planning/entities/tabu_params.dart';

/// true si el TABU de [environmentName] busca sobre una permutación de
/// trabajos con dos ramas, insert y swap (Single Machine, Flow Shop y
/// Flexible Flow Shop). Ahí intraAttempts es el número de pares de la rama
/// swap e interJobSamples el número de trabajos de la rama insert;
/// maxDestinations no se usa (no hay máquina destino que elegir; en
/// Flexible Flow Shop la elige el decodificador).
bool tabuUsesInsertSwap(String? environmentName) => const {
      'SINGLE MACHINE',
      'FLEXIBLE FLOW SHOP',
      'FLOW SHOP',
    }.contains((environmentName ?? '').toUpperCase());

/// true si el TABU de [environmentName] solo tiene la rama intra-máquina:
/// Open Shop, Job Shop y Recurrente normales tienen una máquina por
/// estación, así que la rama inter no existe y sus dos campos no se
/// muestran.
bool tabuIntraOnly(String? environmentName) => const {
      'OPEN SHOP',
      'JOB SHOP',
      'RECURRENTE', 
    }.contains((environmentName ?? '').toUpperCase());

/// Ambientes cuyo TABU implementa el arranque aleatorio.
bool tabuUsesRandomStart(String? environmentName) => const {
      'SINGLE MACHINE',
      'PARALLEL MACHINES',
      'FLOW SHOP',
      'FLEXIBLE FLOW SHOP',
      'JOB SHOP',
      'FLEXIBLE JOB SHOP',
      'OPEN SHOP',
      'FLEXIBLE OPEN SHOP',
      'RECURRENTE',
      'FLEXIBLE RECURRENTE',
    }.contains((environmentName ?? '').toUpperCase());

/// Funciones objetivo que el TABU de [environmentName] sabe evaluar: todas
/// en los ambientes con TABU; el resto ve [TabuObjective.classic].
List<TabuObjective> tabuObjectivesFor(String? environmentName) => const {
      'SINGLE MACHINE',
      'PARALLEL MACHINES',
      'FLOW SHOP',
      'FLEXIBLE FLOW SHOP',
      'JOB SHOP',
      'FLEXIBLE JOB SHOP',
      'OPEN SHOP',
      'FLEXIBLE OPEN SHOP',
      'RECURRENTE',
      'FLEXIBLE RECURRENTE',
    }.contains((environmentName ?? '').toUpperCase())
        ? TabuObjective.values
        : TabuObjective.classic;

/// Dialogo de configuracion de la busqueda tabu.
/// Devuelve un [TabuParams] al aceptar, o null si el usuario cancela.
class TabuParamsDialog extends StatefulWidget {
  final TabuParams initial;

  /// Ambiente de la orden: decide qué nombre y qué ayuda lleva cada campo,
  /// y cuáles se muestran (ver [tabuUsesInsertSwap]).
  final String? environmentName;

  const TabuParamsDialog({
    super.key,
    this.initial = const TabuParams(),
    this.environmentName,
  });

  @override
  State<TabuParamsDialog> createState() => _TabuParamsDialogState();
}

class _TabuParamsDialogState extends State<TabuParamsDialog> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _maxIterations;
  late final TextEditingController _intraAttempts;
  late final TextEditingController _interJobSamples;
  late final TextEditingController _maxDestinations;
  late final TextEditingController _timeBudgetMs;
  late bool _randomStart;
  late TabuObjective _objective;

  /// Single Machine, Flow Shop y Flexible Flow Shop: ramas insert y swap en
  /// vez de intra e inter.
  bool get _insertSwap => tabuUsesInsertSwap(widget.environmentName);

  /// Open Shop y Job Shop normales: solo la rama intra-máquina.
  bool get _intraOnly => tabuIntraOnly(widget.environmentName);

  /// Solo se muestra el arranque aleatorio donde el algoritmo lo usa.
  bool get _showRandomStart => tabuUsesRandomStart(widget.environmentName);

  @override
  void initState() {
    super.initState();
    _maxIterations =
        TextEditingController(text: '${widget.initial.maxIterations}');
    _intraAttempts =
        TextEditingController(text: '${widget.initial.intraAttempts}');
    _interJobSamples =
        TextEditingController(text: '${widget.initial.interJobSamples}');
    _maxDestinations =
        TextEditingController(text: '${widget.initial.maxDestinations}');
    _timeBudgetMs =
        TextEditingController(text: '${widget.initial.timeBudgetMs}');
    _randomStart = widget.initial.randomStart;
      _objective = _objectives.contains(widget.initial.objective)
        ? widget.initial.objective
        : TabuObjective.totalFlow;
  }

  List<TabuObjective> get _objectives =>
      tabuObjectivesFor(widget.environmentName);

  

  @override
  void dispose() {
    _maxIterations.dispose();
    _intraAttempts.dispose();
    _interJobSamples.dispose();
    _maxDestinations.dispose();
    _timeBudgetMs.dispose();
    super.dispose();
  }

  String? _validate(String? value, int min, int max) {
    final parsed = int.tryParse((value ?? '').trim());
    if (parsed == null) return 'Ingrese un numero entero';
    if (parsed < min || parsed > max) return 'Debe estar entre $min y $max';
    return null;
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required String helper,
    required int min,
    required int max,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: TextFormField(
        controller: controller,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(
          labelText: label,
          helperText: helper,
          helperMaxLines: 3,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
        validator: (v) => _validate(v, min, max),
      ),
    );
  }

  /// Selector de la funcion objetivo. Usa DropdownButton dentro de un
  /// InputDecorator (no un FormField) para que "Restaurar" lo actualice con
  /// setState y se vea igual que los campos numericos.
  Widget _objectiveSelector() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: InputDecorator(
        decoration: const InputDecoration(
          labelText: 'Funcion objetivo',
          helperText: 'Lo que minimiza la busqueda. Si dos soluciones '
              'empatan, gana la de menor flujo total.',
          helperMaxLines: 3,
          border: OutlineInputBorder(),
          isDense: true,
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<TabuObjective>(
            value: _objective,
            isExpanded: true,
            isDense: true,
            items: [
              for (final objective in _objectives)
                DropdownMenuItem<TabuObjective>(
                  value: objective,
                  child: Text('${objective.label}  ·  ${objective.formula}'),
                ),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _objective = v);
            },
          ),
        ),
      ),
    );
  }

  void _restoreDefaults() {
    const d = TabuParams();
    _maxIterations.text = '${d.maxIterations}';
    _intraAttempts.text = '${d.intraAttempts}';
    _interJobSamples.text = '${d.interJobSamples}';
    _maxDestinations.text = '${d.maxDestinations}';
    _timeBudgetMs.text = '${d.timeBudgetMs}';
    setState(() {
      _randomStart = d.randomStart;
      _objective = d.objective;
    });
    _formKey.currentState?.validate();
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    Navigator.of(context).pop(TabuParams(
      maxIterations: int.parse(_maxIterations.text.trim()),
      intraAttempts: int.parse(_intraAttempts.text.trim()),
      interJobSamples: int.parse(_interJobSamples.text.trim()),
      maxDestinations: int.parse(_maxDestinations.text.trim()),
      timeBudgetMs: int.parse(_timeBudgetMs.text.trim()),
      randomStart: _randomStart,
      objective: _objective,
    ));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Parametros de la busqueda tabu'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _objectiveSelector(),
                _field(
                  controller: _maxIterations,
                  label: 'Tope de iteraciones',
                  helper: 'Cuantas iteraciones puede hacer el bucle principal.',
                  min: 1,
                  max: 20000,
                ),
                if (_insertSwap) ...[
                  // La solución es una permutación de trabajos (en Flexible
                  // Flow Shop, el orden de entrada a la estación 1); no hay
                  // máquinas destino que elegir.
                  _field(
                    controller: _interJobSamples,
                    label: 'Trabajos a reinsertar (rama insert)',
                    helper: 'Cuantos trabajos de la secuencia prueba mover a '
                        'todas las demas posiciones en cada iteracion. Se '
                        'eligen al azar, con mas probabilidad los que mas '
                        'pesan en la funcion objetivo.',
                    min: 1,
                    max: 1000,
                  ),
                  _field(
                    controller: _intraAttempts,
                    label: 'Pares a intercambiar (rama swap)',
                    helper: 'Cuantos pares de trabajos cercanos en la '
                        'secuencia prueba intercambiar en cada iteracion.',
                    min: 1,
                    max: 5000,
                  ),
                ] else ...[
                  _field(
                    controller: _intraAttempts,
                    label: 'Intentos rama intra-maquina',
                    helper: 'Reubicaciones que prueba dentro de una misma '
                        'maquina antes de abandonar la rama.',
                    min: 1,
                    max: 5000,
                  ),
                  // Open Shop y Job Shop normales no tienen rama inter.
                  if (!_intraOnly) ...[
                    _field(
                      controller: _interJobSamples,
                      label: 'Jobs considerados (inter-maquina)',
                      helper: 'Cuantos jobs, de mayor a menor retraso, intenta '
                          'mover a otra maquina.',
                      min: 1,
                      max: 1000,
                    ),
                    _field(
                      controller: _maxDestinations,
                      label: 'Maquinas destino por job',
                      helper:
                          'Maquinas alternativas que prueba cada job movido.',
                      min: 1,
                      max: 50,
                    ),
                  ],
                ],
                _field(
                  controller: _timeBudgetMs,
                  label: 'Presupuesto de tiempo (ms)',
                  helper: 'Corta la busqueda al agotarse, aunque queden '
                      'iteraciones. Es el freno real.',
                  min: 100,
                  max: 600000,
                ),
                // Solo se muestra donde el TABU implementa el arranque
                // aleatorio (ver tabuUsesRandomStart); en los demás
                // ambientes no tendría efecto.
                if (_showRandomStart) const Divider(height: 8),
                if (_showRandomStart)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Arranque aleatorio'),
                    subtitle: Text(
                      _randomStart
                          ? 'Parte de una solucion al azar. Solo para '
                              'diagnostico: mide cuanto aporta el tabu por si '
                              'solo. El resultado puede ser peor.'
                          : 'Parte de la mejor semilla (reglas elegidas '
                              'para la funcion objetivo). Modo recomendado.',
                    ),
                    isThreeLine: _randomStart,
                    value: _randomStart,
                    onChanged: (v) => setState(() => _randomStart = v),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _restoreDefaults, child: const Text('Restaurar')),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Guardar Configuracion')),
      ],
    );
  }
}
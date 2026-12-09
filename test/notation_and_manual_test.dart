import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:production_planning/presentation/main_page/presentation/pages/manual_page.dart';
import 'package:production_planning/presentation/main_page/presentation/pages/notation_glossary_page.dart';
import 'package:production_planning/presentation/main_page/presentation/provider/side_menu_provider.dart';
import 'package:production_planning/shared/notation.dart';
import 'package:production_planning/shared/tutorial/tutorial_path.dart';
import 'package:provider/provider.dart';

Future<void> _pump(WidgetTester tester, Widget page) async {
  tester.view.physicalSize = const Size(1400, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ChangeNotifierProvider(
    create: (_) => SideMenuProvider(),
    child: MaterialApp(home: page),
  ));
  await tester.pumpAndSettle();
}

void main() {
  group('catálogo de notación', () {
    test('every rule with help has its formula', () {
      for (final code in [
        'EDD', 'SPT', 'LPT', 'FIFO', 'WSPT', 'MS', 'MINSLACK', 'CR', 'ATCS',
        'LWR', 'MWR', 'JOHNSON', 'CDS', 'GENETICS', 'TABU',
        'PRIORIDAD_COMPUESTA', 'SECUENCIA_USUARIO', 'EDD_ADAPTADO',
      ]) {
        expect(notationForRule(code), isNotNull, reason: code);
      }
    });

    test('three-field notation of the detected environment', () {
      expect(alphaFor('FLOW SHOP'), 'Fm');
      expect(alphaFor('FLEXIBLE JOB SHOP'), 'FJc');
      expect(threeFieldFor('FLEXIBLE JOB SHOP'), startsWith('FJc | rj, sjk'));
      expect(betaFor('RECURRENTE'), contains('recrc'));
    });

    test('machines are written Mi in the literature', () {
      final machine = kNotation.firstWhere((e) => e.symbol == 'i (Mi)');
      expect(machine.contexts, contains(NotationContext.machines));
    });

    test('withSymbol only adds the symbol while the switch is on', () {
      showNotation.value = false;
      expect(withSymbol('Prioridad', 'wj'), 'Prioridad');
      showNotation.value = true;
      expect(withSymbol('Prioridad', 'wj'), 'Prioridad (wj)');
      showNotation.value = false;
    });
  });

  testWidgets('manual shows the three phases and the path of short tutorials',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pump(tester, const ManualPage());

    // The overview comes first: the phases of the tool and its final goal.
    expect(find.text('Cómo está organizada la herramienta'), findsOneWidget);
    expect(find.text('1 · Configurar'), findsOneWidget);
    expect(find.text('2 · Ejecutar los modelos'), findsOneWidget);
    expect(find.text('3 · Leer los resultados'), findsOneWidget);
    expect(find.textContaining('Objetivo final'), findsOneWidget);

    // The path: modules 3 to 5 are drawn together as intermediate topics.
    expect(find.text('Ruta de tutoriales'), findsOneWidget);
    expect(find.text('Módulo 1'), findsOneWidget);
    expect(find.text('Módulo 2'), findsOneWidget);
    expect(find.text('Módulos 3 a 5'), findsOneWidget);
    expect(find.text('Temas intermedios'), findsOneWidget);
    expect(find.text('Módulo 6'), findsOneWidget);

    // Every tutorial of the path can be started from the map.
    for (final tour in kTours) {
      final label =
          tour.number.isEmpty ? tour.title : '${tour.number} ${tour.title}';
      expect(find.text(label), findsOneWidget, reason: tour.id);
    }
    expect(find.text('6.4 Open shop'), findsOneWidget);
  });

  testWidgets('glossary search finds Johnson', (tester) async {
    await _pump(tester, const NotationGlossaryPage());
    await tester.enterText(find.byType(TextField), 'johnson');
    await tester.pumpAndSettle();
    expect(find.text('Regla de Johnson (1954)'), findsOneWidget);
    expect(find.text('Makespan'), findsNothing);
  });
}

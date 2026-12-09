import 'package:dartz/dartz.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:production_planning/core/errors/failure.dart';
import 'package:production_planning/entities/machine_entity.dart';
import 'package:production_planning/entities/machine_inactivity_entity.dart';
import 'package:production_planning/entities/machine_type_entity.dart';
import 'package:production_planning/repositories/interfaces/machine_repository.dart';
import 'package:production_planning/services/machines_service.dart';
import 'package:production_planning/shared/utils/task_time_utils.dart';

class MockMachineRepository extends Mock implements MachineRepository {}

MachineEntity machine({
  int? id,
  int continueCapacity = 0,
  double restPercentage = 0,
}) =>
    MachineEntity(
      id: id,
      status: null,
      name: 'Torno 1',
      processingPercentage: 100,
      preparationPercentage: 100,
      restPercentage: restPercentage,
      continueCapacity: continueCapacity,
    );

MachineInactivityEntity inactivity({int? id}) => MachineInactivityEntity(
      id: id,
      machineId: 7,
      name: 'Mantenimiento',
      weekdays: {Weekday.monday, Weekday.wednesday},
      startTime: const Duration(hours: 8),
      duration: const Duration(hours: 1),
    );

void main() {
  late MockMachineRepository repository;
  late MachinesService service;

  setUpAll(() {
    registerFallbackValue(MachineTypeEntity(name: '', description: ''));
    registerFallbackValue(machine());
    registerFallbackValue(inactivity());
    registerFallbackValue(Duration.zero);
  });

  setUp(() {
    repository = MockMachineRepository();
    service = MachinesService(repository);
  });

  group('MachinesService · tipos de máquina (estaciones)', () {
    final types = [
      MachineTypeEntity(id: 1, name: 'Corte', description: 'Estación de corte'),
      MachineTypeEntity(id: 2, name: 'Pintura', description: 'Estación de pintura'),
    ];

    test('getMachineTypes devuelve lo que entrega el repositorio', () async {
      when(() => repository.getAllMachineTypes())
          .thenAnswer((_) async => Right(types));

      final result = await service.getMachineTypes();

      expect(result, equals(Right<Failure, List<MachineTypeEntity>>(types)));
      verify(() => repository.getAllMachineTypes()).called(1);
      verifyNoMoreInteractions(repository);
    });

    test('getMachineTypes propaga el error del repositorio', () async {
      final failure = LocalStorageFailure();
      when(() => repository.getAllMachineTypes())
          .thenAnswer((_) async => Left(failure));

      final result = await service.getMachineTypes();

      expect(result.isLeft(), isTrue);
      result.fold((f) => expect(f, same(failure)), (_) => fail('debía fallar'));
    });

    test('addMachineType arma la entidad y le asigna el id de la BD', () async {
      when(() => repository.insertMachineType(any()))
          .thenAnswer((_) async => const Right(15));

      final result = await service.addMachineType('Ensamble', 'Línea final');

      final created = result.getOrElse(() => throw StateError('falló'));
      expect(created.id, 15);
      expect(created.name, 'Ensamble');
      expect(created.description, 'Línea final');
      final sent = verify(() => repository.insertMachineType(captureAny()))
          .captured
          .single as MachineTypeEntity;
      expect(sent.name, 'Ensamble');
    });

    test('addMachineType no inventa un id si la BD falla', () async {
      when(() => repository.insertMachineType(any()))
          .thenAnswer((_) async => Left(LocalStorageFailure()));

      final result = await service.addMachineType('Ensamble', 'Línea final');

      expect(result.isLeft(), isTrue);
    });

    test('deleteMachineType delega en el repositorio', () async {
      when(() => repository.deleteMachineType(2))
          .thenAnswer((_) async => const Right(true));

      expect(await service.deleteMachineType(2), const Right<Failure, bool>(true));
      verify(() => repository.deleteMachineType(2)).called(1);
    });
  });

  group('MachinesService · máquinas', () {
    test('getMachines pide las máquinas de esa estación', () async {
      final list = [machine(id: 1), machine(id: 2)];
      when(() => repository.getAllMachinesFromType(3))
          .thenAnswer((_) async => Right(list));

      final result = await service.getMachines(3);

      expect(result.getOrElse(() => []), same(list));
      verify(() => repository.getAllMachinesFromType(3)).called(1);
    });

    test('addMachine guarda todos los campos, incluido el descanso automático',
        () async {
      when(() => repository.insertMachine(any()))
          .thenAnswer((_) async => const Right(42));
      final available = DateTime(2026, 11, 30, 8);

      final result = await service.addMachine(
          3, 'Torno 2', 'activa', 90, 110, 50, 120, available,
          startMode: MachineStartMode.now);

      final created = result.getOrElse(() => throw StateError('falló'));
      expect(created.id, 42);
      final sent = verify(() => repository.insertMachine(captureAny()))
          .captured
          .single as MachineEntity;
      expect(sent.machineTypeId, 3);
      expect(sent.name, 'Torno 2');
      expect(sent.processingPercentage, 90);
      expect(sent.preparationPercentage, 110);
      expect(sent.restPercentage, 50);
      expect(sent.continueCapacity, 120);
      expect(sent.availabilityDateTime, available);
      expect(sent.startMode, MachineStartMode.now);
    });

    test('editMachine conserva el id y manda la máquina editada', () async {
      when(() => repository.updateMachine(any()))
          .thenAnswer((_) async => const Right(true));

      final result = await service.editMachine(
          9, 'Torno 9', 100, 100, 25, 60, DateTime(2026, 12, 1, 8));

      final edited = result.getOrElse(() => throw StateError('falló'));
      expect(edited.id, 9);
      expect(edited.continueCapacity, 60);
      expect(edited.restPercentage, 25);
      verify(() => repository.updateMachine(any())).called(1);
    });

    test('deleteMachine delega en el repositorio', () async {
      when(() => repository.deleteMachine(5))
          .thenAnswer((_) async => const Right(true));

      expect(await service.deleteMachine(5), const Right<Failure, bool>(true));
      verify(() => repository.deleteMachine(5)).called(1);
    });
  });

  group('MachinesService · inactividades y descanso automático', () {
    test('updateAutomaticInactivity pasa capacidad y descanso tal cual', () async {
      when(() => repository.updateAutomaticInactivity(
            machineId: any(named: 'machineId'),
            continueCapacity: any(named: 'continueCapacity'),
            restTime: any(named: 'restTime'),
          )).thenAnswer((_) async => const Right(true));

      await service.updateAutomaticInactivity(
          machineId: 7,
          continueCapacity: 120,
          restTime: const Duration(minutes: 30));

      verify(() => repository.updateAutomaticInactivity(
            machineId: 7,
            continueCapacity: 120,
            restTime: const Duration(minutes: 30),
          )).called(1);
    });

    test('add / get / update / delete de inactividades programadas', () async {
      final saved = inactivity(id: 3);
      when(() => repository.insertMachineInactivity(any()))
          .thenAnswer((_) async => Right(saved));
      when(() => repository.getMachineInactivities(7))
          .thenAnswer((_) async => Right([saved]));
      when(() => repository.updateMachineInactivity(any()))
          .thenAnswer((_) async => Right(saved));
      when(() => repository.deleteMachineInactivity(3))
          .thenAnswer((_) async => const Right(true));

      final added = await service.addMachineInactivity(inactivity());
      final listed = await service.getMachineInactivities(7);
      final updated = await service.updateMachineInactivity(saved);
      final deleted = await service.deleteMachineInactivity(3);

      expect(added.getOrElse(() => throw StateError('falló')).id, 3);
      expect(listed.getOrElse(() => []), [saved]);
      expect(updated.isRight(), isTrue);
      expect(deleted, const Right<Failure, bool>(true));
      verify(() => repository.insertMachineInactivity(any())).called(1);
      verify(() => repository.getMachineInactivities(7)).called(1);
      verify(() => repository.updateMachineInactivity(saved)).called(1);
      verify(() => repository.deleteMachineInactivity(3)).called(1);
    });
  });

  group('machineRestPolicy · lo que reciben todos los algoritmos', () {
    test('capacidad 120 min y descanso 50 % de una hora → 30 min', () {
      final p = machineRestPolicy(machine(continueCapacity: 120, restPercentage: 50));
      expect(p.capacityMinutes, 120);
      expect(p.rest, const Duration(minutes: 30));
    });

    test('capacidad 0 → sin descanso automático', () {
      final p = machineRestPolicy(machine(continueCapacity: 0, restPercentage: 50));
      expect(p.capacityMinutes, 0);
      expect(p.rest, Duration.zero);
    });

    test('descanso 0 % → sin descanso automático (no una pausa de 1 min)', () {
      final p = machineRestPolicy(machine(continueCapacity: 120, restPercentage: 0));
      expect(p.capacityMinutes, 0);
      expect(p.rest, Duration.zero);
    });

    test('capacidad enorme ("no aplica") → sin descanso automático', () {
      final p = machineRestPolicy(machine(
          continueCapacity: maxContinuousCapacityMinutes, restPercentage: 50));
      expect(p.capacityMinutes, 0);
      expect(p.rest, Duration.zero);
    });
  });
}
// Two machines of a station must be told apart by more than their name.
import 'package:flutter_test/flutter_test.dart';
import 'package:production_planning/shared/machine_appearance.dart';

void main() {
  test('consecutive machines never share icon and color', () {
    for (var id = 1; id < 200; id++) {
      final a = machineAppearance(id);
      final b = machineAppearance(id + 1);
      expect(a.icon == b.icon && a.color == b.color, isFalse, reason: 'id $id');
    }
  });

  test('the first full palette of machines are all different', () {
    final seen = <String>{};
    for (var id = 1; id <= 8; id++) {
      final a = machineAppearance(id);
      seen.add('${a.icon.codePoint}-${a.color.toARGB32()}');
    }
    expect(seen.length, 8);
  });

  test('the same id always gives the same appearance', () {
    final a = machineAppearance(5);
    final b = machineAppearance(5);
    expect(a.icon, b.icon);
    expect(a.color, b.color);
    expect(machineAppearance(null).icon, machineAppearance(1).icon);
  });
}

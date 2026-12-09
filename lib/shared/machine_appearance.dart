// lib/shared/machine_appearance.dart
//
// Two machines must not look the same when only their name differs: each one
// gets its own icon and color, derived from its id so it is stable between
// sessions and travels with the workspace without extra data. Consecutive ids
// never repeat the same pair, and the pair also changes after a full cycle of
// the palette.
import 'package:flutter/material.dart';

class MachineAppearance {
  final IconData icon;
  final Color color;
  const MachineAppearance(this.icon, this.color);
}

const List<IconData> _icons = [
  Icons.precision_manufacturing,
  Icons.factory,
  Icons.hardware,
  Icons.memory,
  Icons.construction,
  Icons.engineering,
  Icons.handyman,
  Icons.settings,
];

final List<Color> _colors = [
  Colors.blue.shade700,
  Colors.teal.shade700,
  Colors.deepOrange.shade600,
  Colors.purple.shade600,
  Colors.green.shade700,
  Colors.pink.shade600,
  Colors.amber.shade800,
  Colors.indigo.shade600,
];

/// Number of distinct (icon, color) pairs before one repeats.
int get machineAppearanceCount => _icons.length * _colors.length;

/// Icon and color of the machine with [machineId] (null for a machine not
/// saved yet gets the first pair).
MachineAppearance machineAppearance(int? machineId) {
  final n = ((machineId ?? 1) - 1).abs();
  final icon = _icons[n % _icons.length];
  // Shifting the color by one each full icon cycle keeps the pair different
  // beyond the first eight machines.
  final color = _colors[(n + n ~/ _icons.length) % _colors.length];
  return MachineAppearance(icon, color);
}

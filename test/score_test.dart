import 'package:chesscam_recorder/src/score.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an exact game', () {
    final s = scoreMoves(textMoves('1. e4 e5 2. Nf3'), pgnMoves('[White "A"]\n\n1. e4 e5 2. Nf3 *'));
    expect(s.exact, isTrue);
    expect(s.correctPrefix, 3);
  });
  test('a missing and an invented move', () {
    final s = scoreMoves(['e4', 'e5', 'Nf3', 'Nc6', 'a3'], ['e4', 'e5', 'Nf3', 'd6', 'a3', 'h6']);
    expect([s.correctPrefix, s.missing, s.invented, s.exact], [3, 2, 1, false]);
  });
  test('check signs do not count', () {
    expect(scoreMoves(['Qh5'], ['Qh5+']).exact, isTrue);
  });
}

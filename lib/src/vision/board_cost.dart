import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';

import '../chess/moves.dart';
import '../constants.dart';

/// Keeps the average reading of the last second or so, and tells whether the board is still: no hand or piece moving.
/// Shared by the watches that compare the board with positions of the game.
class SteadyReading {
  List<List<double>>? _average;
  double? _lastTime;

  /// The average reading, once there is one.
  List<List<double>>? get average => _average;

  void reset() {
    _average = null;
    _lastTime = null;
  }

  /// Adds [update], read at [now] (ms). False while a hand or a piece is moving.
  bool update(List<List<double>> update, double now) {
    final elapsed = _lastTime == null ? 0.0 : math.max(now - _lastTime!, 0.0);
    _lastTime = now;
    final average = _average;
    if (average == null) {
      _average = [for (final row in update) [...row]];
      return false;
    }
    final share = 1 - math.exp(-elapsed / 1000);
    var moving = 0;
    for (var square = 0; square < 64; square++) {
      final before = occupancy(average[square]), seen = occupancy(update[square]);
      var apart = 0.0;
      for (var k = 0; k < 3; k++) {
        apart += (before[k] - seen[k]).abs();
      }
      if (apart > 1.2) moving++;
      for (var l = 0; l < numLabels; l++) {
        average[square][l] += share * (update[square][l] - average[square][l]);
      }
    }
    return moving <= 1;
  }
}

/// Black, white, empty
List<double> occupancy(List<double> reading) {
  var black = 0.0, white = 0.0;
  for (var l = 0; l < 6; l++) {
    black += reading[l];
    white += reading[l + 6];
  }
  return [black, white, reading[emptyLabel]];
}

/// What each label on each square costs, in negative log-probability: mostly its colour, as the model mistakes pieces
/// for one another.
List<List<double>> fitTable(List<List<double>> reading) => [
      for (final row in reading)
        () {
          final colours = occupancy(row);
          return [
            for (var l = 0; l < numLabels; l++)
              -math.log(math.max(l == emptyLabel ? row[l] : 0.2 * row[l] + 0.8 * colours[l < 6 ? 0 : 1], 0.02))
          ];
        }()
    ];

int labelAt(Position position, int square) {
  final piece = position.board.pieceAt(Square(square));
  return piece == null ? emptyLabel : pieceToLabel(piece);
}

/// How badly [position] fits the reading.
double positionCost(List<List<double>> fits, Position position) {
  var cost = 0.0;
  for (var square = 0; square < 64; square++) {
    cost += fits[square][labelAt(position, square)];
  }
  return cost;
}

/// How many squares of [position] clearly disagree with the reading.
int squaresOff(List<List<double>> fits, Position position) {
  var count = 0;
  for (var square = 0; square < 64; square++) {
    if (fits[square][labelAt(position, square)] > 1.2) count++;
  }
  return count;
}

/// The best fit of [position], of any legal move from it, or of any move and reply, each move costing [moveCost].
double bestLegalCost(List<List<double>> fits, Position position, double moveCost) {
  var best = positionCost(fits, position);
  for (final move in orderedLegalMoves(position)) {
    final after = position.playUnchecked(move);
    final single = positionCost(fits, after);
    best = math.min(best, single + moveCost);
    // A reply changes four squares at most, so it can't make up for more than that
    if (single - 16 > best) continue;
    for (final reply in orderedLegalMoves(after)) {
      best = math.min(best, positionCost(fits, after.playUnchecked(reply)) + 2 * moveCost);
    }
  }
  return best;
}

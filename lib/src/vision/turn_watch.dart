import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';

import '../chess/game_board.dart';
import '../chess/moves.dart';
import '../constants.dart';

/// A move made by the side whose turn it isn't. The game up to then is [moves].
class ExtraTurn {
  final String moves;
  final Side side;
  final String san;
  const ExtraTurn(this.moves, this.side, this.san);

  @override
  String toString() => '${side.name} $san';
}

/// How long the board must show a move out of turn (ms) before it is reported, and how long it must fit the game again.
const double _reportAfter = 1500;
const double _clearAfter = 500;

/// How often to look (ms), and how many moves back the game may have gone wrong.
const double _lookEvery = 400;
const int _back = 3;

/// What a move costs, what a move out of turn costs on top, and how much better than legal play it must fit, in
/// log-probability. Chosen on recorded games: the games known to be right stay right, and their real double moves show.
const double _moveCost = 1;
const double _extraCost = 2;
const double _clearGain = 3;

/// Watches for one side moving twice in a row. The tracker knows only legal games, so it would explain such a move by
/// one nobody made. This reports it instead, and the game is held at the position before it until the piece is put back
/// or the other side has moved too. Not in the TypeScript library.
class TurnWatch {
  List<List<double>>? _average;
  double? _lastTime;
  double _lastLook = double.negativeInfinity;
  ExtraTurn? _held;
  ExtraTurn? _candidate;
  double? _since;

  /// The move out of turn now on the board, if any.
  ExtraTurn? get extra => _held;

  void reset() {
    _average = null;
    _lastTime = null;
    _lastLook = double.negativeInfinity;
    _held = _candidate = null;
    _since = null;
  }

  /// [update] is a 64x13 state in square order, [now] its time in ms, [moves] the game as recorded. Returns [extra].
  ExtraTurn? update(List<List<double>> update, double now, String start, String moves) {
    if (!_steady(update, now) || now - _lastLook < _lookEvery) return _held;
    _lastLook = now;
    final fits = _fitTable(_average!);
    final held = _held;
    if (held != null) {
      final position = makeBoard(moves: held.moves, start: start).position;
      final legal = _bestLegal(fits, position);
      final (extra, _) = _bestExtra(fits, position);
      if (legal > extra + _extraCost) {
        _since = null;
      } else if (now - (_since ??= now) >= _clearAfter) {
        _held = _candidate = null;
        _since = null;
      }
      return _held;
    }

    final game = makeBoard(moves: moves, start: start);
    final current = game.position;
    if (_differs(fits, current) < 2) {
      _candidate = null;
      return null;
    }
    var legal = double.infinity;
    var best = double.infinity;
    ExtraTurn? found;
    for (var back = 0; back <= _back; back++) {
      final position = game.position;
      legal = math.min(legal, _bestLegal(fits, position) + _moveCost * back);
      final (cost, move) = _bestExtra(fits, position);
      if (move != null && cost + _extraCost < best) {
        best = cost + _extraCost;
        found = ExtraTurn(game.moves, position.turn.opposite, move.san);
      }
      if (game.history.isEmpty) break;
      game.undo();
    }
    // The game as recorded needs no further explanation
    legal = math.min(legal, _cost(fits, current));
    if (found == null || best > legal - _clearGain) {
      _candidate = null;
      return null;
    }
    if (_candidate?.moves != found.moves || _candidate?.san != found.san) {
      _candidate = found;
      _since = now;
    } else if (now - _since! >= _reportAfter) {
      _held = found;
      _since = null;
    }
    return _held;
  }

  // Keeps the average reading of the last second or so; false while a hand or a piece is moving
  bool _steady(List<List<double>> update, double now) {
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
      final before = _occupancy(average[square]), seen = _occupancy(update[square]);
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

  // Black, white, empty
  static List<double> _occupancy(List<double> reading) {
    var black = 0.0, white = 0.0;
    for (var l = 0; l < 6; l++) {
      black += reading[l];
      white += reading[l + 6];
    }
    return [black, white, reading[emptyLabel]];
  }

  // What each label on each square costs: mostly its colour, as the model mistakes pieces for one another
  static List<List<double>> _fitTable(List<List<double>> reading) => [
        for (final row in reading)
          () {
            final colours = _occupancy(row);
            return [
              for (var l = 0; l < numLabels; l++)
                -math.log(math.max(
                    l == emptyLabel ? row[l] : 0.2 * row[l] + 0.8 * colours[l < 6 ? 0 : 1], 0.02))
            ];
          }()
      ];

  static int _label(Position position, int square) {
    final piece = position.board.pieceAt(Square(square));
    return piece == null ? emptyLabel : pieceToLabel(piece);
  }

  static double _cost(List<List<double>> fits, Position position) {
    var cost = 0.0;
    for (var square = 0; square < 64; square++) {
      cost += fits[square][_label(position, square)];
    }
    return cost;
  }

  static int _differs(List<List<double>> fits, Position position) {
    var count = 0;
    for (var square = 0; square < 64; square++) {
      if (fits[square][_label(position, square)] > 1.2) count++;
    }
    return count;
  }

  // The best fit of the position, of any legal move from it, or of any move and reply
  static double _bestLegal(List<List<double>> fits, Position position) {
    var best = _cost(fits, position);
    for (final move in orderedLegalMoves(position)) {
      final after = position.playUnchecked(move);
      final single = _cost(fits, after);
      best = math.min(best, single + _moveCost);
      // A reply changes four squares at most, so it can't make up for more than that
      if (single - 16 > best) continue;
      for (final reply in orderedLegalMoves(after)) {
        best = math.min(best, _cost(fits, after.playUnchecked(reply)) + 2 * _moveCost);
      }
    }
    return best;
  }

  static (double, ExtraMove?) _bestExtra(List<List<double>> fits, Position position) {
    final base = _cost(fits, position);
    var best = double.infinity;
    ExtraMove? found;
    for (final move in getExtraMoves(position)) {
      var cost = base;
      for (final square in move.from) {
        cost += fits[square][emptyLabel] - fits[square][_label(position, square)];
      }
      for (var i = 0; i < move.to.length; i++) {
        cost += fits[move.to[i]][move.targets[i]] - fits[move.to[i]][_label(position, move.to[i])];
      }
      if (cost < best) {
        best = cost;
        found = move;
      }
    }
    return (best, found);
  }
}

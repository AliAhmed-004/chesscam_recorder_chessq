import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';

import '../chess/game_board.dart';
import '../chess/moves.dart';
import '../constants.dart';
import 'board_cost.dart';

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
  final SteadyReading _steady = SteadyReading();
  double _lastLook = double.negativeInfinity;
  ExtraTurn? _held;
  ExtraTurn? _candidate;
  double? _since;

  /// The move out of turn now on the board, if any.
  ExtraTurn? get extra => _held;

  void reset() {
    _steady.reset();
    _lastLook = double.negativeInfinity;
    _held = _candidate = null;
    _since = null;
  }

  /// [update] is a 64x13 state in square order, [now] its time in ms, [moves] the game as recorded. Returns [extra].
  ExtraTurn? update(List<List<double>> update, double now, String start, String moves) {
    if (!_steady.update(update, now) || now - _lastLook < _lookEvery) return _held;
    _lastLook = now;
    final fits = fitTable(_steady.average!);
    final held = _held;
    if (held != null) {
      final position = makeBoard(moves: held.moves, start: start).position;
      final legal = bestLegalCost(fits, position, _moveCost);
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
    if (squaresOff(fits, current) < 2) {
      _candidate = null;
      return null;
    }
    var legal = double.infinity;
    var best = double.infinity;
    ExtraTurn? found;
    for (var back = 0; back <= _back; back++) {
      final position = game.position;
      legal = math.min(legal, bestLegalCost(fits, position, _moveCost) + _moveCost * back);
      final (cost, move) = _bestExtra(fits, position);
      if (move != null && cost + _extraCost < best) {
        best = cost + _extraCost;
        found = ExtraTurn(game.moves, position.turn.opposite, move.san);
      }
      if (game.history.isEmpty) break;
      game.undo();
    }
    // The game as recorded needs no further explanation
    legal = math.min(legal, positionCost(fits, current));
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

  static (double, ExtraMove?) _bestExtra(List<List<double>> fits, Position position) {
    final base = positionCost(fits, position);
    var best = double.infinity;
    ExtraMove? found;
    for (final move in getExtraMoves(position)) {
      var cost = base;
      for (final square in move.from) {
        cost += fits[square][emptyLabel] - fits[square][labelAt(position, square)];
      }
      for (var i = 0; i < move.to.length; i++) {
        cost += fits[move.to[i]][move.targets[i]] - fits[move.to[i]][labelAt(position, move.to[i])];
      }
      if (cost < best) {
        best = cost;
        found = move;
      }
    }
    return (best, found);
  }
}

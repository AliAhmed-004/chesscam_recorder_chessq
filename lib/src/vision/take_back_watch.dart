import '../chess/game_board.dart';
import 'board_cost.dart';

/// How far back a take-back may go (half-moves). Going back one is a correction, which the tracker handles itself.
const int _fewest = 2;

/// How long the board must stay at the earlier position (ms) before the game goes back to it, and how often to look.
const double _confirmAfter = 3000;
const double _lookEvery = 400;

/// What a move costs, and how much better than the game as recorded, or one or two moves on from it, the earlier
/// position must fit, in log-probability.
const double _moveCost = 1;
const double _gain = 4;

/// The most squares of the earlier position that may disagree with the board.
const int _mostOff = 1;

/// Watches for moves taken back on the board: players agreeing to undo the last few moves and set the pieces back.
/// The tracker only goes forward, so it would explain the pieces going back by moves nobody made. When the board stays
/// at a position the game passed through two to six half-moves ago, and nothing legal from the game as recorded fits
/// it as well, this gives the game up to that position. Not in the TypeScript library.
class TakeBackWatch {
  /// How far back a take-back may go (half-moves).
  final int most;
  TakeBackWatch({this.most = 6});

  final SteadyReading _steady = SteadyReading();
  double _lastLook = double.negativeInfinity;
  String? _candidate;
  double? _since;

  /// Whether the board has been seen at an earlier position, not yet for long enough to go back.
  bool get pending => _candidate != null;

  void reset() {
    _steady.reset();
    _lastLook = double.negativeInfinity;
    _candidate = null;
    _since = null;
  }

  /// [update] is a 64x13 state in square order, [now] its time in ms, [moves] the game as recorded. Returns the moves of
  /// the game to go back to, once the board has stayed there long enough.
  String? update(List<List<double>> update, double now, String start, String moves) {
    if (!_steady.update(update, now) || now - _lastLook < _lookEvery) return null;
    _lastLook = now;
    final fits = fitTable(_steady.average!);
    final game = makeBoard(moves: moves, start: start);
    final current = game.position;
    if (game.history.length < _fewest || squaresOff(fits, current) < 2) return _clear();

    String? found;
    var best = double.infinity;
    for (var back = 1; back <= most && game.history.isNotEmpty; back++) {
      game.undo();
      if (back < _fewest) continue;
      final position = game.position;
      if (squaresOff(fits, position) > _mostOff) continue;
      final cost = positionCost(fits, position);
      if (cost < best) {
        best = cost;
        found = game.moves;
      }
    }
    if (found == null || best + _gain > bestLegalCost(fits, current, _moveCost)) return _clear();

    if (_candidate != found) {
      _candidate = found;
      _since = now;
      return null;
    }
    if (now - _since! < _confirmAfter) return null;
    _clear();
    return found;
  }

  String? _clear() {
    _candidate = null;
    _since = null;
    return null;
  }
}

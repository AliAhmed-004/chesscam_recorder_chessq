import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';

import '../chess/game_board.dart';
import '../chess/moves.dart';
import '../constants.dart';
import '../types.dart';
import 'bayesian_tracker.dart';

class BeamOptions {
  /// How many histories to keep.
  final int width;

  /// How far behind the best a history may fall before it is dropped, in log-probability.
  final double margin;

  /// Whether to look several moves ahead, and a few back, when a steady board keeps differing from the game, as after
  /// moves missed behind a hand. Not in the TypeScript library, so off by default.
  final bool catchUp;

  const BeamOptions({this.width = 8, this.margin = 60, this.catchUp = false});
}

/// Catching up: how long the board must read steadily and differ from the game (ms), on how many squares, how often to
/// look (ms), how many moves back and ahead, and how many positions to keep at each step.
const double _catchUpAfter = 2500;
const int _catchUpSquares = 2;
const double _catchUpEvery = 2000;
const int _catchUpBack = 3;
const int _catchUpAhead = 5;
const int _catchUpWidth = 60;

/// What a move costs, how much better than the game a line must fit, and than the next best line, in log-probability.
const double _catchUpMove = 2;
const double _catchUpGain = 5;
const double _catchUpClear = 2;

/// What the tracker shows: the whole game, and when each move was played (null for a provisional move or one from
/// before the tracker started).
class BeamMove {
  final GameBoard board;
  final List<double?> times;
  const BeamMove(this.board, this.times);
}

/// The parts of a game the tracker needs.
class TrackedGame {
  final String start;
  final String moves;
  final bool fromOpponent;
  const TrackedGame({required this.start, required this.moves, this.fromOpponent = false});
}

class _History {
  List<String> sans;
  List<double> times;
  final Position position;
  final List<MovesPair> movesPairs;
  final BayesianTracker tracker;
  double score;
  String? greedy;
  _History(this.sans, this.times, this.position, this.movesPairs, this.tracker, this.score, this.greedy);
}

/// Follows several ways the game may have gone at once, so a move played for good can still be taken back when later
/// frames fit a game without it better. A port of the TypeScript library's BeamTracker.
class BeamTracker {
  final BeamOptions _options;
  final BayesianOptions _trackerOptions;
  String _start = '';
  final List<String> _final = [];
  final List<double?> _finalTimes = [];
  List<_History>? _histories;
  String? _known;
  String _shown = '';
  final Map<String, List<MovesPair>> _pairs = {};
  // Catching up: the recent average reading, since when it has differed from the game, and when it was last tried
  List<List<double>>? _average;
  double? _lastTime;
  double? _differsSince;
  double _lastTry = double.negativeInfinity;

  /// How often the tracker has caught up, for tests and logs.
  int catchUps = 0;

  BeamTracker({BayesianOptions trackerOptions = const BayesianOptions(), BeamOptions options = const BeamOptions()})
      : _options = options,
        _trackerOptions = trackerOptions;

  /// How many histories are being followed.
  int get historyCount => _histories?.length ?? 0;

  /// [update] is a 64x13 state in square order, [now] its time in ms, [game] the game as it is now. Returns the game to
  /// show, if it changed.
  BeamMove? update(List<List<double>> update, double now, TrackedGame game) {
    var histories = _histories;
    if (histories == null || game.start != _start || game.moves != _known) {
      histories = _restart(game);
    }
    final next = <_History>[];
    for (final history in histories) {
      final move = history.tracker.update(update, now, TrackerGame(history.movesPairs, history.position));
      history.score += history.tracker.frameLogLikelihood;
      if (move == null) {
        next.add(history);
      } else if (move.greedy) {
        history.greedy = move.san;
        next.add(history);
      } else {
        final san = move.san!;
        final played = history.tracker.clone();
        final share = history.tracker.exclude(san);
        final parsed = history.position.parseSan(san);
        if (parsed == null) throw StateError('The tracker played $san, which is illegal here');
        final position = history.position.playUnchecked(parsed);
        next.add(_History([...history.sans, san], [...history.times, now], position, _movesPairs(position), played,
            history.score + math.log(share), null));
        if (share < 1) {
          history.score += math.log(1 - share);
          history.greedy = null;
          next.add(history);
        }
      }
    }
    var kept = _prune(next);
    _finalise(kept);
    if (_options.catchUp) kept = _catchUp(update, now, kept) ?? kept;
    _histories = kept;

    final best = kept[0];
    final sans = [..._final, ...best.sans, if (best.greedy != null) best.greedy!];
    final shown = sans.join(' ');
    if (shown == _shown) return null;
    _shown = shown;
    final board = GameBoard(_start);
    for (final san in sans) {
      board.playSan(san);
    }
    _known = board.moves;
    final times = <double?>[..._finalTimes, ...best.times, if (best.greedy != null) null];
    return BeamMove(board, times);
  }

  List<_History> _restart(TrackedGame game) {
    final board = makeBoard(moves: game.moves, start: game.start);
    _start = game.start;
    _final
      ..clear()
      ..addAll(board.history.map((e) => e.san));
    _finalTimes
      ..clear()
      ..addAll(_final.map((_) => null));
    _known = game.moves;
    _shown = _final.join(' ');
    final position = board.position;
    return [_History([], [], position, _movesPairs(position), BayesianTracker(_trackerOptions), 0, null)];
  }

  // How surely a reading shows [label]: mostly the label itself, partly its colour, as the model mistakes pieces
  static double _fits(List<double> reading, int label) {
    if (label == emptyLabel) return -math.log(math.max(reading[emptyLabel], 0.02));
    var colour = 0.0;
    final first = label < 6 ? 0 : 6;
    for (var l = first; l < first + 6; l++) {
      colour += reading[l];
    }
    return -math.log(math.max(0.5 * reading[label] + 0.5 * colour, 0.02));
  }

  static double _cost(List<List<double>> reading, Position position) {
    var cost = 0.0;
    for (var square = 0; square < 64; square++) {
      final piece = position.board.pieceAt(Square(square));
      cost += _fits(reading[square], piece == null ? emptyLabel : pieceToLabel(piece));
    }
    return cost;
  }

  List<_History>? _catchUp(List<List<double>> update, double now, List<_History> histories) {
    final elapsed = _lastTime == null ? 0.0 : now - _lastTime!;
    _lastTime = now;
    final average = _average;
    if (average == null) {
      _average = [for (final row in update) [...row]];
      return null;
    }
    // Squares this frame reads unlike the last second or so: a hand, or a move under way
    var unsteady = 0;
    final share = 1 - math.exp(-elapsed / 1000);
    for (var square = 0; square < 64; square++) {
      var apart = 0.0;
      for (var l = 0; l < numLabels; l++) {
        apart += (update[square][l] - average[square][l]).abs();
        average[square][l] += share * (update[square][l] - average[square][l]);
      }
      if (apart > 1.2) unsteady++;
    }
    final best = histories[0];
    var differs = 0;
    for (var square = 0; square < 64; square++) {
      final piece = best.position.board.pieceAt(Square(square));
      if (_fits(average[square], piece == null ? emptyLabel : pieceToLabel(piece)) > 1.2) differs++;
    }
    // A move being shown, waiting for its reply, explains what it changes
    if (unsteady > 1 || differs < _catchUpSquares + (best.greedy != null ? 2 : 0)) {
      _differsSince = null;
      return null;
    }
    _differsSince ??= now;
    if (now - _differsSince! < _catchUpAfter || now - _lastTry < _catchUpEvery) return null;
    _lastTry = now;

    final sans = [..._final, ...best.sans];
    final times = <double?>[..._finalTimes, ...best.times];
    final board = GameBoard(_start);
    final positions = [board.position];
    for (final san in sans) {
      board.playSan(san);
      positions.add(board.position);
    }
    final current = _cost(average, positions.last);
    final found = <String, (double, int, List<NormalMove>)>{};
    for (var back = 0; back <= math.min(_catchUpBack, sans.length); back++) {
      final from = sans.length - back;
      var line = [(positions[from], const <NormalMove>[], 0.0)];
      for (var ahead = 1; ahead <= _catchUpAhead; ahead++) {
        final next = <String, (Position, List<NormalMove>, double)>{};
        for (final (position, moves, _) in line) {
          for (final move in orderedLegalMoves(position)) {
            final after = position.playUnchecked(move);
            final key = positionKey(after);
            if (next.containsKey(key)) continue;
            next[key] = (after, [...moves, move], _cost(average, after));
          }
        }
        line = next.values.toList()..sort((a, b) => a.$3.compareTo(b.$3));
        if (line.length > _catchUpWidth) line = line.sublist(0, _catchUpWidth);
        for (final (position, moves, cost) in line.take(5)) {
          // Taking a move back costs as much as playing one
          final total = cost + _catchUpMove * (ahead + back);
          final key = positionKey(position);
          if (total < (found[key]?.$1 ?? double.infinity)) found[key] = (total, from, moves);
        }
      }
    }
    final ranked = found.values.toList()..sort((a, b) => a.$1.compareTo(b.$1));
    if (ranked.isEmpty || ranked[0].$1 > current - _catchUpGain) return null;
    if (ranked.length > 1 && ranked[1].$1 < ranked[0].$1 + _catchUpClear) return null;
    final (_, from, line) = ranked[0];
    final moves = <String>[];
    var position = positions[from];
    for (final move in line) {
      final (after, san) = position.makeSan(move);
      moves.add(san);
      position = after;
    }
    catchUps++;
    _differsSince = null;
    _final
      ..clear()
      ..addAll(sans.take(from))
      ..addAll(moves);
    _finalTimes
      ..clear()
      ..addAll(times.take(from))
      ..addAll(moves.map((_) => now));
    final after = GameBoard(_start);
    for (final san in _final) {
      after.playSan(san);
    }
    return [_History([], [], after.position, _movesPairs(after.position), BayesianTracker(_trackerOptions), 0, null)];
  }

  List<_History> _prune(List<_History> histories) {
    // A stable sort, as JavaScript's Array.prototype.sort is
    final indexed = histories.asMap().entries.toList()
      ..sort((a, b) {
        final c = b.value.score.compareTo(a.value.score);
        return c != 0 ? c : a.key.compareTo(b.key);
      });
    final sorted = indexed.map((e) => e.value).toList();
    final margin = _options.margin;
    final seen = <String>{};
    final kept = <_History>[];
    for (final history in sorted) {
      final key = positionKey(history.position);
      if (seen.contains(key) || history.score < sorted[0].score - margin) continue;
      seen.add(key);
      kept.add(history);
      if (kept.length == _options.width) break;
    }
    final best = kept[0].score;
    for (final h in kept) {
      h.score -= best;
    }
    return kept;
  }

  void _finalise(List<_History> histories) {
    var shared = 0;
    while (histories.every((h) => shared < h.sans.length && h.sans[shared] == histories[0].sans[shared])) {
      shared += 1;
    }
    if (shared == 0) return;
    _final.addAll(histories[0].sans.sublist(0, shared));
    _finalTimes.addAll(histories[0].times.sublist(0, shared));
    for (final h in histories) {
      h.sans = h.sans.sublist(shared);
      h.times = h.times.sublist(shared);
    }
  }

  List<MovesPair> _movesPairs(Position position) {
    final key = positionKey(position);
    var pairs = _pairs[key];
    if (pairs == null) {
      if (_pairs.length > 500) _pairs.clear();
      pairs = getMovesPairs(position);
      _pairs[key] = pairs;
    }
    return pairs;
  }
}

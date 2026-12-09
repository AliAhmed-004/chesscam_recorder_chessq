import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';

import '../chess/game_board.dart';
import '../chess/moves.dart';
import '../types.dart';
import 'bayesian_tracker.dart';

class BeamOptions {
  /// How many histories to keep.
  final int width;

  /// How far behind the best a history may fall before it is dropped, in log-probability.
  final double margin;

  const BeamOptions({this.width = 8, this.margin = 60});
}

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
    final kept = _prune(next);
    _finalise(kept);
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

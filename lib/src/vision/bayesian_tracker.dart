import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dartchess/dartchess.dart';

import '../constants.dart';
import '../types.dart';

/// A move to play. A greedy move is shown provisionally until its reply confirms it; a greedy move with a null san
/// retracts the one shown.
class TrackerMove {
  final String? san;
  final bool greedy;
  const TrackerMove(this.san, {required this.greedy});

  @override
  String toString() => 'TrackerMove($san, greedy: $greedy)';
}

class BayesianOptions {
  /// Chance that the game moves on by one more move, per [referenceInterval].
  final double moveChance;

  /// How sure the tracker must be of a move before showing it, and of a move with a reply before playing it for good.
  final double threshold;

  /// Chance that the model read a frame with the board turned half way round.
  final double flipChance;

  const BayesianOptions({this.moveChance = 0.01, this.threshold = 0.95, this.flipChance = 0.05});
}

/// The time between frames, in ms, that moveChance and frame evidence are given for (4 frames a second).
const double referenceInterval = 250;

/// The most a frame counts for, in ms, so one frame after a stall can't carry seconds of evidence.
const double maxInterval = 1000;

class _Hypothesis {
  final int first;
  final String? second;
  final int parent;
  final List<int> squares;
  final List<int> labels;
  const _Hypothesis(this.first, this.second, this.parent, this.squares, this.labels);
}

/// The game as the tracker sees it. [movesPairs] must be a new list for each new position: the tracker starts again
/// whenever the list changes (by identity).
class TrackerGame {
  final List<MovesPair> movesPairs;
  final Position position;
  const TrackerGame(this.movesPairs, this.position);
}

/// Keeps a probability for every way the game may have gone on since the last move played (no move, any legal move,
/// or any move and reply) and shows a move once its share passes the threshold. A port of the TypeScript library's
/// BayesianTracker; see bayesianTracker.ts there for the full reasoning.
class BayesianTracker {
  final BayesianOptions _options;
  List<MovesPair>? _movesPairs;
  List<_Hypothesis> _hypotheses = const [];
  List<int> _root = const [];
  List<String> _firsts = const [];
  Int32List _groups = Int32List(0);
  int _groupCount = 0;
  Int32List _replies = Int32List(0);
  Uint8List _ends = Uint8List(0);
  double _none = 1;
  Float64List _belief = Float64List(0);
  Float64List _next = Float64List(0);
  final Float64List _logs = Float64List(64 * numLabels);
  Float64List _evidence = Float64List(0);
  String? _played;
  String? _shown;
  double? _lastTime;
  double _frameLogLikelihood = 0;

  BayesianTracker([this._options = const BayesianOptions()]);

  /// How well the last frame fitted the game so far, comparable between trackers following different games.
  double get frameLogLikelihood => _frameLogLikelihood;

  BayesianTracker clone() {
    final c = BayesianTracker(_options);
    c._movesPairs = _movesPairs;
    c._hypotheses = _hypotheses;
    c._root = _root;
    c._firsts = _firsts;
    c._groups = _groups;
    c._groupCount = _groupCount;
    c._replies = _replies;
    c._ends = _ends;
    c._none = _none;
    c._belief = Float64List.fromList(_belief);
    c._next = Float64List(_next.length);
    c._evidence = Float64List(_evidence.length);
    c._played = _played;
    c._shown = _shown;
    c._lastTime = _lastTime;
    c._frameLogLikelihood = _frameLogLikelihood;
    return c;
  }

  /// Goes on as if [san] had not been played, returning the share it had.
  double exclude(String san) {
    var dropped = 0.0;
    for (var i = 0; i < _hypotheses.length; i++) {
      if (_firsts[_hypotheses[i].first] == san) {
        dropped += _belief[i];
        _belief[i] = 0;
      }
    }
    final kept = 1 - dropped;
    if (kept > 0) {
      _none /= kept;
      for (var i = 0; i < _belief.length; i++) {
        _belief[i] /= kept;
      }
    }
    _played = null;
    _shown = null;
    return dropped;
  }

  /// [update] is a 64x13 state in square order (a1..h8) for one frame, [now] its time in ms.
  TrackerMove? update(List<List<double>> update, double now, TrackerGame game) {
    final interval = _lastTime == null ? referenceInterval : math.min(math.max(now - _lastTime!, 0.0), maxInterval);
    _lastTime = now;
    if (!identical(game.movesPairs, _movesPairs)) {
      _start(game);
    } else if (_played != null) {
      return null;
    }
    final hypotheses = _hypotheses;
    final n = hypotheses.length;
    final threshold = _options.threshold;
    final flipChance = _options.flipChance;
    final steps = interval / referenceInterval;
    final moveChance = steps == 1 ? _options.moveChance : 1 - math.pow(1 - _options.moveChance, steps).toDouble();
    final belief = _belief;

    final next = _next;
    for (var i = 0; i < n; i++) {
      final h = hypotheses[i];
      if (h.second == null) {
        final onward = _replies[i] > 0 ? moveChance : 0.0;
        next[i] = belief[i] * (1 - onward) + _none * moveChance / _firsts.length;
      } else {
        next[i] = belief[i] + belief[h.parent] * moveChance / _replies[h.parent];
      }
    }
    var none = _none * (1 - moveChance);

    final logs = _logs;
    frameLogs(update, logs);
    final root = _root;
    var upright = 0.0;
    var turned = 0.0;
    for (var square = 0; square < 64; square++) {
      upright += logs[square * numLabels + root[square]];
      if (flipChance > 0) turned += logs[(63 - square) * numLabels + root[square]];
    }
    final uprightPrior = math.log(1 - flipChance);
    final turnedPrior = math.log(flipChance);
    final unchanged = flipChance > 0 ? mix(uprightPrior + upright, turnedPrior + turned) : upright;
    _frameLogLikelihood = steps * unchanged;
    if (n == 0) return null;
    final evidence = _evidence;
    var top = 0.0;
    for (var i = 0; i < n; i++) {
      final squares = hypotheses[i].squares;
      final labels = hypotheses[i].labels;
      var sum = 0.0;
      var turnedSum = 0.0;
      for (var k = 0; k < squares.length; k++) {
        final square = squares[k];
        sum += logs[square * numLabels + labels[k]] - logs[square * numLabels + root[square]];
        turnedSum += logs[(63 - square) * numLabels + labels[k]] - logs[(63 - square) * numLabels + root[square]];
      }
      if (flipChance > 0) {
        sum = mix(uprightPrior + upright + sum, turnedPrior + turned + turnedSum) - unchanged;
      }
      evidence[i] = steps * sum;
      if (evidence[i] > top) top = evidence[i];
    }
    var total = none * math.exp(-top);
    for (var i = 0; i < n; i++) {
      next[i] *= math.exp(evidence[i] - top);
      total += next[i];
    }
    _frameLogLikelihood += top + math.log(total);
    none = none * math.exp(-top) / total;
    for (var i = 0; i < n; i++) {
      next[i] /= total;
    }
    _none = none;
    _belief = next;
    _next = belief;

    final groups = _groups;
    final shares = Float64List(_firsts.length);
    final groupShares = Float64List(_groupCount);
    final replied = Float64List(_groupCount);
    for (var i = 0; i < n; i++) {
      final first = hypotheses[i].first;
      shares[first] += next[i];
      groupShares[groups[first]] += next[i];
      if (hypotheses[i].second != null) replied[groups[first]] += next[i];
    }
    final best = _largest(replied);
    if (replied[best] > threshold) {
      _played = _firsts[_pick(best, shares)];
      _shown = null;
      return TrackerMove(_played, greedy: false);
    }
    final shownGroup = _largest(groupShares);
    if (groupShares[shownGroup] > threshold) {
      final first = _pick(shownGroup, shares);
      final shown = _firsts[first];
      if (_ends[first] == 1) {
        _played = shown;
        _shown = null;
        return TrackerMove(shown, greedy: false);
      }
      if (shown != _shown) {
        _shown = shown;
        return TrackerMove(shown, greedy: true);
      }
    } else if (_shown != null) {
      _shown = null;
      return const TrackerMove(null, greedy: true);
    }
    return null;
  }

  int _pick(int group, Float64List shares) {
    var best = -1;
    for (var first = 0; first < shares.length; first++) {
      if (_groups[first] == group && (best == -1 || shares[first] > shares[best])) best = first;
    }
    return best;
  }

  void _start(TrackerGame game) {
    final played = _played;
    final old = _hypotheses;
    final oldFirsts = _firsts;
    final oldBelief = _belief;
    _movesPairs = game.movesPairs;
    _played = null;
    _shown = null;
    _root = List.generate(64, (square) {
      final piece = game.position.board.pieceAt(Square(square));
      return piece == null ? emptyLabel : pieceToLabel(piece);
    });

    final hypotheses = <_Hypothesis>[];
    final firsts = <String>[];
    final singles = <String, int>{};
    final ucis = <String>[];
    for (final pair in game.movesPairs) {
      final m1 = pair.move1;
      if (!singles.containsKey(m1.uci)) {
        singles[m1.uci] = hypotheses.length;
        hypotheses.add(_Hypothesis(firsts.length, null, -1, [...m1.from, ...m1.to],
            [...m1.from.map((_) => emptyLabel), ...m1.targets]));
        firsts.add(m1.san);
        ucis.add(m1.uci);
      }
      final move2 = pair.move2;
      final moves = pair.moves;
      if (move2 != null && moves != null) {
        final parent = singles[m1.uci]!;
        hypotheses.add(_Hypothesis(hypotheses[parent].first, move2.uci, parent, [...moves.from, ...moves.to],
            [...moves.from.map((_) => emptyLabel), ...moves.targets]));
      }
    }
    _hypotheses = hypotheses;
    _firsts = firsts;
    final groupOf = <String, int>{};
    _groups = Int32List.fromList(ucis.map((uci) => groupOf.putIfAbsent(uci.substring(0, 4), () => groupOf.length)).toList());
    _groupCount = groupOf.length;
    _replies = Int32List(hypotheses.length);
    for (final h in hypotheses) {
      if (h.second != null) _replies[h.parent] += 1;
    }
    _ends = Uint8List.fromList(ucis.map((uci) => _replies[singles[uci]!] == 0 ? 1 : 0).toList());
    _belief = Float64List(hypotheses.length);
    _next = Float64List(hypotheses.length);
    _evidence = Float64List(hypotheses.length);
    _none = 1;
    if (played == null) return;
    var none = 0.0;
    for (var i = 0; i < old.length; i++) {
      final h = old[i];
      if (oldFirsts[h.first] != played) continue;
      if (h.second == null) {
        none += oldBelief[i];
      } else {
        final single = singles[h.second];
        if (single != null) _belief[single] += oldBelief[i];
      }
    }
    var total = none;
    for (final b in _belief) {
      total += b;
    }
    if (total > 0) {
      _none = none / total;
      for (var i = 0; i < _belief.length; i++) {
        _belief[i] /= total;
      }
    }
  }
}

const double _logFloor = 1e-6;

/// Each square's log-probability of each label in one frame, into [logs].
void frameLogs(List<List<double>> update, Float64List logs) {
  for (var square = 0; square < 64; square++) {
    final row = square * numLabels;
    final u = update[square];
    for (var label = 0; label < numLabels; label++) {
      logs[row + label] = math.log(math.max(u[label], _logFloor));
    }
  }
}

/// log(e^a + e^b), without overflow.
double mix(double a, double b) {
  final top = math.max(a, b);
  return top == double.negativeInfinity ? top : top + math.log(math.exp(a - top) + math.exp(b - top));
}

int _largest(Float64List values) {
  var best = 0;
  for (var i = 1; i < values.length; i++) {
    if (values[i] > values[best]) best = i;
  }
  return best;
}

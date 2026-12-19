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

  /// Whether to learn how each square reads while nothing moves on it, so a piece the model keeps misreading counts as
  /// still there, and a move must change how its squares read. Not in the TypeScript library, so off by default.
  final bool learn;

  /// Chance that a move still waiting for its reply is corrected to another of the same piece, per [referenceInterval],
  /// so a player can fix a slip on the board. Only the same piece: letting any move be undone made the tracker drop
  /// right moves when a player touched another piece out of turn. Not in the TypeScript library, so 0 by default.
  final double takeBackChance;

  /// Chance that a move still waiting for its reply is taken back altogether, per [referenceInterval], so another piece
  /// can be moved instead. Only in a frame that shows every square of the move as it was before: otherwise a piece
  /// touched out of turn made the tracker drop the right move. Not in the TypeScript library, so 0 by default.
  final double undoChance;

  /// Chance that the model takes a piece for another of its colour, whatever its own certainty says, so a steady misread
  /// doesn't outweigh everything else on the board. Not in the TypeScript library, so 0 by default.
  final double mistakeChance;

  const BayesianOptions(
      {this.moveChance = 0.01, this.threshold = 0.95, this.flipChance = 0.05, this.learn = false, this.takeBackChance = 0, this.undoChance = 0, this.mistakeChance = 0});
}

/// The time between frames, in ms, that moveChance and frame evidence are given for (4 frames a second).
const double referenceInterval = 250;

/// The most a frame counts for, in ms, so one frame after a stall can't carry seconds of evidence.
const double maxInterval = 1000;

/// Learning: how many frames (of [referenceInterval]) a square's usual reading takes to count for half, and how many it
/// averages over at most, so it follows slow changes of light and angle.
const double _learnHalf = 8;
const double _learnSpan = 80;

/// How sure to be that nothing moved on a square to learn from a frame, and how like its usual reading it must be.
const double _learnStill = 0.98;
const double _learnAlike = 0.6;

/// How much of a reading must agree with the game on there being a piece and its colour, to start learning a square.
const double _learnAgree = 0.5;

/// The most a usual reading counts for: short of certain, so a clear reading of a change still wins.
const double _learnTrust = 0.9;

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
  // Each first move's origin square, and how many first moves start on each square
  List<int> _origins = const [];
  List<int> _originMoves = const [];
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

  // With [BayesianOptions.learn]: each square's usual reading since its piece last changed, the frames behind it, and
  // this frame's log-probability that the square is as it was
  late final Float64List _usual = Float64List(_options.learn ? 64 * numLabels : 0);
  late final Float64List _seen = Float64List(_options.learn ? 64 : 0);
  final Float64List _same = Float64List(64);

  BayesianTracker([this._options = const BayesianOptions()]);

  /// How well the last frame fitted the game so far, comparable between trackers following different games.
  double get frameLogLikelihood => _frameLogLikelihood;

  BayesianTracker clone() {
    final c = BayesianTracker(_options);
    c._movesPairs = _movesPairs;
    c._hypotheses = _hypotheses;
    c._root = _root;
    c._firsts = _firsts;
    c._origins = _origins;
    c._originMoves = _originMoves;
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
    if (_options.learn) {
      c._usual.setAll(0, _usual);
      c._seen.setAll(0, _seen);
    }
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
    final takeBack = _options.takeBackChance == 0 ? 0.0 : 1 - math.pow(1 - _options.takeBackChance, steps).toDouble();
    final undo = _options.undoChance == 0 ? 0.0 : 1 - math.pow(1 - _options.undoChance, steps).toDouble();
    var undone = 0.0;
    final restored = {
      if (undo > 0)
        for (var square = 0; square < 64; square++)
          if (_agrees(update[square], _root[square])) square
    };
    final belief = _belief;
    // The belief in moves now being corrected, by the square their piece came from
    final corrected = Float64List(takeBack == 0 ? 0 : 64);
    if (takeBack > 0) {
      for (var i = 0; i < n; i++) {
        if (hypotheses[i].second == null) corrected[_origins[hypotheses[i].first]] += belief[i] * takeBack;
      }
    }

    final next = _next;
    for (var i = 0; i < n; i++) {
      final h = hypotheses[i];
      if (h.second == null) {
        final onward = _replies[i] > 0 ? moveChance : 0.0;
        final back = undo > 0 && h.squares.every(restored.contains) ? undo : 0.0;
        undone += belief[i] * back;
        next[i] = belief[i] * (1 - onward - takeBack - back) + _none * moveChance / _firsts.length;
        if (takeBack > 0) {
          final origin = _origins[h.first];
          next[i] += corrected[origin] / _originMoves[origin];
        }
      } else {
        next[i] = belief[i] + belief[h.parent] * moveChance / _replies[h.parent];
      }
    }
    var none = _none * (1 - moveChance) + undone;

    final logs = _logs;
    frameLogs(update, logs, mistakeChance: _options.mistakeChance);
    final root = _root;
    final same = _same;
    for (var square = 0; square < 64; square++) {
      same[square] = logs[square * numLabels + root[square]];
    }
    if (_options.learn) _compareWithUsual(update);
    var upright = 0.0;
    var turned = 0.0;
    for (var square = 0; square < 64; square++) {
      upright += same[square];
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
        sum += logs[square * numLabels + labels[k]] - same[square];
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
    if (_options.learn) _learnUsual(update, steps);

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

  /// How alike two readings of a square are, from 0 to 1 (the Bhattacharyya coefficient).
  double _likeness(List<double> reading, int square) {
    var sum = 0.0;
    for (var label = 0; label < numLabels; label++) {
      sum += math.sqrt(math.max(reading[label], 0) * _usual[square * numLabels + label]);
    }
    return math.min(sum, 1);
  }

  /// Raises the chance that a square is as it was when it reads as it usually does, whatever the model calls it.
  void _compareWithUsual(List<List<double>> update) {
    for (var square = 0; square < 64; square++) {
      final seen = _seen[square];
      if (seen == 0) continue;
      final alike = _likeness(update[square], square);
      final p = _learnTrust * seen / (seen + _learnHalf) * alike * alike * alike * alike;
      if (p > _logFloor) _same[square] = math.max(_same[square], math.log(p));
    }
  }

  /// Whether a reading agrees with a label on whether there is a piece and of which colour. The model often mistakes one
  /// piece for another, which is worth learning; a square that disagrees on more than that more likely means the game is
  /// wrong, and learning it would hide that.
  bool _agrees(List<double> reading, int label) {
    if (label == emptyLabel) return reading[emptyLabel] >= _learnAgree;
    final first = label < 6 ? 0 : 6;
    var sum = 0.0;
    for (var l = first; l < first + 6; l++) {
      sum += reading[l];
    }
    return sum >= _learnAgree;
  }

  /// Learns from the squares nothing seems to have moved on. A square that suddenly reads otherwise isn't learnt from,
  /// so a move that is slow to be recognised, or a hand, doesn't become its usual reading.
  void _learnUsual(List<List<double>> update, double steps) {
    final moved = Float64List(64);
    for (var i = 0; i < _hypotheses.length; i++) {
      final b = _belief[i];
      if (b < 1e-9) continue;
      for (final square in _hypotheses[i].squares) {
        moved[square] += b;
      }
    }
    for (var square = 0; square < 64; square++) {
      if (moved[square] > 1 - _learnStill) continue;
      final seen = _seen[square];
      if (seen >= _learnHalf ? _likeness(update[square], square) < _learnAlike : !_agrees(update[square], _root[square])) {
        continue;
      }
      final share = steps / (math.min(seen, _learnSpan) + steps);
      if (steps <= 0) continue;
      for (var label = 0; label < numLabels; label++) {
        final k = square * numLabels + label;
        _usual[k] += share * (update[square][label] - _usual[k]);
      }
      _seen[square] = seen + steps;
    }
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
    final oldRoot = _root;
    _root = List.generate(64, (square) {
      final piece = game.position.board.pieceAt(Square(square));
      return piece == null ? emptyLabel : pieceToLabel(piece);
    });

    if (_options.learn) {
      for (var square = 0; square < 64; square++) {
        if (oldRoot.isEmpty || oldRoot[square] != _root[square]) _seen[square] = 0;
      }
    }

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
    _origins = [for (final uci in ucis) Square.fromName(uci.substring(0, 2))];
    _originMoves = List.filled(64, 0);
    for (final origin in _origins) {
      _originMoves[origin]++;
    }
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
void frameLogs(List<List<double>> update, Float64List logs, {double mistakeChance = 0}) {
  for (var square = 0; square < 64; square++) {
    final row = square * numLabels;
    final u = update[square];
    for (var label = 0; label < numLabels; label++) {
      logs[row + label] = math.log(math.max(u[label], _logFloor));
    }
    if (mistakeChance == 0) continue;
    for (var first = 0; first < 12; first += 6) {
      var colour = 0.0;
      for (var label = first; label < first + 6; label++) {
        colour += u[label];
      }
      for (var label = first; label < first + 6; label++) {
        final p = (1 - mistakeChance) * u[label] + mistakeChance * colour;
        logs[row + label] = math.log(math.max(p, _logFloor));
      }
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

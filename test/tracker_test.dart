import 'package:chesscam_recorder/src/chess/moves.dart';
import 'package:chesscam_recorder/src/constants.dart';
import 'package:chesscam_recorder/src/vision/bayesian_tracker.dart';
import 'package:chesscam_recorder/src/vision/beam_tracker.dart';
import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';

import 'golden.dart';

List<List<double>> toFrame(dynamic f) =>
    (f as List).map((row) => (row as List).map((v) => (v as num).toDouble()).toList()).toList();

void main() {
  final replays = golden('replays') as List;

  test('BayesianTracker matches step by step', () {
    final steps = golden('bayesian') as List;
    final frames = (replays[0]['frames'] as List).map(toFrame).toList();
    final t = BayesianTracker();
    final pos = Chess.fromSetup(Setup.parseFen(startFen));
    final game = TrackerGame(getMovesPairs(pos), pos);
    for (var i = 0; i < steps.length; i++) {
      final m = t.update(frames[i], 250.0 * i, game);
      final e = steps[i] as List;
      expect(t.frameLogLikelihood, closeTo((e[0] as num).toDouble(), 1e-9), reason: 'frame $i');
      if (e[1] == null) {
        expect(m, isNull, reason: 'frame $i');
      } else {
        expect(m?.san, e[1]['san'], reason: 'frame $i');
        expect(m?.greedy, e[1]['greedy'], reason: 'frame $i');
      }
    }
  });

  for (var g = 0; g < replays.length; g++) {
    test('BeamTracker replay $g shows the same games at the same frames', () {
      final r = replays[g];
      final frames = (r['frames'] as List).map(toFrame).toList();
      final fps = (r['fps'] as num).toDouble();
      final expected = r['shown'] as List;
      final tracker = BeamTracker();
      var game = const TrackedGame(start: startFen, moves: '');
      final shown = <List<dynamic>>[];
      for (var i = 0; i < frames.length; i++) {
        final move = tracker.update(frames[i], 1000 * i / fps + (i % 3) * 7, game);
        if (move != null) {
          game = TrackedGame(start: startFen, moves: move.board.moves);
          shown.add([i, move.board.moves, move.times]);
        }
      }
      expect(shown.length, expected.length);
      for (var k = 0; k < shown.length; k++) {
        final e = expected[k] as List;
        expect(shown[k][0], e[0], reason: 'update $k');
        expect(shown[k][1], e[1], reason: 'update $k');
        final times = (e[2] as List).map((t) => (t as num?)?.toDouble()).toList();
        expect(shown[k][2], times, reason: 'update $k');
      }
      expect(game.moves, r['final']);
    });
  }
}

// Compares the tracker with and without learning and catching up on game logs. "off" is how many squares are read
// confidently but differ from the game shown, for each fifth of the game: lower is better, though it can't prove a game right.
// Usage: dart run tool/compare_trackers.dart <log file>...
import 'dart:io';

import 'package:dartchess/dartchess.dart' hide File;
import 'package:chesscam_recorder/src/chess/game_board.dart';
import 'package:chesscam_recorder/src/constants.dart';
import 'package:chesscam_recorder/src/flutter/game_log.dart';
import 'package:chesscam_recorder/src/vision/bayesian_tracker.dart';
import 'package:chesscam_recorder/src/vision/beam_tracker.dart';
import 'package:chesscam_recorder/src/vision/detection.dart';

List<int> labelsOf(String fen) {
  final b = Board.parseFen(fen.split(' ').first);
  return List.generate(64, (i) {
    final p = b.pieceAt(Square(i));
    return p == null ? 12 : pieceToLabel(p);
  });
}

void main(List<String> a) {
  for (final p in a) {
    final fr = readGameLog(File(p).readAsBytesSync()).whereType<LogFrame>().where((f) => f.used).toList();
    if (fr.length < 200) continue;
    print('== ${p.split('/').last} ${fr.length}');
    for (final (learn, catchUp) in [(false, false), (true, false), (false, true), (true, true)]) {
      final t = BeamTracker(
        trackerOptions: BayesianOptions(learn: learn),
        options: BeamOptions(catchUp: catchUp),
      );
      var g = const TrackedGame(start: startFen, moves: '');
      var n = 0;
      final sw = Stopwatch()..start();
      var slowest = 0;
      // Squares whose occupancy or colour is read confidently but differs from the game shown, averaged over fifths
      final off = List.filled(5, 0.0), cnt = List.filled(5, 0);
      var k = 0;
      List<int> lab = labelsOf(makeBoard(moves: '', start: startFen).fen);
      for (final f in fr) {
        final q = (k++ * 5) ~/ fr.length;
        final u = toUpdate(f.probs);
        cnt[q]++;
        for (var i = 0; i < 64; i++) {
          double b = 0, w = 0;
          for (var l = 0; l < 6; l++) {
            b += u[i][l];
            w += u[i][l + 6];
          }
          final e = u[i][12];
          final c = b > .8
              ? 0
              : w > .8
              ? 1
              : e > .8
              ? 2
              : -1;
          final want = lab[i] == 12
              ? 2
              : lab[i] < 6
              ? 0
              : 1;
          if (c >= 0 && c != want) off[q]++;
        }
        final before = sw.elapsedMilliseconds;
        final s = t.update(toUpdate(f.probs), f.clock, g);
        slowest = slowest > sw.elapsedMilliseconds - before ? slowest : sw.elapsedMilliseconds - before;
        if (s != null) {
          n++;
          g = TrackedGame(start: startFen, moves: s.board.moves);
          lab = labelsOf(s.board.fen);
        }
      }
      print(
        '${learn ? "learn" : "-"} ${catchUp ? "catch:${t.catchUps}" : "-"} updates=$n off=${[for (var i = 0; i < 5; i++) (off[i] / cnt[i]).toStringAsFixed(1)].join('/')} ${(sw.elapsedMilliseconds / fr.length).toStringAsFixed(1)}ms (slowest $slowest) ${g.moves}',
      );
    }
  }
}

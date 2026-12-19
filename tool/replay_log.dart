// Replays a game log from the app (GameLog) through the tracker, and shows where the model's reading and the
// recorded game part ways. Usage: dart run tool/replay_log.dart <log file> [--every N] [--truth game.pgn]
// [--take-back chance] [--turns] [--tolerant]
// With --truth, scores the replay and the app's own Move List against the moves really played.
import 'dart:io';

import 'package:chesscam_recorder/src/chess/game_board.dart';
import 'package:chesscam_recorder/src/constants.dart';
import 'package:chesscam_recorder/src/flutter/game_log.dart';
import 'package:chesscam_recorder/src/score.dart';
import 'package:chesscam_recorder/src/vision/bayesian_tracker.dart';
import 'package:chesscam_recorder/src/vision/beam_tracker.dart';
import 'package:chesscam_recorder/src/vision/detection.dart';
import 'package:chesscam_recorder/src/vision/fit_watch.dart';
import 'package:chesscam_recorder/src/vision/turn_watch.dart';

String boardOnly(String fen) => fen.split(' ').first;

// Squares where two FEN boards differ, by name
List<String> diff(String a, String b) {
  List<String> expand(String board) => board
      .split('/')
      .map((r) => r.replaceAllMapped(RegExp(r'\d'), (m) => '.' * int.parse(m[0]!)))
      .join()
      .split('');
  final x = expand(a), y = expand(b);
  final out = <String>[];
  for (var i = 0; i < 64; i++) {
    if (x[i] != y[i]) out.add('${'abcdefgh'[i % 8]}${8 - i ~/ 8}:${y[i]}→${x[i]}');
  }
  return out;
}

void main(List<String> args) {
  final records = readGameLog(File(args[0]).readAsBytesSync());
  final everyIndex = args.indexOf('--every');
  final every = everyIndex >= 0 ? int.parse(args[everyIndex + 1]) : 20;
  final frames = records.whereType<LogFrame>().toList();
  final games = records.whereType<LogGame>().toList();
  stdout.writeln('${frames.length} reads (${frames.where((f) => f.used).length} used), ${games.length} game updates');
  if (frames.isNotEmpty) {
    final secs = (frames.last.clock - frames.first.clock) / 1000;
    stdout.writeln('${secs.toStringAsFixed(0)} s, ${(frames.length / secs).toStringAsFixed(1)} reads/s');
  }

  final takeBackIndex = args.indexOf('--take-back');
  final takeBack = takeBackIndex >= 0 ? double.parse(args[takeBackIndex + 1]) : 0.0;
  // --turns watches for one side moving twice in a row, as the app does
  final watch = args.contains('--turns') ? TurnWatch() : null;
  // --take-back covers both ways to correct a move, as in the app
  // --tolerant allows for the model's mistakes, as the app does
  final tolerant = args.contains('--tolerant');
  final fits = FitWatch();
  var left = 0;
  BeamTracker newTracker() => BeamTracker(
      trackerOptions: BayesianOptions(takeBackChance: takeBack, undoChance: takeBack, mistakeChance: tolerant ? 0.1 : 0));
  var game = const TrackedGame(start: startFen, moves: '');
  var tracker = newTracker();
  var n = 0;
  for (final f in frames) {
    if (!f.used) continue;
    if (tolerant && f.sigma != null && fits.off(f.sigma!)) {
      left++;
      continue;
    }
    final before = watch?.extra;
    final extra = watch?.update(toUpdate(f.probs), f.clock, startFen, game.moves);
    if (extra != null) {
      if (before == null) {
        game = TrackedGame(start: startFen, moves: extra.moves);
        stdout.writeln('[${(f.clock / 1000).toStringAsFixed(1)}s] OUT OF TURN: $extra');
      }
      continue;
    } else if (before != null) {
      stdout.writeln('[${(f.clock / 1000).toStringAsFixed(1)}s] in order again');
      tracker = newTracker();
    }
    final shown = tracker.update(toUpdate(f.probs), f.clock, game);
    if (shown != null) {
      game = TrackedGame(start: startFen, moves: shown.board.moves);
      stdout.writeln('[${(f.clock / 1000).toStringAsFixed(1)}s] ${shown.board.moves.split(' ').reversed.take(3).toList().reversed.join(' ')}');
    }
    if (n++ % every == 0) {
      final seen = argmaxBoard(f.probs);
      final expected = boardOnly(makeBoard(moves: game.moves, start: startFen).fen);
      final d = diff(seen, expected);
      stdout.writeln('   ${(f.clock / 1000).toStringAsFixed(1)}s model differs from game on ${d.length} squares'
          '${d.isEmpty ? '' : ': ${d.take(8).join(' ')}'} · beam ${tracker.historyCount}'
          '${f.sigma == null ? '' : ' · fit ${f.inliers}/64 σ${f.sigma!.toStringAsFixed(2)}'}');
    }
  }
  if (tolerant) stdout.writeln('$left reads left out for their fit');
  stdout.writeln('\nFinal: ${game.moves}');
  if (games.isNotEmpty) stdout.writeln('App:   ${games.last.moves}');

  final truthIndex = args.indexOf('--truth');
  if (truthIndex < 0) return;
  final played = pgnMoves(File(args[truthIndex + 1]).readAsStringSync());
  void report(String name, String moves) {
    final recorded = textMoves(moves);
    final s = scoreMoves(recorded, played);
    final n = s.correctPrefix;
    stdout.writeln('$name: ${s.exact ? 'EXACT' : 'WRONG'} · ${s.recorded} half-moves recorded of ${s.played} played · '
        '${s.missing} missing · ${s.invented} invented'
        '${s.exact ? '' : ' · first difference at half-move ${n + 1}: '
            'recorded ${n < recorded.length ? recorded[n] : 'nothing'}, played ${n < played.length ? played[n] : 'nothing'}'}');
  }

  stdout.writeln();
  report('Replay', game.moves);
  if (games.isNotEmpty) report('App', games.last.moves);
}

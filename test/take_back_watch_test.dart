import 'package:chesscam_recorder/chesscam_recorder.dart';
import 'package:chesscam_recorder/src/chess/game_board.dart';
import 'package:chesscam_recorder/src/constants.dart';
import 'package:chesscam_recorder/src/vision/take_back_watch.dart';
import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';

import 'recorder_test.dart' show FakeDetector, blankFrame;

/// A clear read of the position after [moves], with some squares changed.
List<List<double>> read(String moves, [Map<String, String> changed = const {}]) {
  final board = Board.parseFen(makeBoard(moves: moves, start: startFen).fen.split(' ').first);
  return List.generate(64, (square) {
    final piece = board.pieceAt(Square(square));
    final change = changed[Square(square).name];
    final label = change != null ? labels.indexOf(change) : (piece == null ? emptyLabel : pieceToLabel(piece));
    return [for (var l = 0; l < numLabels; l++) l == label ? 0.94 : 0.005];
  });
}

/// Shows [board] for [ms] against the game [moves], 4 reads a second. Returns what the watch gave back, if anything.
String? show(TakeBackWatch watch, List<List<double>> board, String moves, double ms, List<double> now) {
  String? back;
  for (var t = 0.0; t < ms; t += 250) {
    back ??= watch.update(board, now[0] += 250, startFen, moves);
  }
  return back;
}

void main() {
  const game = 'e4 e5 Nf3 Nc6 Bc4 Bc5 c3 Nf6';

  test('moves taken back on the board give the game back to before them', () {
    for (final (earlier, back) in [('e4 e5 Nf3 Nc6 Bc4 Bc5', 2), ('e4 e5 Nf3 Nc6', 4)]) {
      final watch = TakeBackWatch();
      final now = [0.0];
      expect(show(watch, read(game), game, 2000, now), isNull);
      expect(show(watch, read(earlier), game, 5000, now), makeBoard(moves: earlier, start: startFen).moves,
          reason: '$back half-moves back');
    }
  });

  test('the earlier position must stay a while', () {
    final watch = TakeBackWatch();
    final now = [0.0];
    show(watch, read(game), game, 2000, now);
    expect(show(watch, read('e4 e5 Nf3 Nc6'), game, 2000, now), isNull);
    expect(show(watch, read(game), game, 5000, now), isNull);
  });

  test('a position the game comes back to by legal moves is not a take-back', () {
    // The knights go out and come home again: the board is as it was four half-moves ago, and the game is right
    const out = 'e4 e5 Nf3 Nf6 Ng1 Ng8';
    final watch = TakeBackWatch();
    final now = [0.0];
    expect(show(watch, read(out), out, 8000, now), isNull);
  });

  test('a misread square or two does not make a take-back', () {
    final watch = TakeBackWatch();
    final now = [0.0];
    expect(show(watch, read(game, {'f6': '.', 'c5': 'p'}), game, 8000, now), isNull);
  });

  test('one move back is left to the tracker', () {
    final watch = TakeBackWatch();
    final now = [0.0];
    expect(show(watch, read('e4 e5 Nf3 Nc6 Bc4 Bc5 c3'), game, 8000, now), isNull);
  });

  recorderTests();
}

/// Plays [reads] through a recorder that watches for take-backs and moves out of turn, 4 reads a second.
Future<(ChessRecorder, List<String>)> play(List<List<List<double>>> reads) async {
  var clock = 0.0;
  final backs = <String>[];
  final recorder = ChessRecorder(
      detector: FakeDetector(reads),
      clock: () => clock,
      corrections: true,
      tolerant: true,
      watchTurns: true,
      watchTakeBacks: true,
      onTakeBack: (game) => backs.add(game.moves));
  recorder.start();
  for (var i = 0; i < reads.length; i++) {
    await recorder.readFrame(blankFrame(64, 48));
    clock += 250;
  }
  return (recorder, backs);
}

List<List<List<double>>> moves(List<String> games, {int each = 12}) =>
    [for (final g in games) ...List.filled(each, read(g))];

void recorderTests() {
  final opening = moves(['', 'e4', 'e4 e5', 'e4 e5 Nf3', 'e4 e5 Nf3 Nc6', 'e4 e5 Nf3 Nc6 Bc4', 'e4 e5 Nf3 Nc6 Bc4 Bc5']);

  test('the recorder goes back with the board when a capture is taken back, and records the moves played instead',
      () async {
    final (r, backs) = await play([
      ...moves(['', 'e4', 'e4 d5', 'e4 d5 exd5', 'e4 d5 exd5 Qxd5']),
      // Both moves are taken back, the captured pawn put back, and the game goes on differently
      ...moves(['e4 d5'], each: 24),
      ...moves(['e4 d5 e5', 'e4 d5 e5 c5']),
    ]);
    expect(backs, ['1. e4 d5']);
    expect(r.game.moves, '1. e4 d5 2. e5 c5');
  });

  test('a take-back the tracker can explain by moves leaves the board right', () async {
    // The bishops go home: legal moves, so the tracker records them, and the position stays right
    final (r, _) = await play([...opening, ...moves(['e4 e5 Nf3 Nc6'], each: 24), ...moves(['e4 e5 Nf3 Nc6 Bb5'])]);
    expect(makeBoard(moves: r.game.moves, start: startFen).fen.split(' ').first,
        makeBoard(moves: 'e4 e5 Nf3 Nc6 Bb5', start: startFen).fen.split(' ').first);
  });

  test('without take-backs the game stays as played', () async {
    final (r, backs) = await play(opening);
    expect(backs, isEmpty);
    expect(r.game.moves, '1. e4 e5 2. Nf3 Nc6 3. Bc4 Bc5');
  });
}

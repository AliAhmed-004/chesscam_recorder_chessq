import 'package:chesscam_recorder/src/chess/game_board.dart';
import 'package:chesscam_recorder/src/constants.dart';
import 'package:chesscam_recorder/src/vision/bayesian_tracker.dart';
import 'package:chesscam_recorder/src/vision/beam_tracker.dart';
import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';

/// A clear reading of the board after [moves], with [changed] squares showing another label instead.
List<List<double>> read(String moves, [Map<String, String> changed = const {}]) {
  final board = makeBoard(moves: moves, start: startFen).position.board;
  return [
    for (var s = 0; s < 64; s++)
      () {
        final piece = board.pieceAt(Square(s));
        final other = changed[Square(s).name];
        final label = other != null ? labels.indexOf(other) : (piece == null ? emptyLabel : pieceToLabel(piece));
        return [for (var l = 0; l < numLabels; l++) l == label ? 0.94 : 0.005];
      }()
  ];
}

String follow(List<List<List<double>>> boards, {double undoChance = 1e-5}) {
  final tracker = BeamTracker(
      trackerOptions: BayesianOptions(takeBackChance: 1e-5, undoChance: undoChance, mistakeChance: 0.1));
  var game = const TrackedGame(start: startFen, moves: '');
  var now = 0.0;
  for (final board in boards) {
    for (var i = 0; i < 12; i++) {
      final shown = tracker.update(board, now += 300, game);
      if (shown != null) game = TrackedGame(start: startFen, moves: shown.board.moves);
    }
  }
  return game.moves;
}

void main() {
  final slip = [
    read(''), read('e4'), read('e4 e5'), read('e4 e5 Nf3'),
    // The knight goes back, and the other one moves
    read('e4 e5'), read('e4 e5 Nc3'), read('e4 e5 Nc3 Nf6'), read('e4 e5 Nc3 Nf6 Nf3'),
  ];

  test('a piece put back gives way to another', () {
    expect(follow(slip), '1. e4 e5 2. Nc3 Nf6 3. Nf3');
    expect(follow(slip, undoChance: 0), isNot('1. e4 e5 2. Nc3 Nf6 3. Nf3'));
  });

  test('a piece put back with nothing moved since leaves the game before it', () {
    expect(follow(slip.sublist(0, 5)), '1. e4 e5');
  });

  test('a move stands while another piece of its side is off its square', () {
    // Black answered with the knight, then lifts the queen's pawn out of turn and puts it back
    const game = 'e4 e5 Nf3 Nc6';
    expect(
        follow([
          read(''), read('e4'), read('e4 e5'), read('e4 e5 Nf3'), read(game),
          read(game, {'d7': '.', 'd6': 'p'}), read(game),
        ]),
        '1. e4 e5 2. Nf3 Nc6');
  });
}

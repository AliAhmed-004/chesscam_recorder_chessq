import 'package:chesscam_recorder/src/chess/game_board.dart';
import 'package:chesscam_recorder/src/constants.dart';
import 'package:chesscam_recorder/src/vision/bayesian_tracker.dart';
import 'package:chesscam_recorder/src/vision/beam_tracker.dart';
import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';

/// Plays reads of positions into a tracker at 5 a second.
class _Player {
  final BeamTracker tracker;
  TrackedGame game = const TrackedGame(start: startFen, moves: '');
  double clock = 0;
  _Player({bool learn = false, bool catchUp = false, double takeBack = 0})
      : tracker = BeamTracker(
            trackerOptions: BayesianOptions(learn: learn, takeBackChance: takeBack), options: BeamOptions(catchUp: catchUp));

  /// [misread] gives, for some squares, what the model says instead: label to probability.
  void see(String moves, int reads, {Map<String, Map<String, double>> misread = const {}}) {
    final board = Board.parseFen(makeBoard(moves: moves, start: startFen).fen.split(' ').first);
    final update = List.generate(64, (square) {
      final piece = board.pieceAt(Square(square));
      final label = piece == null ? emptyLabel : pieceToLabel(piece);
      final wrong = misread[Square(square).name];
      return [
        for (var l = 0; l < numLabels; l++)
          wrong != null ? (wrong[labels[l]] ?? 0.005) : (l == label ? 0.94 : 0.005)
      ];
    });
    for (var i = 0; i < reads; i++) {
      final shown = tracker.update(update, clock += 200, game);
      if (shown != null) game = TrackedGame(start: startFen, moves: shown.board.moves);
    }
  }

  List<String> get sans => [for (final e in makeBoard(moves: game.moves, start: startFen).history) e.san];
}

void main() {
  // Black plays Qd6, leaves it there, then moves the queen on to e7
  const opening = 'e4 e5 Nf3 d6 d4 Bg4 dxe5 Bxf3 Qxf3 dxe5 Bc4 Nf6 Qb3';
  List<String> slip(double takeBack) {
    final p = _Player(takeBack: takeBack);
    final moves = opening.split(' ');
    p.see('', 10);
    for (var i = 1; i <= moves.length; i++) {
      p.see(moves.take(i).join(' '), 15);
    }
    p.see('$opening Qd6', 60);
    expect(p.sans.last, 'Qd6');
    p.see('$opening Qe7', 15);
    p.see('$opening Qe7 Nc3', 15);
    p.see('$opening Qe7 Nc3 c6', 15);
    return p.sans;
  }

  test('a slip corrected with the same piece replaces the move', () {
    expect(slip(1e-5), [...opening.split(' '), 'Qe7', 'Nc3', 'c6']);
    expect(slip(0), isNot([...opening.split(' '), 'Qe7', 'Nc3', 'c6']));
  });

  test('corrections leave a move alone when another piece is moved out of turn and put back', () {
    final p = _Player(takeBack: 1e-5);
    p.see('', 10);
    p.see('e4', 60);
    // White's knight comes out as well, without a move by Black, and goes back
    final both = {'g1': {'.': 0.94}, 'f3': {'N': 0.94}};
    p.see('e4', 8, misread: both);
    p.see('e4', 20);
    p.see('e4 e5', 15);
    p.see('e4 e5 Nc3', 15);
    expect(p.sans, ['e4', 'e5', 'Nc3']);
  });

  for (final (learn, catchUp) in [(false, false), (true, false), (false, true), (true, true)]) {
    test('a clean game is exact (learn $learn, catch up $catchUp)', () {
      final p = _Player(learn: learn, catchUp: catchUp);
      const moves = ['e4', 'Nf6', 'e5', 'd5', 'exd6', 'Qxd6', 'Nc3', 'Nc6', 'd4', 'Bg4', 'Be2', 'Bxe2', 'Ngxe2', 'O-O-O'];
      p.see('', 10);
      for (var i = 1; i <= moves.length; i++) {
        p.see(moves.take(i).join(' '), 15);
      }
      expect(p.sans, moves);
      expect(p.tracker.catchUps, 0);
    });
  }

  test('learning: a piece that slowly comes to be read as another stays, and can still move', () {
    final p = _Player(learn: true);
    p.see('', 10);
    p.see('d4', 15);
    p.see('d4 d5', 15);
    p.see('d4 d5 Bf4', 15);
    for (final pawn in [0.2, 0.4, 0.6, 0.8]) {
      p.see('d4 d5 Bf4 Nf6', 40, misread: {
        'f4': {'B': 0.9 - pawn, 'P': pawn}
      });
    }
    expect(p.sans, ['d4', 'd5', 'Bf4', 'Nf6']);
    p.see('d4 d5 Bf4 Nf6 Bg5', 15);
    expect(p.sans, ['d4', 'd5', 'Bf4', 'Nf6', 'Bg5']);
  });

  test('catching up finds four moves made unseen', () {
    const before = 'e4 e5 Nf3 Nc6', after = 'e4 e5 Nf3 Nc6 Bb5 a6 Bxc6 dxc6';
    final p = _Player(learn: true, catchUp: true);
    p.see('', 10);
    for (var i = 1; i <= 4; i++) {
      p.see(before.split(' ').take(i).join(' '), 15);
    }
    p.see(after, 60);
    final got = makeBoard(moves: p.game.moves, start: startFen).fen.split(' ').first;
    expect(got, makeBoard(moves: after, start: startFen).fen.split(' ').first);
  });
}

import 'package:chesscam_recorder/src/chess/game_board.dart';
import 'package:chesscam_recorder/src/chess/moves.dart';
import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';

import 'golden.dart';

void main() {
  group('getMovesPairs matches the TypeScript library', () {
    for (final entry in golden('moves_pairs') as List) {
      final fen = entry['fen'] as String;
      test(fen, () {
        final pairs = getMovesPairs(Chess.fromSetup(Setup.parseFen(fen)));
        final expected = entry['pairs'] as List;
        expect(pairs.length, expected.length);
        for (var i = 0; i < pairs.length; i++) {
          final p = pairs[i];
          final e = expected[i] as List;
          final reason = 'pair $i: $e';
          expect(p.move1.san, e[0], reason: reason);
          expect(p.move1.uci, e[1], reason: reason);
          expect(p.move1.from, ints(e[2]), reason: reason);
          expect(p.move1.to, ints(e[3]), reason: reason);
          expect(p.move1.targets, ints(e[4]), reason: reason);
          expect(p.move2?.uci, e[5], reason: reason);
          expect(p.moves?.from, e[6] == null ? null : ints(e[6]), reason: reason);
          expect(p.moves?.to, e[7] == null ? null : ints(e[7]), reason: reason);
          expect(p.moves?.targets, e[8] == null ? null : ints(e[8]), reason: reason);
        }
      });
    }
  });

  group('GameBoard', () {
    test('plays and numbers SAN, castling as the king two squares', () {
      final board = makeBoard(moves: '1. e4 e5 2. Nf3 Nc6 3. Bc4 Bc5 4. O-O Nf6', start: startFenForTest);
      expect(board.history.length, 8);
      expect(board.history[6].move.uci, 'e1g1');
      expect(board.moves, '1. e4 e5 2. Nf3 Nc6 3. Bc4 Bc5 4. O-O Nf6');
      expect(board.position.board.pieceAt(Square.f1)?.role, Role.rook);
      board.undo();
      expect(board.moves, '1. e4 e5 2. Nf3 Nc6 3. Bc4 Bc5 4. O-O');
      expect(board.playUci('e1g1'), isNull);
      expect(board.playUci('f6f5'), isNull);
      expect(board.playUci('g8f6')?.uci, 'g8f6');
      expect(board.lastMove, 'g8f6');
    });

    test('numbers a game starting with black to move', () {
      final board = makeBoard(moves: 'e5 Nf3', start: 'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1');
      expect(board.moves, '1... e5 2. Nf3');
    });
  });
}

const startFenForTest = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';

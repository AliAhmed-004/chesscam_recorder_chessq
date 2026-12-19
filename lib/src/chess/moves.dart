import 'package:dartchess/dartchess.dart';

import '../constants.dart';
import '../types.dart';

const List<Role> _promotions = [Role.queen, Role.rook, Role.bishop, Role.knight];

/// Every legal move in the order the original library makes them: by the square each is from, then the square it goes
/// to (castling sorting as the rook's square, but played as the king's two-square move), promotions queen first. The
/// tracker breaks ties by this order, so it must match for the Dart port to make the same choices.
List<NormalMove> orderedLegalMoves(Position pos) {
  final legal = pos.legalMoves;
  final ours = pos.board.bySide(pos.turn);
  final moves = <NormalMove>[];
  for (var from = 0; from < 64; from++) {
    final dests = legal[Square(from)];
    if (dests == null || dests.isEmpty) continue;
    final piece = pos.board.pieceAt(Square(from))!;
    final entries = <(int, int)>[];
    final seen = <int>{};
    for (final to in dests.squares) {
      if (piece.role == Role.king && ours.has(to)) {
        // dartchess gives castling as the king taking its own rook
        final kingTo = to > from ? from + 2 : from - 2;
        if (seen.add(kingTo)) entries.add((kingTo, to));
      } else if (seen.add(to)) {
        entries.add((to, to));
      }
    }
    entries.sort((a, b) => a.$2.compareTo(b.$2));
    final lastRank = pos.turn == Side.white ? 7 : 0;
    for (final (to, _) in entries) {
      if (piece.role == Role.pawn && to ~/ 8 == lastRank) {
        for (final promotion in _promotions) {
          moves.add(NormalMove(from: Square(from), to: Square(to), promotion: promotion));
        }
      } else {
        moves.add(NormalMove(from: Square(from), to: Square(to)));
      }
    }
  }
  return moves;
}

/// UCI with castling as the king's two-square move, e.g. e1g1.
String makeUci(NormalMove move) => move.uci;

/// The position's FEN without the move counters, which differ between move orders that reach it.
String positionKey(Position pos) => pos.fen.split(' ').take(4).join(' ');

const Map<int, List<int>> _castling = {
  6: [7, 5, 11], // g1: rook h1 -> f1, R
  2: [0, 3, 11], // c1: rook a1 -> d1, R
  62: [63, 61, 5], // g8: rook h8 -> f8, r
  58: [56, 59, 5], // c8: rook a8 -> d8, r
};

MovesData _getData(Position pos, NormalMove move) {
  final from = <int>[move.from];
  final to = <int>[move.to];
  final piece = pos.board.pieceAt(move.from);
  final targetRole = move.promotion ?? piece?.role ?? Role.pawn;
  final targets = <int>[pieceToLabel(Piece(color: pos.turn, role: targetRole))];
  if (piece?.role == Role.king && (move.to - move.from).abs() == 2) {
    final c = _castling[move.to];
    if (c != null) {
      from.add(c[0]);
      to.add(c[1]);
      targets.add(c[2]);
    }
  } else if (piece?.role == Role.pawn &&
      move.to != move.from &&
      pos.board.pieceAt(move.to) == null &&
      move.from % 8 != move.to % 8) {
    // En passant: the captured pawn's square empties too
    from.add(move.to % 8 + (move.from ~/ 8) * 8);
  }
  return MovesData(move.uci, from, to, targets);
}

SquaresData _combine(MovesData m1, MovesData m2) {
  final bad = {...m2.from, ...m2.to};
  final from1 = m1.from.where((x) => !bad.contains(x)).toList();
  final to1 = <int>[];
  final targets1 = <int>[];
  for (var i = 0; i < m1.to.length; i++) {
    if (bad.contains(m1.to[i])) continue;
    to1.add(m1.to[i]);
    targets1.add(m1.targets[i]);
  }
  return SquaresData([...from1, ...m2.from], [...to1, ...m2.to], [...targets1, ...m2.targets]);
}

/// Every legal move and every reply to it, with the squares each changes.
List<MovesPair> getMovesPairs(Position pos) {
  final pairs = <MovesPair>[];
  for (final move1 in orderedLegalMoves(pos)) {
    final d = _getData(pos, move1);
    final (pos2, san) = pos.makeSan(move1);
    final first = FirstMove(san, d.uci, d.from, d.to, d.targets);
    var done = true;
    for (final move2 in orderedLegalMoves(pos2)) {
      final d2 = _getData(pos2, move2);
      pairs.add(MovesPair(first, d2, _combine(first, d2)));
      done = false;
    }
    if (done) pairs.add(MovesPair(first, null, null));
  }
  return pairs;
}

/// A move by the side that has just moved, though it is the other side's turn.
class ExtraMove extends MovesData {
  final String san;
  const ExtraMove(this.san, super.uci, super.from, super.to, super.targets);
}

/// The moves the side that has just moved could make if it moved again.
List<ExtraMove> getExtraMoves(Position pos) {
  final again = pos.copyWith(turn: pos.turn.opposite, epSquare: null);
  return [
    for (final move in orderedLegalMoves(again))
      if (again.board.pieceAt(move.to)?.role != Role.king) _extra(again, move)
  ];
}

ExtraMove _extra(Position again, NormalMove move) {
  final d = _getData(again, move);
  final san = again.makeSan(move).$2.replaceAll(RegExp('[+#]'), '');
  return ExtraMove(san, d.uci, d.from, d.to, d.targets);
}

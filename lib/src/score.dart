import 'package:dartchess/dartchess.dart';

import 'chess/game_board.dart';
import 'constants.dart';

/// How a recorded Move List compares with the moves really played.
class Score {
  /// Half-moves recorded, and really played.
  final int recorded, played;

  /// Half-moves right before the first difference.
  final int correctPrefix;

  /// Half-moves played that the recording lacks, and recorded that were never played (a wrong move is one of each).
  final int missing, invented;
  const Score(this.recorded, this.played, this.correctPrefix, this.missing, this.invented);

  bool get exact => missing == 0 && invented == 0;
}

/// The half-moves of a PGN's main line.
List<String> pgnMoves(String pgn) {
  final game = PgnGame.parsePgn(pgn);
  return [for (final node in game.moves.mainline()) node.san];
}

/// The half-moves of a game's move text, as the recorder gives it.
List<String> textMoves(String moves, [String start = startFen]) =>
    [for (final e in makeBoard(moves: moves, start: start).history) e.san];

Score scoreMoves(List<String> recorded, List<String> played) {
  // Check and mate signs depend on the position, not the move, so they don't count
  List<String> plain(List<String> l) => [for (final s in l) s.replaceAll(RegExp(r'[+#!?]'), '')];
  final a = plain(recorded), b = plain(played);
  var prefix = 0;
  while (prefix < a.length && prefix < b.length && a[prefix] == b[prefix]) {
    prefix++;
  }
  // Longest common subsequence
  var row = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    final next = List<int>.filled(b.length + 1, 0);
    for (var j = 1; j <= b.length; j++) {
      next[j] = a[i - 1] == b[j - 1] ? row[j - 1] + 1 : (row[j] > next[j - 1] ? row[j] : next[j - 1]);
    }
    row = next;
  }
  final common = row[b.length];
  return Score(a.length, b.length, prefix, b.length - common, a.length - common);
}

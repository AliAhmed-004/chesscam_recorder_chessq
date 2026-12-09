import 'package:dartchess/dartchess.dart';

import 'moves.dart';

class HistoryEntry {
  final NormalMove move;
  final String san;
  const HistoryEntry(this.move, this.san);
}

/// Splits numbered SAN (or PGN move text) into SAN moves.
List<String> parseMoveText(String text) {
  var stripped = text.replaceAll(RegExp(r'\{[^}]*\}'), ' ').replaceAll(RegExp(r';[^\n]*'), ' ');
  var previous = '';
  while (previous != stripped) {
    previous = stripped;
    stripped = stripped.replaceAll(RegExp(r'\([^()]*\)'), ' ');
  }
  final sans = <String>[];
  for (final token in stripped.split(RegExp(r'\s+'))) {
    final move = token.replaceFirst(RegExp(r'^\d+\.+'), '');
    if (move.isEmpty || RegExp(r'^\$\d+$').hasMatch(move) || const ['*', '1-0', '0-1', '1/2-1/2'].contains(move)) {
      continue;
    }
    sans.add(move);
  }
  return sans;
}

/// A game from its start position, keeping the moves played so they can be numbered and undone.
class GameBoard {
  final String start;
  final List<HistoryEntry> history = [];
  Position _position;

  GameBoard(this.start) : _position = Chess.fromSetup(Setup.parseFen(start));

  Position get position => _position;
  String get fen => _position.fen;

  /// The last move in UCI, or "" before any move.
  String get lastMove => history.isEmpty ? '' : history.last.move.uci;

  /// Numbered SAN from the start position, e.g. "1... e5 2. Nf3".
  String get moves {
    Position pos = Chess.fromSetup(Setup.parseFen(start));
    final buf = StringBuffer();
    for (var i = 0; i < history.length; i++) {
      if (pos.turn == Side.white) {
        buf.write('${pos.fullmoves}. ');
      } else if (i == 0) {
        buf.write('${pos.fullmoves}... ');
      }
      buf.write('${history[i].san} ');
      pos = pos.playUnchecked(history[i].move);
    }
    return buf.toString().trim();
  }

  /// Plays a SAN move; returns it, or null if it is not legal here.
  NormalMove? playSan(String san) {
    final parsed = _position.parseSan(san);
    if (parsed is! NormalMove) return null;
    final move = _normalise(parsed);
    if (move == null) return null;
    return _play(move, san);
  }

  /// Plays a UCI move (castling as the king's two-square move); null if illegal.
  NormalMove? playUci(String uci) {
    final parsed = Move.parse(uci);
    if (parsed is! NormalMove) return null;
    final move = _normalise(parsed);
    if (move == null) return null;
    return _play(move, _position.makeSan(move).$2);
  }

  void undo() {
    if (history.isEmpty) return;
    history.removeLast();
    _position = Chess.fromSetup(Setup.parseFen(start));
    for (final e in history) {
      _position = _position.playUnchecked(e.move);
    }
  }

  // The legal move in the library's form (castling as the king's two-square move), or null
  NormalMove? _normalise(NormalMove move) {
    for (final legal in orderedLegalMoves(_position)) {
      if (legal.from == move.from && legal.promotion == move.promotion) {
        if (legal.to == move.to) return legal;
        // dartchess parses castling SAN as the king taking its own rook
        final piece = _position.board.pieceAt(move.from);
        if (piece?.role == Role.king &&
            _position.board.bySide(_position.turn).has(move.to) &&
            (legal.to - legal.from).abs() == 2 &&
            (move.to > move.from) == (legal.to > legal.from)) {
          return legal;
        }
      }
    }
    return null;
  }

  NormalMove _play(NormalMove move, String san) {
    history.add(HistoryEntry(move, san));
    _position = _position.playUnchecked(move);
    return move;
  }
}

/// The board for a game's start position and moves (numbered SAN).
GameBoard makeBoard({required String moves, required String start}) {
  final board = GameBoard(start);
  for (final san in parseMoveText(moves)) {
    board.playSan(san);
  }
  return board;
}

/// The SAN of each move as played, re-derived from the position (normalises e.g. check marks).
String sanOf(Position pos, NormalMove move) => pos.makeSan(move).$2;

/// Key for grouping identical positions.
String keyOf(Position pos) => positionKey(pos);

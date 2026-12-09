/// A region of the frame, in frame pixels.
class Roi {
  final double x, y, width, height;
  const Roi(this.x, this.y, this.width, this.height);

  @override
  String toString() => 'Roi($x, $y, $width, $height)';

  @override
  bool operator ==(Object other) =>
      other is Roi && other.x == x && other.y == y && other.width == width && other.height == height;

  @override
  int get hashCode => Object.hash(x, y, width, height);
}

/// A board corner, clockwise from the region's top left.
enum CornerName { a8, h8, h1, a1 }

/// The squares a move (or a move and its reply) changes, and the label each ends with.
class SquaresData {
  final List<int> from, to, targets;
  const SquaresData(this.from, this.to, this.targets);
}

/// One move: its UCI (castling as the king's two-square move) and its squares.
class MovesData extends SquaresData {
  final String uci;
  const MovesData(this.uci, super.from, super.to, super.targets);
}

/// A first move (with SAN), and possibly a reply with what the two change together.
class FirstMove extends MovesData {
  final String san;
  const FirstMove(this.san, super.uci, super.from, super.to, super.targets);
}

class MovesPair {
  final FirstMove move1;
  final MovesData? move2;
  final SquaresData? moves;
  const MovesPair(this.move1, this.move2, this.moves);
}

/// A recorded game.
class Game {
  /// The position after the moves, as FEN.
  final String fen;

  /// Numbered SAN from the start position, e.g. "1. e4 e5 2. Nf3".
  final String moves;

  /// The start position, as FEN.
  final String start;

  /// The last move in UCI, or "" before any move.
  final String lastMove;

  /// Whether the last move came from outside the board (e.g. setGame), not from the camera.
  final bool fromOpponent;

  /// For a timed game, the ms since recording started at each move; otherwise empty.
  final List<double> times;

  const Game({
    required this.fen,
    required this.moves,
    required this.start,
    this.lastMove = '',
    this.fromOpponent = false,
    this.times = const [],
  });

  Game copyWith({String? fen, String? moves, String? start, String? lastMove, bool? fromOpponent, List<double>? times}) =>
      Game(
        fen: fen ?? this.fen,
        moves: moves ?? this.moves,
        start: start ?? this.start,
        lastMove: lastMove ?? this.lastMove,
        fromOpponent: fromOpponent ?? this.fromOpponent,
        times: times ?? this.times,
      );

  @override
  String toString() => 'Game($moves)';
}

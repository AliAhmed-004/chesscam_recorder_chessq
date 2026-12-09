import 'package:dartchess/dartchess.dart';

/// The standard start position.
const String startFen = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';

/// The model's input is a square crop of this many pixels on a side.
const int modelSize = 320;

/// The tracker's labels: black pieces, white pieces, then the empty square.
const List<String> labels = ['b', 'k', 'n', 'p', 'q', 'r', 'B', 'K', 'N', 'P', 'Q', 'R', '.'];
const int numLabels = 13;
const int emptyLabel = 12;

const List<Role> _pieceRoles = [Role.bishop, Role.king, Role.knight, Role.pawn, Role.queen, Role.rook];

/// The tracker label of a piece.
int pieceToLabel(Piece piece) => (piece.color == Side.white ? 6 : 0) + _pieceRoles.indexOf(piece.role);

/// The tracker label of each label symbol.
final Map<String, int> labelMap = {for (var i = 0; i < labels.length; i++) labels[i]: i};

/// The model's classes, in its output order.
const List<String> classSymbols = ['.', 'P', 'N', 'B', 'R', 'Q', 'K', 'p', 'n', 'b', 'r', 'q', 'k'];

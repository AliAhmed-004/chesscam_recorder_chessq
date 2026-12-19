import 'package:chesscam_recorder/chesscam_recorder.dart';
import 'package:chesscam_recorder/src/constants.dart';
import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';

import 'recorder_test.dart' show FakeDetector, blankFrame;

/// A clear read of a position, as the model gives it, with some squares changed.
List<List<double>> read(String moves, [Map<String, String> changed = const {}]) {
  final board = Board.parseFen(makeBoard(moves: moves, start: startFen).fen.split(' ').first);
  return List.generate(64, (square) {
    final piece = board.pieceAt(Square(square));
    final change = changed[Square(square).name];
    final label = change != null ? labels.indexOf(change) : (piece == null ? emptyLabel : pieceToLabel(piece));
    return [for (var l = 0; l < numLabels; l++) l == label ? 0.94 : 0.005];
  });
}

/// Reads well only with the picture turned [right]; other ways the pieces are lost, at random.
class TurningDetector implements Detector {
  final int right;
  List<List<double>> board;
  int reads = 0;
  TurningDetector(this.right, this.board);
  @override
  bool get locates => true;
  @override
  double lastMs = 1;
  @override
  Future<Detection> detect(CameraFrame frame, Roi? roi, {int turns = 0}) async {
    const fit = BoardFit([[4, 4], [44, 4], [44, 44], [4, 44]], 64, 0.1);
    if (turns == right) return Detection(board, null, fit);
    final lost = (reads++ * 7) % 16;
    return Detection([
      for (var s = 0; s < 64; s++)
        s % 16 == lost || s % 16 == (lost + 5) % 16 ? read('e4 e5')[32] : board[s]
    ], null, fit);
  }

  @override
  void close() {}
}

void main() {
  for (final old in [
    'e4 e5 Nf3 Nc6 Bc4 Nf6 d3 d6 Nc3 Be7 O-O O-O Bg5 Bg4 h3 Bxf3 Qxf3',
    'e4 d5 exd5 Qxd5 Nc3 Qa5 a3 Nc6 b4 Qd5 Nxd5',
  ]) test('the turns stay put until the pieces are set up, then are right ($old)', () async {
    var now = 0.0;
    final detector = TurningDetector(3, read(old));
    final r = ChessRecorder(
        detector: detector, roi: const Roi(0, 0, 48, 48), clock: () => now, upright: true, waitForStart: true);
    r.setRoi(const Roi(0, 0, 48, 48));
    r.start();
    final seen = <int>{};
    for (var i = 0; i < 200; i++) {
      await r.readFrame(blankFrame(64, 48));
      now += 250;
      seen.add(r.turns);
    }
    expect(seen, {0});
    expect(r.waiting, isTrue);
    detector.board = read('');
    for (var i = 0; i < 60; i++) {
      await r.readFrame(blankFrame(64, 48));
      now += 250;
    }
    expect(r.waiting, isFalse);
    expect(r.turns, 3);
  });

  late double clock;
  late List<ExtraTurn?> extras;
  late List<List<int>?> waits;

  Future<ChessRecorder> play(List<List<List<double>>> reads, {bool wait = false}) async {
    clock = 0;
    extras = [];
    waits = [];
    final recorder = ChessRecorder(
        detector: FakeDetector(reads),
        clock: () => clock,
        watchTurns: true,
        waitForStart: wait,
        onExtraTurn: extras.add,
        onWaiting: waits.add);
    recorder.start();
    for (var i = 0; i < reads.length; i++) {
      await recorder.readFrame(blankFrame(64, 48));
      clock += 250;
    }
    return recorder;
  }

  List<List<List<double>>> times(int n, List<List<double>> r) => List.filled(n, r);

  final opening = [...times(8, read('')), ...times(12, read('e4')), ...times(12, read('e4 e5')), ...times(12, read('e4 e5 Nf3')), ...times(12, read('e4 e5 Nf3 d6'))];
  final twice = read('e4 e5 Nf3 d6', {'g8': '.', 'f6': 'n'});

  test('a second move by one side is reported, and no move is made up', () async {
    final r = await play([...opening, ...times(40, twice)]);
    expect(extras.length, 1);
    expect(extras.single!.side, Side.black);
    expect(extras.single!.san, 'Nf6');
    expect(r.game.moves, '1. e4 e5 2. Nf3 d6');
  });

  test('putting the piece back goes on with the game', () async {
    final r = await play([
      ...opening,
      ...times(40, twice),
      ...times(16, read('e4 e5 Nf3 d6')),
      ...times(12, read('e4 e5 Nf3 d6 d4')),
      ...times(12, read('e4 e5 Nf3 d6 d4 exd4')),
    ]);
    expect(extras.last, isNull);
    expect(r.game.moves, '1. e4 e5 2. Nf3 d6 3. d4 exd4');
  });

  test('the other side may move too, and the game goes on', () async {
    final r = await play([...opening, ...times(40, twice), ...times(20, read('e4 e5 Nf3 d6 Nc3 Nf6')), ...times(12, read('e4 e5 Nf3 d6 Nc3 Nf6 d4'))]);
    expect(extras.last, isNull);
    expect(r.game.moves, '1. e4 e5 2. Nf3 d6 3. Nc3 Nf6 4. d4');
  });

  test('legal play is never reported', () async {
    const moves = ['e4', 'e5', 'Nf3', 'Nc6', 'Bb5', 'a6', 'Bxc6', 'dxc6', 'O-O', 'Bg4', 'h3', 'Bxf3', 'Qxf3', 'Qd7', 'd3', 'O-O-O'];
    final r = await play([
      ...times(8, read('')),
      for (var i = 1; i <= moves.length; i++) ...times(14, read(moves.take(i).join(' ')))
    ]);
    expect(extras, isEmpty);
    expect(r.game.moves, endsWith('8. d3 O-O-O'));
  });

  test('a game waits until the pieces are set up', () async {
    final old = read('e4 e5 Nf3 Nc6 Bc4 Nf6 d3 d6');
    final r = await play([...times(20, old), ...times(6, read('')), ...times(12, read('d4')), ...times(12, read('d4 d5'))], wait: true);
    expect(waits.first, isNotEmpty);
    expect(waits.last, isNull);
    expect(r.waiting, isFalse);
    expect(r.game.moves, '1. d4 d5');
    r.reset();
    expect(r.waiting, isTrue);
  });
}

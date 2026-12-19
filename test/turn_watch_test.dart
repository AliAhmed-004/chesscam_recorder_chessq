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

void main() {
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

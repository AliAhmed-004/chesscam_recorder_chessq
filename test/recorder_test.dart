import 'dart:typed_data';

import 'package:chesscam_recorder/chesscam_recorder.dart';
import 'package:flutter_test/flutter_test.dart';

import 'golden.dart';
import 'tracker_test.dart' show toFrame;

/// A model that reads the whole frame and returns saved frames in turn.
class FakeDetector implements Detector {
  final List<List<List<double>>> frames;
  int index = 0;
  FakeDetector(this.frames);
  @override
  bool get locates => false;
  @override
  double lastMs = 1;
  @override
  Future<Detection> detect(CameraFrame frame, Roi? roi, {int turns = 0}) async => Detection(frames[index++], null, null);
  @override
  void close() {}
}

CameraFrame blankFrame(int w, int h, {int rotation = 0, int y = 0, int u = 128, int v = 128}) => CameraFrame(
      width: w,
      height: h,
      y: Uint8List(w * h)..fillRange(0, w * h, y),
      u: Uint8List(w * h ~/ 4)..fillRange(0, w * h ~/ 4, u),
      v: Uint8List(w * h ~/ 4)..fillRange(0, w * h ~/ 4, v),
      yRowStride: w,
      uvRowStride: w ~/ 2,
      uvPixelStride: 1,
      rotation: rotation,
      timestamp: 0,
    );

void main() {
  test('ChessRecorder records a replayed game, timed, as PGN', () async {
    final r = (golden('replays') as List)[0];
    final frames = (r['frames'] as List).map(toFrame).toList();
    var clock = 0.0;
    final updates = <String>[];
    final recorder = ChessRecorder(detector: FakeDetector(frames), clock: () => clock, onUpdate: (g) => updates.add(g.moves));
    recorder.start();
    final frame = blankFrame(64, 48);
    for (var i = 0; i < frames.length; i++) {
      await recorder.readFrame(frame);
      clock += 250;
    }
    expect(recorder.game.moves, r['final']);
    expect(updates, isNotEmpty);
    expect(recorder.game.times.length, recorder.makeBoardLength);
    final pgn = recorder.pgn({'White': 'W'});
    expect(pgn, contains('[White "W"]'));
    expect(pgn, contains('1. e4 { [%emt'));
  });

  test('turning an image and turning its points back agree', () {
    for (var turns = 0; turns < 4; turns++) {
      final image = Uint8List(8 * 8 * 4);
      image[(2 * 8 + 5) * 4] = 200; // x 5, y 2
      final turned = turnImage(image, turns, size: 8);
      final at = [for (var i = 0; i < 64; i++) if (turned[i * 4] == 200) i].single;
      final point = [(at % 8 + 0.5) / 8, (at ~/ 8 + 0.5) / 8, 9.0];
      turnPointsBack(point, 3, turns);
      expect(point, [5.5 / 8, 2.5 / 8, 9.0]);
    }
  });

  group('frameToModelInput', () {
    test('converts colour (BT.601 full range)', () {
      // Pure red is about Y=76, U=85, V=255
      final out = frameToModelInput(blankFrame(64, 48, y: 76, u: 85, v: 255), null, size: 8);
      expect(out[0], closeTo(255, 2));
      expect(out[1], closeTo(0, 2));
      expect(out[2], closeTo(0, 2));
      expect(out[3], 255);
    });

    test('turns a 90 degree frame upright', () {
      // Sensor frame 8x4 with the top row bright: turned 90 degrees clockwise, it becomes the right column
      final f = blankFrame(8, 4, rotation: 90);
      for (var x = 0; x < 8; x++) {
        f.y[x] = 255;
      }
      expect(f.uprightWidth, 4);
      expect(f.uprightHeight, 8);
      final out = frameToModelInput(f, null, size: 4);
      // Right column bright, left column dark
      expect(out[(0 * 4 + 3) * 4], greaterThan(200));
      expect(out[(0 * 4 + 0) * 4], lessThan(20));
    });

    test('is black outside the frame', () {
      final out = frameToModelInput(blankFrame(64, 48, y: 200), const Roi(-64, 0, 128, 48), size: 8);
      expect(out[0], 0); // left half is outside
      expect(out[7 * 4], greaterThan(150));
    });
  });
}

extension on ChessRecorder {
  int get makeBoardLength => makeBoard(moves: game.moves, start: game.start).history.length;
}

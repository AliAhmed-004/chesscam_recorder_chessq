@Tags(['model'])
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:chesscam_recorder/chesscam_recorder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// Runs the recorder with the real model on the images of a recorded game, as if they were camera frames. Needs
/// CHESSCAM_MODEL=<path to .tflite> and CHESSCAM_IMAGES=<image log, not turned>; skipped otherwise.
void main() {
  final path = Platform.environment['CHESSCAM_MODEL'], images = Platform.environment['CHESSCAM_IMAGES'];
  test('the recorder turns the picture so the pieces stand up', () async {
    final model = await ChessModel.fromBytes(File(path!).readAsBytesSync());
    for (final extra in [0, 1, 2, 3]) {
      for (final upright in [false, true]) {
        var clock = 0.0;
        var reads = 0;
        final wrong = <int>[];
        late ChessRecorder recorder;
        recorder = ChessRecorder(
            detector: model,
            upright: upright,
            clock: () => clock,
            onDetect: (d, used, _) {
              if (!used) return;
              reads++;
              final best = argmaxBoard(d.probs!);
              if (best != recorder.game.fen.split(' ').first) wrong.add(reads);
            });
        recorder.start();
        for (final image in readImageLog(File(images!)).take(25)) {
          clock = image.clock;
          final rgba = img.decodeJpg(image.jpeg)!.convert(numChannels: 4, alpha: 255).getBytes(order: img.ChannelOrder.rgba);
          await recorder.readFrame(frameOf(turnImage(Uint8List.fromList(rgba), extra)));
        }
        // ignore: avoid_print
        print('picture turned $extra, upright $upright: chose ${recorder.turns}, wrong reads $wrong of $reads, '
            'moves "${recorder.game.moves}"');
        if (upright) {
          expect(reads, greaterThan(10));
          expect(wrong.where((read) => read > 10).length, lessThanOrEqualTo(2), reason: 'it should have settled');
          expect(recorder.game.moves, '');
        }
      }
    }
    model.close();
  }, skip: path == null || images == null ? 'set CHESSCAM_MODEL and CHESSCAM_IMAGES' : false,
      timeout: const Timeout(Duration(minutes: 5)));
}

CameraFrame frameOf(Uint8List rgba) {
  const n = modelSize;
  final y = Uint8List(n * n), u = Uint8List(n * n ~/ 4), v = Uint8List(n * n ~/ 4);
  int byte(double x) => x.round().clamp(0, 255);
  for (var i = 0; i < n * n; i++) {
    final r = rgba[4 * i], g = rgba[4 * i + 1], b = rgba[4 * i + 2];
    y[i] = byte(0.299 * r + 0.587 * g + 0.114 * b);
    final px = i % n, py = i ~/ n;
    if (px.isEven && py.isEven) {
      final k = (py ~/ 2) * (n ~/ 2) + px ~/ 2;
      u[k] = byte(128 - 0.168736 * r - 0.331264 * g + 0.5 * b);
      v[k] = byte(128 + 0.5 * r - 0.418688 * g - 0.081312 * b);
    }
  }
  return CameraFrame(
      width: n, height: n, y: y, u: u, v: v, yRowStride: n, uvRowStride: n ~/ 2, uvPixelStride: 1, rotation: 0, timestamp: 0);
}

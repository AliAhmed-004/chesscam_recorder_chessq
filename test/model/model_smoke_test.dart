@Tags(['model'])
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:chesscam_recorder/chesscam_recorder.dart';
import 'package:flutter_test/flutter_test.dart';

/// Runs the real model on the host. Needs CHESSCAM_MODEL=<path to .tflite>; skipped otherwise.
void main() {
  final path = Platform.environment['CHESSCAM_MODEL'];
  test('model loads and reads a frame', () async {
    final model = await ChessModel.fromBytes(File(path!).readAsBytesSync());
    // ignore: avoid_print
    print('input type: ${model.inputType}, locates: ${model.locates}');
    final rgba = Uint8List(320 * 320 * 4);
    for (var i = 0; i < rgba.length; i += 4) {
      final p = i ~/ 4, x = p % 320, y = p ~/ 320;
      rgba[i] = (x * 255 ~/ 319);
      rgba[i + 1] = (y * 255 ~/ 319);
      rgba[i + 2] = ((x ~/ 40 + y ~/ 40) % 2) * 255;
      rgba[i + 3] = 255;
    }
    final sw = Stopwatch()..start();
    final out = await model.runRaw(rgba);
    // ignore: avoid_print
    print('ms: ${sw.elapsedMilliseconds}; probs[0..13]: ${out.probs.sublist(0, 13).map((v) => v.toStringAsFixed(6)).join(',')}');
    // ignore: avoid_print
    print('positions[0..6]: ${out.positions?.sublist(0, 6).map((v) => v.toStringAsFixed(6)).join(',')}');
    final dump = Platform.environment['CHESSCAM_DUMP'];
    if (dump != null) File(dump)
        .writeAsStringSync([out.probs.join(','), out.positions?.join(',') ?? ''].join('\n'));
    expect(out.probs.length, 832);
    model.close();
  }, skip: path == null ? 'set CHESSCAM_MODEL' : false, timeout: const Timeout(Duration(minutes: 2)));
}

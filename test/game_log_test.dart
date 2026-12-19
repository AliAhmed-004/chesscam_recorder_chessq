import 'dart:io';

import 'package:chesscam_recorder/chesscam_recorder.dart';
import 'package:chesscam_recorder/src/vision/board_fit.dart' as fit;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('GameLog round-trips frames and game updates', () async {
    final dir = await Directory.systemTemp.createTemp('gamelog');
    final log = await GameLog.create('${dir.path}/g.bin');
    final probs = List<double>.generate(832, (i) => (i % 13 == 0) ? 0.9 : 0.1 / 12);
    log.frame(Detection(toUpdate(probs), null, const fit.BoardFit([[1, 2], [3, 4], [5, 6], [7, 8]], 50, 0.2),
        probs: probs, rect: const Roi(1, 2, 3, 4)), true, 125.5);
    log.frame(Detection(toUpdate(probs), null, null, probs: probs), false, 250);
    log.game('1. e4', 300);
    await log.close();
    final records = readGameLog(File('${dir.path}/g.bin').readAsBytesSync());
    expect(records.length, 3);
    final f = records[0] as LogFrame;
    expect(f.clock, 125.5);
    expect(f.used, isTrue);
    expect(f.probs[0], closeTo(0.9, 1e-6));
    expect(f.rect, [1, 2, 3, 4]);
    expect(f.corners![3], [7, 8]);
    expect(f.inliers, 50);
    expect((records[1] as LogFrame).corners, isNull);
    expect((records[2] as LogGame).moves, '1. e4');
    expect(argmaxBoard(probs), '8/8/8/8/8/8/8/8');
    final bytes = File('${dir.path}/g.bin').readAsBytesSync();
    for (final cut in [1, 5, 15]) {
      expect(readGameLog(bytes.sublist(0, bytes.length - cut)).length, 2);
    }
    await dir.delete(recursive: true);
  });
}

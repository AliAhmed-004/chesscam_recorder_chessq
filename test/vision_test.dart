import 'package:chesscam_recorder/src/game.dart';
import 'package:chesscam_recorder/src/types.dart';
import 'package:chesscam_recorder/src/vision/auto_crop.dart';
import 'package:chesscam_recorder/src/vision/board_fit.dart';
import 'package:flutter_test/flutter_test.dart';

import 'golden.dart';

Roi roiOf(dynamic m) => Roi((m['x'] as num).toDouble(), (m['y'] as num).toDouble(), (m['width'] as num).toDouble(),
    (m['height'] as num).toDouble());

void expectRoi(Roi? actual, dynamic expected, String reason) {
  if (expected == null) {
    expect(actual, isNull, reason: reason);
    return;
  }
  final e = roiOf(expected);
  expect(actual, isNotNull, reason: reason);
  for (final (a, b) in [(actual!.x, e.x), (actual.y, e.y), (actual.width, e.width), (actual.height, e.height)]) {
    expect(a, closeTo(b, 1e-6), reason: reason);
  }
}

void main() {
  final fits = golden('fits') as List;

  test('fitBoard matches', () {
    for (var n = 0; n < fits.length; n++) {
      final f = fits[n];
      final positions = (f['positions'] as List).map((v) => (v as num).toDouble()).toList();
      final fit = fitBoard(positions, roiOf(f['rect']));
      final e = f['fit'];
      if (e == null) {
        expect(fit, isNull, reason: 'fit $n');
        continue;
      }
      expect(fit!.inliers, e['inliers'], reason: 'fit $n');
      expect(fit.sigma, closeTo((e['sigma'] as num).toDouble(), 1e-6), reason: 'fit $n');
      for (var c = 0; c < 4; c++) {
        expect(fit.corners[c][0], closeTo((e['corners'][c][0] as num).toDouble(), 1e-6), reason: 'fit $n corner $c');
        expect(fit.corners[c][1], closeTo((e['corners'][c][1] as num).toDouble(), 1e-6), reason: 'fit $n corner $c');
      }
      expect(goodFit(fit), isA<bool>());
    }
  });

  test('AutoCrop matches over a sequence', () {
    final seq = golden('autocrop') as List;
    final crop = AutoCrop();
    for (var i = 0; i < fits.length; i++) {
      final f = fits[i]['fit'];
      final fit = f == null
          ? null
          : BoardFit(
              (f['corners'] as List).map((c) => (c as List).map((v) => (v as num).toDouble()).toList()).toList(),
              f['inliers'] as int,
              (f['sigma'] as num).toDouble());
      final proposed = crop.propose(fit, 1280, 720);
      final used = crop.update(fit, 1280, 720, i * 400.0);
      expectRoi(proposed, seq[i]['proposed'], 'proposed $i');
      expect(used, seq[i]['used'], reason: 'used $i');
      expectRoi(crop.roi, seq[i]['roi'], 'roi $i');
    }
  });

  test('makePgn matches', () {
    for (final g in golden('pgn') as List) {
      final game = Game(
          fen: '',
          moves: g['moves'] as String,
          start: g['start'] as String,
          times: (g['times'] as List).map((t) => (t as num).toDouble()).toList());
      expect(makePgn(game, {'White': 'A', 'Black': 'B'}), g['pgn']);
    }
  });
}

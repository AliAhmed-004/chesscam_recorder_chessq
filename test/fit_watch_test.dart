import 'dart:math' as math;
import 'dart:typed_data';

import 'package:chesscam_recorder/src/constants.dart';
import 'package:chesscam_recorder/src/vision/bayesian_tracker.dart';
import 'package:chesscam_recorder/src/vision/fit_watch.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('leaves out reads that fit far worse than usual, until that is the usual', () {
    final watch = FitWatch();
    for (var i = 0; i < 100; i++) {
      expect(watch.off(0.09 + 0.02 * math.sin(i)), isFalse);
    }
    expect(watch.off(0.35), isTrue);
    expect(watch.off(0.18), isFalse);
    var left = 0;
    while (watch.off(0.35)) {
      left++;
    }
    expect(left, lessThan(80));
  });

  test('a steady misread of a piece costs little, but not of its colour or an empty square', () {
    // As the model read a black rook on d5 (2026-12-19)
    final reading = List.filled(13, 0.0)
      ..[labels.indexOf('p')] = 0.97
      ..[labels.indexOf('r')] = 0.0004
      ..[emptyLabel] = 0.0296;
    final update = List.filled(64, reading);
    double cost(String label, double mistakeChance) {
      final logs = Float64List(64 * numLabels);
      frameLogs(update, logs, mistakeChance: mistakeChance);
      return -logs[labels.indexOf(label)];
    }

    expect(cost('r', 0), greaterThan(7));
    expect(cost('r', 0.1), lessThan(2.5));
    expect(cost('p', 0.1), lessThan(cost('r', 0.1)));
    expect(cost('R', 0.1), greaterThan(10));
    expect(cost('P', 0.1), cost('P', 0));
  });
}

import 'dart:math' as math;
import 'dart:typed_data';

import '../constants.dart';
import '../types.dart';
import 'board_fit.dart';

/// One frame read by the model.
class Detection {
  /// 64x13 label probabilities in square order (a1..h8), tracker label order.
  final List<List<double>> update;

  /// Direction of rank 8, from square centroids (models that give them), else null.
  final List<double>? direction;

  /// The board fitted to the square positions (models that give them), else null.
  final BoardFit? board;

  /// The model's raw probabilities (64 x 13, FEN square order, [classSymbols] order), for logging and replays.
  final List<double>? probs;

  /// The 320x320 RGBA image the model read, when the model was asked to keep it (debug views).
  final Uint8List? input;

  /// The region of the frame that was read, in upright frame pixels.
  final Roi? rect;

  const Detection(this.update, this.direction, this.board, {this.probs, this.input, this.rect});
}

/// The model's raw outputs for one frame.
class ModelOutputs {
  /// 64 x 13 class probabilities, squares in FEN order (a8..h1), classes in [classSymbols] order.
  final List<double> probs;

  /// 64 x 2 square centroids, or null.
  final List<double>? centroids;

  /// 64 x 3 square positions (x, y, sigma), or null.
  final List<double>? positions;

  const ModelOutputs(this.probs, this.centroids, this.positions);
}

final List<int> _classToLabel = classSymbols.map((s) => labelMap[s]!).toList();

/// The model's probabilities as the tracker's 64x13 state in square order.
List<List<double>> toUpdate(List<double> probs) {
  final update = List.generate(64, (_) => List<double>.filled(numLabels, 0));
  for (var i = 0; i < 64; i++) {
    final rank = 7 - i ~/ 8;
    final file = i % 8;
    final square = 8 * rank + file;
    for (var j = 0; j < classSymbols.length; j++) {
      update[square][_classToLabel[j]] = probs[i * classSymbols.length + j];
    }
  }
  return update;
}

List<double> toDirection(List<double> centroids, double width, double height) {
  final up = [0.0, 0.0];
  final right = [0.0, 0.0];
  for (var i = 0; i < 64; i++) {
    final rank = 7 - (i ~/ 8) - 3.5;
    final file = (i % 8) - 3.5;
    final x = centroids[2 * i] * width;
    final y = centroids[2 * i + 1] * height;
    up[0] += rank * x;
    up[1] += rank * y;
    right[0] += file * x;
    right[1] += file * y;
  }
  double norm(List<double> v) {
    final n = math.sqrt(v[0] * v[0] + v[1] * v[1]);
    return n == 0 ? 1 : n;
  }

  final un = norm(up), rn = norm(right);
  return [up[0] / un + right[1] / rn, up[1] / un - right[0] / rn];
}

const List<CornerName> _corners = [CornerName.a8, CornerName.h8, CornerName.h1, CornerName.a1];

/// The board's corners, clockwise from the region's top left.
List<CornerName> getOrientation(List<double> direction) {
  final turns = (math.atan2(direction[0], -direction[1]) / (math.pi / 2)).round();
  return List.generate(4, (i) => _corners[(((i - turns) % 4) + 4) % 4]);
}

/// Turns raw model outputs from a read of [rect] into a detection.
Detection toDetection(ModelOutputs out, Roi rect, {Uint8List? input}) => Detection(
      toUpdate(out.probs),
      out.centroids == null ? null : toDirection(out.centroids!, rect.width, rect.height),
      out.positions == null ? null : fitBoard(out.positions!, rect),
      probs: out.probs,
      input: input,
      rect: rect,
    );

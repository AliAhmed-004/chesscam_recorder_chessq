import 'dart:math' as math;

import '../types.dart';
import 'board_fit.dart';

/// Padding of the crop on every side, as a fraction of the board's box.
const double pad = 0.15;

/// Minimum padding above the board as a fraction of board width, so far-rank piece tops stay in frame.
const double topWidthPad = 0.25;
const double edgeGap = 0.03;
const double maxShift = 0.1;
const double maxSizeChange = 1.2;
const int averageFits = 3;

/// How long without a good fit before the board counts as lost, in ms.
const double lostMs = 3000;
const double proposeSigma = 1.5;

Roi padBox(Roi box, [double p = pad, double topPad = topWidthPad]) {
  final padTop = math.max(p * box.height, topPad * box.width);
  return Roi(box.x - p * box.width, box.y - padTop, (1 + 2 * p) * box.width, box.height + padTop + p * box.height);
}

bool _plausible(Roi box, double width, double height) =>
    [box.x, box.y, box.width, box.height].every((v) => v.isFinite) &&
    box.width >= 32 &&
    box.height >= 32 &&
    box.width <= 2 * width &&
    box.height <= 2 * height;

List<List<double>> _average(List<BoardFit> fits) => List.generate(
    4,
    (i) => List.generate(2, (k) {
          var s = 0.0;
          for (final f in fits) {
            s += f.corners[i][k];
          }
          return s / fits.length;
        }));

/// Finds the board and keeps a crop around it. A port of the TypeScript library's AutoCrop.
class AutoCrop {
  /// The crop read, or null while the board is being looked for in the whole frame.
  Roi? roi;
  Roi? _anchor;
  List<BoardFit> _recent = [];
  double _lastGood = 0;

  /// The crop held when the board was last lost, searched again before falling back to the whole frame.
  Roi? _lastCrop;
  int _search = 0;

  void reset() {
    roi = null;
    _anchor = null;
    _recent = [];
    _lastCrop = null;
  }

  void _lose() {
    final last = roi;
    reset();
    _lastCrop = last;
  }

  /// The region to read next: the crop while the board is held. Once it is lost, the old crop, the old crop
  /// enlarged by half, and the whole frame (null) in turn, so a hand or a small bump of the phone does not
  /// drop the search to the whole frame, where a board seen from low down is too small to find.
  Roi? searchRoi() {
    if (roi != null || _lastCrop == null) return roi;
    final c = _lastCrop!;
    switch (_search++ % 3) {
      case 0:
        return c;
      case 1:
        return Roi(c.x - c.width / 4, c.y - c.height / 4, 1.5 * c.width, 1.5 * c.height);
      default:
        return null;
    }
  }

  /// While looking for the board, the crop to read the same frame again in; null otherwise.
  Roi? propose(BoardFit? fit, double width, double height) {
    if (roi != null || fit == null || fit.inliers < minInliers || fit.sigma > proposeSigma || !convex(fit.corners)) {
      return null;
    }
    final box = boundingBox(fit.corners);
    return _plausible(box, width, height) ? padBox(box) : null;
  }

  /// Takes the board fitted to a read of [roi] (or the whole frame). Returns whether the read's pieces can be used.
  bool update(BoardFit? fit, double width, double height, double now) {
    final good = goodFit(fit) && _plausible(boundingBox(fit!.corners), width, height);
    if (roi == null) {
      if (good) _setCrop(fit.corners, now);
      return false;
    }
    if (!good) {
      if (now - _lastGood > lostMs) _lose();
      return false;
    }
    _lastGood = now;
    _recent = [..._recent, fit];
    if (_recent.length > averageFits) _recent = _recent.sublist(_recent.length - averageFits);
    if (_recent.length == averageFits && _drifted(_average(_recent))) {
      _setCrop(_average(_recent), now);
    }
    return true;
  }

  void _setCrop(List<List<double>> corners, double now) {
    _anchor = boundingBox(corners);
    roi = padBox(_anchor!);
    _recent = [];
    _lastGood = now;
  }

  bool _drifted(List<List<double>> corners) {
    final r = roi!;
    final a = _anchor!;
    final box = boundingBox(corners);
    final gap = [
      (box.x - r.x) / r.width,
      (r.x + r.width - box.x - box.width) / r.width,
      (box.y - r.y) / r.height,
      (r.y + r.height - box.y - box.height) / r.height,
    ].reduce(math.min);
    final dx = box.x + box.width / 2 - a.x - a.width / 2;
    final dy = box.y + box.height / 2 - a.y - a.height / 2;
    final shift = math.sqrt(dx * dx + dy * dy) / a.width;
    final size = box.width / a.width;
    return gap < edgeGap || shift > maxShift || size > maxSizeChange || size < 1 / maxSizeChange;
  }
}

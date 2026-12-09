import 'dart:math' as math;

import '../types.dart';

/// The board fitted to the model's square positions: a homography from board units to frame pixels.
class BoardFit {
  /// The board's outer corners in frame pixels: a8, h8, h1, a1.
  final List<List<double>> corners;

  /// Squares whose position agrees with the fit, of 64.
  final int inliers;

  /// The median sigma of the squares' positions, in squares of the fitted board.
  final double sigma;

  const BoardFit(this.corners, this.inliers, this.sigma);
}

const int minInliers = 40;
const double maxSigma = 0.6;
const double _inlierSigmas = 3;
const int _iterations = 10;
const double _cauchyScale = 2;

/// Whether four corners make a convex shape.
bool convex(List<List<double>> corners) {
  final turns = List.generate(4, (i) {
    final c = corners[i], b = corners[(i + 1) % 4], d = corners[(i + 2) % 4];
    return (b[0] - c[0]) * (d[1] - b[1]) - (b[1] - c[1]) * (d[0] - b[0]);
  });
  return turns.every((t) => t > 0) || turns.every((t) => t < 0);
}

/// Whether a fit is surely of a board.
bool goodFit(BoardFit? fit) =>
    fit != null && fit.inliers >= minInliers && fit.sigma <= maxSigma && convex(fit.corners);

const List<List<double>> _outer = [
  [0, 0],
  [8, 0],
  [8, 8],
  [0, 8],
];

final List<List<double>> _centres = List.generate(64, (i) => [(i % 8) + 0.5, (i ~/ 8) + 0.5]);

typedef _Matrix = List<List<double>>;

_Matrix _multiply(_Matrix a, _Matrix b) => [
      for (final row in a)
        [
          for (var j = 0; j < b[0].length; j++)
            () {
              var sum = 0.0;
              for (var k = 0; k < row.length; k++) {
                sum += row[k] * b[k][j];
              }
              return sum;
            }()
        ]
    ];

_Matrix _invert3(_Matrix m) {
  final a = m[0][0], b = m[0][1], c = m[0][2];
  final d = m[1][0], e = m[1][1], f = m[1][2];
  final g = m[2][0], h = m[2][1], i = m[2][2];
  final aa = e * i - f * h, bb = -(d * i - f * g), cc = d * h - e * g;
  final det = a * aa + b * bb + c * cc;
  return [
    [aa / det, -(b * i - c * h) / det, (b * f - c * e) / det],
    [bb / det, (a * i - c * g) / det, -(a * f - c * d) / det],
    [cc / det, -(a * h - b * g) / det, (a * e - b * d) / det],
  ];
}

List<double> project(List<List<double>> h, List<double> p) {
  final x = p[0], y = p[1];
  final w = h[2][0] * x + h[2][1] * y + h[2][2];
  return [(h[0][0] * x + h[0][1] * y + h[0][2]) / w, (h[1][0] * x + h[1][1] * y + h[1][2]) / w];
}

double _hypot(double a, double b) => math.sqrt(a * a + b * b);

_Matrix _normaliser(List<List<double>> points) {
  var mx = 0.0, my = 0.0;
  for (final p in points) {
    mx += p[0];
    my += p[1];
  }
  mx /= points.length;
  my /= points.length;
  var mean = 0.0;
  for (final p in points) {
    mean += _hypot(p[0] - mx, p[1] - my);
  }
  mean /= points.length;
  final s = math.sqrt2 / (mean == 0 ? 1 : mean);
  return [
    [s, 0, -s * mx],
    [0, s, -s * my],
    [0, 0, 1],
  ];
}

double _sign(double x) => x > 0 ? 1 : (x < 0 ? -1 : 0);

List<double> _smallestEigenvector(_Matrix input) {
  final n = input.length;
  final a = input.map((r) => List<double>.from(r)).toList();
  final v = List.generate(n, (i) => List.generate(n, (j) => i == j ? 1.0 : 0.0));
  for (var sweep = 0; sweep < 50; sweep++) {
    var off = 0.0;
    for (var p = 0; p < n; p++) {
      for (var q = p + 1; q < n; q++) {
        off += a[p][q] * a[p][q];
      }
    }
    if (off < 1e-30) break;
    for (var p = 0; p < n; p++) {
      for (var q = p + 1; q < n; q++) {
        if (a[p][q].abs() < 1e-300) continue;
        final theta = (a[q][q] - a[p][p]) / (2 * a[p][q]);
        final t = _sign(theta == 0 ? 1 : theta) / (theta.abs() + math.sqrt(theta * theta + 1));
        final c = 1 / math.sqrt(t * t + 1);
        final s = t * c;
        for (var k = 0; k < n; k++) {
          final akp = a[k][p], akq = a[k][q];
          a[k][p] = c * akp - s * akq;
          a[k][q] = s * akp + c * akq;
        }
        for (var k = 0; k < n; k++) {
          final apk = a[p][k], aqk = a[q][k];
          a[p][k] = c * apk - s * aqk;
          a[q][k] = s * apk + c * aqk;
        }
        for (var k = 0; k < n; k++) {
          final vkp = v[k][p], vkq = v[k][q];
          v[k][p] = c * vkp - s * vkq;
          v[k][q] = s * vkp + c * vkq;
        }
      }
    }
  }
  var best = 0;
  for (var i = 1; i < n; i++) {
    if (a[i][i] < a[best][best]) best = i;
  }
  return [for (final row in v) row[best]];
}

_Matrix _weightedHomography(List<List<double>> points, List<double> weights) {
  final ta = _normaliser(_centres);
  final tb = _normaliser(points);
  final ata = List.generate(9, (_) => List<double>.filled(9, 0));
  void addRow(List<double> row) {
    for (var i = 0; i < 9; i++) {
      for (var j = i; j < 9; j++) {
        ata[i][j] += row[i] * row[j];
      }
    }
  }

  for (var k = 0; k < 64; k++) {
    final xy = project(ta, _centres[k]);
    final uv = project(tb, points[k]);
    final bigX = xy[0], bigY = xy[1], u = uv[0], v = uv[1];
    final w = weights[k];
    addRow([bigX, bigY, 1, 0, 0, 0, -u * bigX, -u * bigY, -u].map((value) => w * value).toList());
    addRow([0, 0, 0, bigX, bigY, 1, -v * bigX, -v * bigY, -v].map((value) => w * value).toList());
  }
  for (var i = 0; i < 9; i++) {
    for (var j = 0; j < i; j++) {
      ata[i][j] = ata[j][i];
    }
  }
  final hv = _smallestEigenvector(ata);
  final hn = [hv.sublist(0, 3), hv.sublist(3, 6), hv.sublist(6, 9)];
  final h = _multiply(_multiply(_invert3(tb), hn), ta);
  final scale = h[2][2];
  return h.map((row) => row.map((value) => value / scale).toList()).toList();
}

/// Fits the board to the model's square positions ((x, y, sigma) per square in FEN order, in [0, 1] input
/// coordinates) from a read of [rect] of the frame. Null when no board can be fitted.
BoardFit? fitBoard(List<double> positions, Roi rect) {
  final points = <List<double>>[];
  final sigmas = <double>[];
  final scale = (rect.width + rect.height) / 2;
  for (var i = 0; i < 64; i++) {
    points.add([rect.x + positions[3 * i] * rect.width, rect.y + positions[3 * i + 1] * rect.height]);
    sigmas.add(math.max(positions[3 * i + 2] * scale, 1e-6));
  }
  if (!points.every((p) => p.every((v) => v.isFinite)) || !sigmas.every((s) => s.isFinite)) return null;
  var weights = sigmas.map((s) => 1 / s).toList();
  late _Matrix h;
  var residuals = <double>[];
  for (var iteration = 0; iteration < _iterations; iteration++) {
    h = _weightedHomography(points, weights);
    residuals = List.generate(64, (k) {
      final xy = project(h, _centres[k]);
      return _hypot(xy[0] - points[k][0], xy[1] - points[k][1]) / sigmas[k];
    });
    weights = List.generate(64, (k) {
      final r = residuals[k] / _cauchyScale;
      return (1 / sigmas[k]) / (1 + r * r);
    });
  }
  final corners = _outer.map((c) => project(h, c)).toList();
  if (!corners.every((c) => c.every((v) => v.isFinite))) return null;
  var side = 0.0;
  for (var i = 0; i < 4; i++) {
    final n = corners[(i + 1) % 4];
    side += _hypot(n[0] - corners[i][0], n[1] - corners[i][1]);
  }
  side /= 32;
  final sorted = List<double>.from(sigmas)..sort();
  final sigma = (sorted[31] + sorted[32]) / 2 / side;
  return BoardFit(corners, residuals.where((r) => r < _inlierSigmas).length, sigma);
}

/// The rectangle around a board's corners.
Roi boundingBox(List<List<double>> corners) {
  final xs = corners.map((c) => c[0]);
  final ys = corners.map((c) => c[1]);
  final x = xs.reduce(math.min), y = ys.reduce(math.min);
  return Roi(x, y, xs.reduce(math.max) - x, ys.reduce(math.max) - y);
}

/// Direction of rank 8 in frame pixels, from the board's corners.
List<double> boardDirection(List<List<double>> corners) {
  final a8 = corners[0], h8 = corners[1], h1 = corners[2], a1 = corners[3];
  final up = [(a8[0] + h8[0] - h1[0] - a1[0]) / 2, (a8[1] + h8[1] - h1[1] - a1[1]) / 2];
  final norm0 = _hypot(up[0], up[1]);
  final norm = norm0 == 0 ? 1 : norm0;
  return [up[0] / norm, up[1] / norm];
}

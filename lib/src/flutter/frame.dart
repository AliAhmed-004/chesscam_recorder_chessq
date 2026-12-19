import 'dart:math' as math;
import 'dart:typed_data';

import '../constants.dart';
import '../types.dart';

/// One camera frame in YUV 4:2:0 (Android's YUV_420_888, or NV21 as one plane), plus how far clockwise it must turn
/// to be upright. All regions (Roi) are in upright frame pixels, as the original library's are in video pixels.
class CameraFrame {
  final int width, height;
  final Uint8List y, u, v;
  final int yRowStride, uvRowStride, uvPixelStride;

  /// Clockwise rotation to make the frame upright: 0, 90, 180 or 270.
  final int rotation;

  /// When the frame was captured, in ms on any steady clock.
  final double timestamp;

  const CameraFrame({
    required this.width,
    required this.height,
    required this.y,
    required this.u,
    required this.v,
    required this.yRowStride,
    required this.uvRowStride,
    required this.uvPixelStride,
    required this.rotation,
    required this.timestamp,
  });

  /// The upright frame's size.
  int get uprightWidth => (rotation == 90 || rotation == 270) ? height : width;
  int get uprightHeight => (rotation == 90 || rotation == 270) ? width : height;
}

/// The model's input from a frame: [roi] of the upright frame (the whole frame when null) scaled to
/// [modelSize]x[modelSize] RGBA, with black outside the frame, as the original library draws it on a canvas.
/// Downscaling averages up to [maxSamples]x[maxSamples] samples per output pixel, close to the browser's high-quality
/// smoothing. Integer maths with the sample positions worked out once per frame, as this runs on every read.
Uint8List frameToModelInput(CameraFrame f, Roi? roi, {int size = modelSize, int maxSamples = 2}) {
  final out = Uint8List(size * size * 4);
  final uw = f.uprightWidth, uh = f.uprightHeight;
  final r = roi ?? Roi(0, 0, uw.toDouble(), uh.toDouble());
  final sx = r.width / size, sy = r.height / size;
  final nx = math.max(1, math.min(maxSamples, sx.ceil())), ny = math.max(1, math.min(maxSamples, sy.ceil()));
  // Upright sample coordinates for each output column and row, -1 outside the frame
  final xs = Int32List(size * nx), ys = Int32List(size * ny);
  for (var o = 0; o < size; o++) {
    for (var i = 0; i < nx; i++) {
      final x = (r.x + (o + (i + 0.5) / nx) * sx).floor();
      xs[o * nx + i] = (x < 0 || x >= uw) ? -1 : x;
    }
    for (var j = 0; j < ny; j++) {
      final y = (r.y + (o + (j + 0.5) / ny) * sy).floor();
      ys[o * ny + j] = (y < 0 || y >= uh) ? -1 : y;
    }
  }
  final w = f.width, h = f.height;
  final yPlane = f.y, uPlane = f.u, vPlane = f.v;
  final yStride = f.yRowStride, uvStride = f.uvRowStride, uvPix = f.uvPixelStride;
  final rot = f.rotation;
  final count = nx * ny;
  final half = count >> 1;
  var o = 0;
  for (var oy = 0; oy < size; oy++) {
    for (var ox = 0; ox < size; ox++) {
      var rs = 0, gs = 0, bs = 0;
      for (var j = 0; j < ny; j++) {
        final iy = ys[oy * ny + j];
        if (iy < 0) continue;
        for (var i = 0; i < nx; i++) {
          final ix = xs[ox * nx + i];
          if (ix < 0) continue;
          // Upright (ix, iy) back to the sensor's pixel
          int cx, cy;
          if (rot == 90) {
            cx = iy;
            cy = h - 1 - ix;
          } else if (rot == 0) {
            cx = ix;
            cy = iy;
          } else if (rot == 180) {
            cx = w - 1 - ix;
            cy = h - 1 - iy;
          } else {
            cx = w - 1 - iy;
            cy = ix;
          }
          final yy = yPlane[cy * yStride + cx];
          final uvIndex = (cy >> 1) * uvStride + (cx >> 1) * uvPix;
          final uu = uPlane[uvIndex] - 128;
          final vv = vPlane[uvIndex] - 128;
          // BT.601 full range in 8.8 fixed point
          var rr = yy + ((359 * vv + 128) >> 8);
          var gg = yy - ((88 * uu + 183 * vv + 128) >> 8);
          var bb = yy + ((454 * uu + 128) >> 8);
          rs += rr < 0 ? 0 : (rr > 255 ? 255 : rr);
          gs += gg < 0 ? 0 : (gg > 255 ? 255 : gg);
          bs += bb < 0 ? 0 : (bb > 255 ? 255 : bb);
        }
      }
      out[o] = (rs + half) ~/ count;
      out[o + 1] = (gs + half) ~/ count;
      out[o + 2] = (bs + half) ~/ count;
      out[o + 3] = 255;
      o += 4;
    }
  }
  return out;
}

/// A square RGBA image turned clockwise by [turns] quarter turns.
Uint8List turnImage(Uint8List rgba, int turns, {int size = modelSize}) {
  final t = turns % 4;
  if (t == 0) return rgba;
  final from = Uint32List.sublistView(rgba);
  final out = Uint32List(size * size);
  final last = size - 1;
  var i = 0;
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final to = switch (t) { 1 => x * size + last - y, 2 => (last - y) * size + last - x, _ => (last - x) * size + y };
      out[to] = from[i++];
    }
  }
  return out.buffer.asUint8List();
}

/// Turns points back that were read off an image turned by [turns]: [stride] values a point, starting with x and y in
/// [0, 1]. Changes them in place.
void turnPointsBack(List<double> points, int stride, int turns) {
  for (var t = 0; t < turns % 4; t++) {
    for (var i = 0; i < points.length; i += stride) {
      final x = points[i];
      points[i] = points[i + 1];
      points[i + 1] = 1 - x;
    }
  }
}

/// The model's input from an upright RGBA image (e.g. a decoded photo), for tests and for checking against the
/// original library on the same picture.
Uint8List rgbaToModelInput(Uint8List rgba, int width, int height, Roi? roi, {int size = modelSize}) {
  final out = Uint8List(size * size * 4);
  final r = roi ?? Roi(0, 0, width.toDouble(), height.toDouble());
  final sx = r.width / size, sy = r.height / size;
  final nx = math.max(1, math.min(4, sx.ceil())), ny = math.max(1, math.min(4, sy.ceil()));
  var o = 0;
  for (var oy = 0; oy < size; oy++) {
    for (var ox = 0; ox < size; ox++) {
      var rs = 0, gs = 0, bs = 0, count = 0;
      for (var j = 0; j < ny; j++) {
        final iy = (r.y + (oy + (j + 0.5) / ny) * sy).floor();
        for (var i = 0; i < nx; i++) {
          final ix = (r.x + (ox + (i + 0.5) / nx) * sx).floor();
          count++;
          if (iy < 0 || iy >= height || ix < 0 || ix >= width) continue;
          final k = (iy * width + ix) * 4;
          rs += rgba[k];
          gs += rgba[k + 1];
          bs += rgba[k + 2];
        }
      }
      out[o] = (rs / count).round();
      out[o + 1] = (gs / count).round();
      out[o + 2] = (bs / count).round();
      out[o + 3] = 255;
      o += 4;
    }
  }
  return out;
}

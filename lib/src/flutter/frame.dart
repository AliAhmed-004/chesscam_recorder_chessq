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
/// Downscaling averages a grid of samples per output pixel, close to the browser's high-quality smoothing.
Uint8List frameToModelInput(CameraFrame f, Roi? roi, {int size = modelSize}) {
  final out = Uint8List(size * size * 4);
  final uw = f.uprightWidth.toDouble(), uh = f.uprightHeight.toDouble();
  final r = roi ?? Roi(0, 0, uw, uh);
  final sx = r.width / size, sy = r.height / size;
  // Samples per output pixel on each axis: enough to cover the source pixels it spans
  final nx = math.max(1, math.min(4, sx.ceil())), ny = math.max(1, math.min(4, sy.ceil()));
  final w = f.width, h = f.height;
  final yPlane = f.y, uPlane = f.u, vPlane = f.v;
  final yStride = f.yRowStride, uvStride = f.uvRowStride, uvPix = f.uvPixelStride;
  final rot = f.rotation;
  final uwi = f.uprightWidth, uhi = f.uprightHeight;
  var o = 0;
  for (var oy = 0; oy < size; oy++) {
    for (var ox = 0; ox < size; ox++) {
      var rs = 0, gs = 0, bs = 0, count = 0;
      for (var j = 0; j < ny; j++) {
        final py = r.y + (oy + (j + 0.5) / ny) * sy;
        final iy = py.floor();
        if (iy < 0 || iy >= uhi) {
          count += nx;
          continue;
        }
        for (var i = 0; i < nx; i++) {
          final px = r.x + (ox + (i + 0.5) / nx) * sx;
          final ix = px.floor();
          count++;
          if (ix < 0 || ix >= uwi) continue;
          // Upright (ix, iy) back to the sensor's pixel
          int cx, cy;
          switch (rot) {
            case 90:
              cx = iy;
              cy = h - 1 - ix;
            case 180:
              cx = w - 1 - ix;
              cy = h - 1 - iy;
            case 270:
              cx = w - 1 - iy;
              cy = ix;
            default:
              cx = ix;
              cy = iy;
          }
          final yy = yPlane[cy * yStride + cx];
          final uvIndex = (cy >> 1) * uvStride + (cx >> 1) * uvPix;
          final uu = uPlane[uvIndex] - 128;
          final vv = vPlane[uvIndex] - 128;
          // BT.601 full range, as Android camera frames are
          rs += (yy + 1.402 * vv).round().clamp(0, 255);
          gs += (yy - 0.344136 * uu - 0.714136 * vv).round().clamp(0, 255);
          bs += (yy + 1.772 * uu).round().clamp(0, 255);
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

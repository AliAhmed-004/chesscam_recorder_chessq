import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart' show DeviceOrientation;

import 'frame.dart';

/// Clockwise rotation that makes a camera frame upright on screen, from the camera's sensor orientation and how the
/// device is held.
int uprightRotation(CameraDescription camera, DeviceOrientation device) {
  const degrees = {
    DeviceOrientation.portraitUp: 0,
    DeviceOrientation.landscapeLeft: 90,
    DeviceOrientation.portraitDown: 180,
    DeviceOrientation.landscapeRight: 270,
  };
  final d = degrees[device] ?? 0;
  final front = camera.lensDirection == CameraLensDirection.front;
  return ((front ? camera.sensorOrientation + d : camera.sensorOrientation - d) % 360 + 360) % 360;
}

/// A [CameraFrame] from a camera plugin image (Android YUV_420_888 or NV21). The bytes are views, not copies; they are
/// copied once when sent to the model's isolate.
CameraFrame cameraFrameFromImage(CameraImage image, int rotation, double timestamp) {
  final w = image.width, h = image.height;
  if (image.planes.length >= 3) {
    final y = image.planes[0], u = image.planes[1], v = image.planes[2];
    return CameraFrame(
      width: w,
      height: h,
      y: y.bytes,
      u: u.bytes,
      v: v.bytes,
      yRowStride: y.bytesPerRow,
      uvRowStride: u.bytesPerRow,
      uvPixelStride: u.bytesPerPixel ?? 1,
      rotation: rotation,
      timestamp: timestamp,
    );
  }
  if (image.format.group == ImageFormatGroup.nv21 && image.planes.length == 1) {
    // One plane: Y, then V and U interleaved
    final bytes = image.planes[0].bytes;
    final stride = image.planes[0].bytesPerRow;
    final ySize = stride * h;
    return CameraFrame(
      width: w,
      height: h,
      y: Uint8List.sublistView(bytes, 0, ySize),
      u: Uint8List.sublistView(bytes, ySize + 1),
      v: Uint8List.sublistView(bytes, ySize),
      yRowStride: stride,
      uvRowStride: stride,
      uvPixelStride: 2,
      rotation: rotation,
      timestamp: timestamp,
    );
  }
  throw UnsupportedError('Camera frames in ${image.format.group} are not supported; use ImageFormatGroup.yuv420');
}

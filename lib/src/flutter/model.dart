import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_litert/flutter_litert.dart' show Interpreter, InterpreterOptions, Tensor, XNNPackDelegate, XNNPackDelegateOptions;

import '../constants.dart';
import '../types.dart';
import '../vision/detection.dart';
import 'frame.dart';

/// Reads frames: the model, or a fake in tests.
abstract class Detector {
  /// Whether the model gives the squares' positions, so the board can be found and cropped to.
  bool get locates;

  /// Reads [roi] of the upright frame (the whole frame when null), turned clockwise by [turns] quarter turns for the
  /// model. Positions come back in the frame's own pixels all the same.
  Future<Detection> detect(CameraFrame frame, Roi? roi, {int turns = 0});

  /// How long the last read took on the worker, in ms (crop and inference).
  double get lastMs;

  void close();
}

class RecorderException implements Exception {
  /// One of: not-ready, worker-stopped, unloaded, detection-failed.
  final String code;
  final String message;
  const RecorderException(this.code, this.message);
  @override
  String toString() => 'RecorderException($code): $message';
}

/// The ChessCam model, run on the CPU (XNNPACK) in a background isolate, so inference never blocks the UI.
class ChessModel implements Detector {
  final SendPort _send;
  final Isolate _isolate;
  final ReceivePort _receive;
  final Map<int, Completer<_WorkerResult>> _pending = {};
  int _nextId = 0;
  bool _closed = false;
  @override
  final bool locates;
  @override
  double lastMs = 0;

  /// Of [lastMs], the time spent turning the camera frame into the model's input.
  double lastConvertMs = 0;

  /// Whether to send back the 320x320 image the model read with each detection (for debug views). Costs a copy of
  /// 400 KB a read.
  bool keepInput = false;

  /// The input tensor's type, e.g. uint8 or float32, as the model file declares it.
  final String inputType;

  ChessModel._(this._send, this._isolate, this._receive, this.locates, this.inputType) {
    _receive.listen((message) {
      if (message is _WorkerResult) {
        _pending.remove(message.id)?.complete(message);
      } else if (message is List && message.length == 2) {
        // Isolate error: [error, stack]
        _fail(RecorderException('worker-stopped', '${message[0]}'));
      }
    });
  }

  /// Loads the model from a Flutter asset.
  static Future<ChessModel> fromAsset(String asset, {int threads = 4}) async {
    final data = await rootBundle.load(asset);
    return fromBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), threads: threads);
  }

  /// Loads the model from the bytes of a .tflite file.
  static Future<ChessModel> fromBytes(Uint8List bytes, {int threads = 4}) async {
    final receive = ReceivePort();
    final ready = Completer<List<Object?>>();
    late StreamSubscription sub;
    sub = receive.listen((m) {
      if (!ready.isCompleted) ready.complete(m as List<Object?>);
    });
    final isolate = await Isolate.spawn(_worker, [receive.sendPort, TransferableTypedData.fromList([bytes]), threads],
        onError: receive.sendPort, debugName: 'chesscam-model');
    final hello = await ready.future;
    await sub.cancel();
    if (hello[0] == 'error') {
      isolate.kill();
      receive.close();
      throw RecorderException('detection-failed', 'Model failed to load: ${hello[1]}');
    }
    // A new port for results, as a ReceivePort can only be listened to once
    final results = ReceivePort();
    receive.close();
    isolate.addErrorListener(results.sendPort);
    (hello[1] as SendPort).send(results.sendPort);
    return ChessModel._(hello[1] as SendPort, isolate, results, hello[2] as bool, hello[3] as String);
  }

  void _fail(RecorderException error) {
    _closed = true;
    for (final c in _pending.values) {
      c.completeError(error);
    }
    _pending.clear();
  }

  @override
  Future<Detection> detect(CameraFrame frame, Roi? roi, {int turns = 0}) async {
    if (_closed) throw const RecorderException('unloaded', 'The model was unloaded');
    final id = _nextId++;
    final completer = Completer<_WorkerResult>();
    _pending[id] = completer;
    _send.send(_WorkerRequest(id, frame, roi, null, keepInput, turns));
    final r = await completer.future;
    if (r.error != null) throw RecorderException('detection-failed', r.error!);
    lastMs = r.ms;
    lastConvertMs = r.convertMs;
    if (r.centroids != null) turnPointsBack(r.centroids!, 2, turns);
    if (r.positions != null) turnPointsBack(r.positions!, 3, turns);
    final rect = roi ?? Roi(0, 0, frame.uprightWidth.toDouble(), frame.uprightHeight.toDouble());
    return toDetection(ModelOutputs(r.probs!, r.centroids, r.positions), rect, input: r.input);
  }

  /// Runs the model on model input that is already prepared (320x320 RGBA), e.g. to compare with the original library
  /// on the same picture. Returns the raw outputs.
  Future<ModelOutputs> runRaw(Uint8List rgba) async {
    final id = _nextId++;
    final completer = Completer<_WorkerResult>();
    _pending[id] = completer;
    _send.send(_WorkerRequest(id, null, null, rgba));
    final r = await completer.future;
    if (r.error != null) throw RecorderException('detection-failed', r.error!);
    return ModelOutputs(r.probs!, r.centroids, r.positions);
  }

  @override
  void close() {
    if (_closed) return;
    _fail(const RecorderException('unloaded', 'The model was unloaded'));
    _isolate.kill(priority: Isolate.immediate);
    _receive.close();
  }
}

class _WorkerRequest {
  final int id;
  final CameraFrame? frame;
  final Roi? roi;
  final Uint8List? rgba;
  final bool keepInput;
  final int turns;
  const _WorkerRequest(this.id, this.frame, this.roi, [this.rgba, this.keepInput = false, this.turns = 0]);
}

class _WorkerResult {
  final int id;
  final Float32List? probs, centroids, positions;
  final String? error;
  final double ms;
  final double convertMs;
  final Uint8List? input;
  const _WorkerResult(this.id, this.probs, this.centroids, this.positions, this.error, this.ms,
      [this.convertMs = 0, this.input]);
}

const int _numProbs = 64 * 13;

Future<void> _worker(List<Object> args) async {
  final reply = args[0] as SendPort;
  final bytes = (args[1] as TransferableTypedData).materialize().asUint8List();
  final threads = args[2] as int;
  late Interpreter interpreter;
  late Tensor input;
  late String inputType;
  try {
    final options = InterpreterOptions()..threads = threads;
    options.addDelegate(XNNPackDelegate(options: XNNPackDelegateOptions(numThreads: threads)));
    interpreter = Interpreter.fromBuffer(bytes, options: options);
    interpreter.allocateTensors();
    input = interpreter.getInputTensor(0);
    inputType = input.type.toString().split('.').last;
    final shape = input.shape;
    if (shape.length != 4 || shape[1] != modelSize || shape[2] != modelSize) {
      throw StateError('Unexpected input shape $shape');
    }
  } catch (e) {
    reply.send(['error', '$e']);
    return;
  }

  // Runs the model on 320x320 RGBA bytes
  List<Float32List> run(Uint8List rgba) {
    final channels = input.shape[3];
    if (inputType == 'uint8') {
      if (channels == 4) {
        input.data = rgba;
      } else {
        final rgb = Uint8List(modelSize * modelSize * channels);
        for (var i = 0, j = 0; i < rgba.length; i += 4, j += channels) {
          for (var c = 0; c < channels; c++) {
            rgb[j + c] = rgba[i + c];
          }
        }
        input.data = rgb;
      }
    } else {
      // A float model: pixel values 0..255, as the original library hands it bytes
      final f = Float32List(modelSize * modelSize * channels);
      for (var i = 0, j = 0; i < rgba.length; i += 4, j += channels) {
        for (var c = 0; c < channels; c++) {
          f[j + c] = rgba[i + c].toDouble();
        }
      }
      input.data = f.buffer.asUint8List();
    }
    interpreter.invoke();
    return [
      for (final t in interpreter.getOutputTensors())
        Float32List.fromList(t.data.buffer.asFloat32List(t.data.offsetInBytes, t.data.lengthInBytes ~/ 4))
    ];
  }

  (Float32List?, Float32List?, Float32List?) sort(List<Float32List> outputs) {
    Float32List? find(int n) {
      for (final o in outputs) {
        if (o.length == n) return o;
      }
      return null;
    }

    return (find(_numProbs), find(64 * 2), find(64 * 3));
  }

  // Warm up, and see whether the model locates the squares
  bool locates;
  try {
    final (probs, _, positions) = sort(run(Uint8List(modelSize * modelSize * 4)));
    if (probs == null) throw StateError('Model has no square probabilities');
    locates = positions != null;
  } catch (e) {
    reply.send(['error', '$e']);
    return;
  }

  final requests = ReceivePort();
  reply.send(['ready', requests.sendPort, locates, inputType]);
  SendPort? results;
  await for (final message in requests) {
    if (message is SendPort) {
      results = message;
      continue;
    }
    final req = message as _WorkerRequest;
    final sw = Stopwatch()..start();
    try {
      final rgba = req.rgba ?? turnImage(frameToModelInput(req.frame!, req.roi), req.turns);
      final convertMs = sw.elapsedMicroseconds / 1000;
      final (probs, centroids, positions) = sort(run(rgba));
      results!.send(_WorkerResult(req.id, probs, centroids, positions, null, sw.elapsedMicroseconds / 1000, convertMs,
          req.keepInput ? rgba : null));
    } catch (e) {
      results!.send(_WorkerResult(req.id, null, null, null, '$e', sw.elapsedMicroseconds / 1000));
    }
  }
}

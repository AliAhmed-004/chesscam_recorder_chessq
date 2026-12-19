import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../constants.dart';

/// Writes the images the model read to a file next to the game log, so a recorded game can be read again offline (with
/// other settings or another model). Encoding and writing happen in their own isolate, so they don't hold up reading.
///
/// Format, little-endian records: f64 clock ms (the same as the read's in the game log), u32 byte length, JPEG.
class ImageLog {
  /// Images waiting to be written before new ones are dropped, so a slow disk can't fill the memory.
  static const int maxPending = 30;

  final String path;
  final SendPort _send;
  final ReceivePort _receive;
  int _pending = 0;

  /// Images written so far.
  int written = 0;

  /// Images dropped because the writer fell behind.
  int dropped = 0;

  /// Why writing stopped, if it failed.
  String? error;
  bool _closing = false;
  final Future<void> Function() _done;

  ImageLog._(this.path, this._send, this._receive, this._done);

  static Future<ImageLog> create(String path, {int quality = 95}) async {
    await File(path).parent.create(recursive: true);
    final receive = ReceivePort();
    final messages = receive.asBroadcastStream();
    final ended = messages.firstWhere((m) => m == null, orElse: () => null);
    final first = messages.first;
    await Isolate.spawn(_write, (receive.sendPort, path, quality),
        onError: receive.sendPort, onExit: receive.sendPort, debugName: 'image-log');
    final hello = await first;
    if (hello is! SendPort) {
      receive.close();
      throw FileSystemException('Could not open the image log: ${hello is List ? hello[0] : hello}', path);
    }
    final log = ImageLog._(path, hello, receive, () => ended);
    messages.listen((m) {
      if (m == true) {
        log._pending--;
        log.written++;
      } else if (m is List) {
        log.error = '${m[0]}';
      }
    });
    return log;
  }

  /// Queues a 320x320 RGBA image read at [clock].
  void add(Uint8List rgba, double clock) {
    if (_closing || error != null) return;
    if (_pending >= maxPending) {
      dropped++;
      return;
    }
    _pending++;
    _send.send((clock, TransferableTypedData.fromList([rgba])));
  }

  /// Writes what is still queued and closes the file.
  Future<void> close() async {
    if (_closing) return;
    _closing = true;
    _send.send(null);
    await _done();
    _receive.close();
  }
}

Future<void> _write((SendPort, String, int) args) async {
  final (reply, path, quality) = args;
  final file = File(path).openSync(mode: FileMode.write);
  final requests = ReceivePort();
  reply.send(requests.sendPort);
  await for (final message in requests) {
    if (message == null) break;
    final (clock, data) = message as (double, TransferableTypedData);
    final image = img.Image.fromBytes(
        width: modelSize, height: modelSize, bytes: data.materialize(), numChannels: 4, order: img.ChannelOrder.rgba);
    final jpeg = img.encodeJpg(image, quality: quality, chroma: img.JpegChroma.yuv444);
    final head = ByteData(12)
      ..setFloat64(0, clock, Endian.little)
      ..setUint32(8, jpeg.length, Endian.little);
    file.writeFromSync(head.buffer.asUint8List());
    file.writeFromSync(jpeg);
    reply.send(true);
  }
  file.closeSync();
  requests.close();
}

/// One image read back from an image log.
class LogImage {
  final double clock;
  final Uint8List jpeg;
  const LogImage(this.clock, this.jpeg);
}

/// Reads an image log one image at a time, as a long game's doesn't fit in memory comfortably. Stops at a record cut
/// short, as the last one is when the app is killed.
Iterable<LogImage> readImageLog(File file) sync* {
  final f = file.openSync();
  try {
    while (true) {
      final head = f.readSync(12);
      if (head.length < 12) return;
      final b = ByteData.sublistView(head);
      final length = b.getUint32(8, Endian.little);
      final jpeg = f.readSync(length);
      if (jpeg.length < length) return;
      yield LogImage(b.getFloat64(0, Endian.little), jpeg);
    }
  } finally {
    f.closeSync();
  }
}

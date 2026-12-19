import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../vision/detection.dart';

/// Writes every read and every game update to a file, so a recorded game can be replayed through the tracker
/// offline (tool/replay_log.dart) to see where it went wrong.
///
/// Format, little-endian records:
/// - frame (1): u8 1, f64 clock ms, u8 used, f32 x 832 probs (FEN square order, model class order),
///   f32 x 4 rect (x, y, w, h), u8 has board, then if so f32 x 8 corners, i32 inliers, f32 sigma
/// - game (2): u8 2, f64 clock ms, u32 byte length, UTF-8 numbered moves
class GameLog {
  final IOSink _sink;
  final String path;
  int frames = 0;

  GameLog._(this._sink, this.path);

  static Future<GameLog> create(String path) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    return GameLog._(file.openWrite(), path);
  }

  void frame(Detection d, bool used, double clock) {
    final probs = d.probs;
    if (probs == null) return;
    final board = d.board;
    final size = 1 + 8 + 1 + 832 * 4 + 16 + 1 + (board == null ? 0 : 32 + 4 + 4);
    final b = ByteData(size);
    var o = 0;
    b.setUint8(o, 1);
    o += 1;
    b.setFloat64(o, clock, Endian.little);
    o += 8;
    b.setUint8(o, used ? 1 : 0);
    o += 1;
    for (var i = 0; i < 832; i++) {
      b.setFloat32(o, probs[i], Endian.little);
      o += 4;
    }
    final r = d.rect;
    for (final v in [r?.x ?? 0, r?.y ?? 0, r?.width ?? 0, r?.height ?? 0]) {
      b.setFloat32(o, v, Endian.little);
      o += 4;
    }
    b.setUint8(o, board == null ? 0 : 1);
    o += 1;
    if (board != null) {
      for (final c in board.corners) {
        b.setFloat32(o, c[0], Endian.little);
        b.setFloat32(o + 4, c[1], Endian.little);
        o += 8;
      }
      b.setInt32(o, board.inliers, Endian.little);
      b.setFloat32(o + 4, board.sigma, Endian.little);
    }
    _sink.add(b.buffer.asUint8List());
    frames++;
  }

  void game(String moves, double clock) {
    final text = utf8.encode(moves);
    final b = ByteData(13);
    b.setUint8(0, 2);
    b.setFloat64(1, clock, Endian.little);
    b.setUint32(9, text.length, Endian.little);
    _sink.add(b.buffer.asUint8List());
    _sink.add(text);
  }

  Future<void> close() async {
    await _sink.flush();
    await _sink.close();
  }
}

/// One record read back from a log.
sealed class LogRecord {
  final double clock;
  const LogRecord(this.clock);
}

class LogFrame extends LogRecord {
  final bool used;
  final Float32List probs;
  final List<double> rect;
  final List<List<double>>? corners;
  final int? inliers;
  final double? sigma;
  const LogFrame(super.clock, this.used, this.probs, this.rect, this.corners, this.inliers, this.sigma);
}

class LogGame extends LogRecord {
  final String moves;
  const LogGame(super.clock, this.moves);
}

/// Reads a log written by [GameLog]. A record cut short at the end, as when the app is killed, is left out.
List<LogRecord> readGameLog(Uint8List bytes) {
  final b = ByteData.sublistView(bytes);
  final records = <LogRecord>[];
  var o = 0;
  while (o < bytes.length) {
    if (o + _recordLength(b, o) > bytes.length) break;
    final type = b.getUint8(o);
    final clock = b.getFloat64(o + 1, Endian.little);
    o += 9;
    if (type == 1) {
      final used = b.getUint8(o) == 1;
      o += 1;
      final probs = Float32List(832);
      for (var i = 0; i < 832; i++) {
        probs[i] = b.getFloat32(o, Endian.little);
        o += 4;
      }
      final rect = [for (var i = 0; i < 4; i++) b.getFloat32(o + 4 * i, Endian.little).toDouble()];
      o += 16;
      final hasBoard = b.getUint8(o) == 1;
      o += 1;
      List<List<double>>? corners;
      int? inliers;
      double? sigma;
      if (hasBoard) {
        corners = [
          for (var i = 0; i < 4; i++)
            [b.getFloat32(o + 8 * i, Endian.little).toDouble(), b.getFloat32(o + 8 * i + 4, Endian.little).toDouble()]
        ];
        o += 32;
        inliers = b.getInt32(o, Endian.little);
        sigma = b.getFloat32(o + 4, Endian.little).toDouble();
        o += 8;
      }
      records.add(LogFrame(clock, used, probs, rect, corners, inliers, sigma));
    } else if (type == 2) {
      final len = b.getUint32(o, Endian.little);
      o += 4;
      records.add(LogGame(clock, utf8.decode(bytes.sublist(o, o + len))));
      o += len;
    } else {
      throw FormatException('Unknown record type $type at ${o - 9}');
    }
  }
  return records;
}

// The length of the record at [o], or more than is left when it is cut short before its length can be known
int _recordLength(ByteData b, int o) {
  final left = b.lengthInBytes - o;
  switch (b.getUint8(o)) {
    case 1:
      const fixed = 1 + 8 + 1 + 832 * 4 + 16 + 1;
      if (left < fixed) return fixed;
      return b.getUint8(o + fixed - 1) == 1 ? fixed + 40 : fixed;
    case 2:
      return left < 13 ? 13 : 13 + b.getUint32(o + 9, Endian.little);
    default:
      return 0; // An unknown type is reported by the reader
  }
}

/// The model's best label for each square, as a FEN board (pieces only), e.g. for comparing with the game.
String argmaxBoard(List<double> probs) {
  const symbols = ['.', 'P', 'N', 'B', 'R', 'Q', 'K', 'p', 'n', 'b', 'r', 'q', 'k'];
  final rows = <String>[];
  for (var rank = 0; rank < 8; rank++) {
    final buf = StringBuffer();
    var empty = 0;
    for (var file = 0; file < 8; file++) {
      final i = rank * 8 + file;
      var best = 0;
      for (var j = 1; j < 13; j++) {
        if (probs[i * 13 + j] > probs[i * 13 + best]) best = j;
      }
      if (best == 0) {
        empty++;
      } else {
        if (empty > 0) buf.write(empty);
        empty = 0;
        buf.write(symbols[best]);
      }
    }
    if (empty > 0) buf.write(empty);
    rows.add(buf.toString());
  }
  return rows.join('/');
}

/// Shortcut used by the replay tool and tests.
Detection detectionFromLog(LogFrame f) => Detection(toUpdate(f.probs), null, null, probs: f.probs);

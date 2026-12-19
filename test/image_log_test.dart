import 'dart:io';
import 'dart:typed_data';

import 'package:chesscam_recorder/chesscam_recorder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('imagelog'));
  tearDown(() => dir.delete(recursive: true));

  Uint8List picture(int shade) {
    final rgba = Uint8List(modelSize * modelSize * 4);
    for (var i = 0; i < rgba.length; i += 4) {
      rgba[i] = shade;
      rgba[i + 1] = (i ~/ 4 % modelSize) * 255 ~/ (modelSize - 1);
      rgba[i + 2] = 40;
      rgba[i + 3] = 255;
    }
    return rgba;
  }

  test('images come back in order, close to the originals', () async {
    final log = await ImageLog.create('${dir.path}/logs/g.images');
    for (var i = 0; i < 5; i++) {
      log.add(picture(50 * i), 100.5 * i);
    }
    await log.close();
    expect(log.error, isNull);
    expect(log.written, 5);
    final back = readImageLog(File(log.path)).toList();
    expect([for (final i in back) i.clock], [0, 100.5, 201, 301.5, 402]);
    for (var i = 0; i < 5; i++) {
      final decoded = img.decodeJpg(back[i].jpeg)!;
      expect(decoded.width, modelSize);
      final got = decoded.getBytes(order: img.ChannelOrder.rgba);
      final want = picture(50 * i);
      final stride = got.length ~/ (modelSize * modelSize);
      var worst = 0;
      for (var k = 0; k < modelSize * modelSize; k++) {
        for (var c = 0; c < 3; c++) {
          final d = (got[k * stride + c] - want[k * 4 + c]).abs();
          if (d > worst) worst = d;
        }
      }
      expect(worst, lessThanOrEqualTo(8));
    }
  });

  test('drops images rather than queue without end', () async {
    final log = await ImageLog.create('${dir.path}/g.images');
    for (var i = 0; i < ImageLog.maxPending + 10; i++) {
      log.add(picture(0), i.toDouble());
    }
    expect(log.dropped, 10);
    await log.close();
    expect(readImageLog(File(log.path)).length, ImageLog.maxPending);
  });

  test('a file that cannot be opened is an error, not a hang', () async {
    await Directory('${dir.path}/taken').create();
    await expectLater(ImageLog.create('${dir.path}/taken'), throwsA(isA<FileSystemException>()));
  });

  test('a log cut short keeps its whole records', () async {
    final log = await ImageLog.create('${dir.path}/g.images');
    log.add(picture(1), 1);
    log.add(picture(2), 2);
    await log.close();
    final bytes = File(log.path).readAsBytesSync();
    File(log.path).writeAsBytesSync(bytes.sublist(0, bytes.length - 10));
    expect(readImageLog(File(log.path)).length, 1);
  });
}

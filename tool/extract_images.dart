// Writes the images of an image log (ImageLog) out as JPEG files named by their clock in ms.
// Usage: dart run tool/extract_images.dart <images file> <output folder> [--every N]
import 'dart:io';

import 'package:chesscam_recorder/src/flutter/image_log.dart';

void main(List<String> args) {
  final everyIndex = args.indexOf('--every');
  final every = everyIndex >= 0 ? int.parse(args[everyIndex + 1]) : 1;
  final out = Directory(args[1])..createSync(recursive: true);
  var n = 0, saved = 0;
  for (final image in readImageLog(File(args[0]))) {
    if (n++ % every != 0) continue;
    File('${out.path}/${image.clock.round().toString().padLeft(8, '0')}.jpg').writeAsBytesSync(image.jpeg);
    saved++;
  }
  stdout.writeln('$saved of $n images written to ${out.path}');
}

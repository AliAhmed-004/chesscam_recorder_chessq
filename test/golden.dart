import 'dart:convert';
import 'dart:io';

/// Reads a golden file made by tool/make_golden.mjs from the original TypeScript library.
dynamic golden(String name) {
  final plain = File('test/golden/$name.json');
  if (plain.existsSync()) return jsonDecode(plain.readAsStringSync());
  final bytes = File('test/golden/$name.json.gz').readAsBytesSync();
  return jsonDecode(utf8.decode(gzip.decode(bytes)));
}

List<int> ints(dynamic list) => (list as List).cast<num>().map((n) => n.toInt()).toList();

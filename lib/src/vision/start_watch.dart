import '../constants.dart';

/// How many squares may read wrongly in the start position, and how many reads in a row must show it.
const int _startMisreads = 4;
const int _startReads = 3;

/// Waits for the pieces to be set up, so what a last game left on the board isn't taken for moves. Not in the
/// TypeScript library.
class StartWatch {
  int _reads = 0;

  /// The squares (a1 is 0) that don't show the start position, by there being a piece and its colour.
  List<int> wrong = const [];

  /// Whether the board has been set up, after this read: a 64x13 state in square order.
  bool update(List<List<double>> update, List<int> labels) {
    wrong = [
      for (var square = 0; square < 64; square++)
        if (_kind(update[square]) != _kindOf(labels[square])) square
    ];
    _reads = wrong.length <= _startMisreads ? _reads + 1 : 0;
    return _reads >= _startReads;
  }

  static int _kindOf(int label) => label == emptyLabel ? 2 : (label < 6 ? 0 : 1);

  static int _kind(List<double> reading) {
    var best = 0;
    for (var l = 1; l < numLabels; l++) {
      if (reading[l] > reading[best]) best = l;
    }
    return _kindOf(best);
  }
}

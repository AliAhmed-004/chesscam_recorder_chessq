/// How many reads to know the usual fit from, at least and at most.
const int _known = 20;
const int _span = 120;

/// A fit this many times looser than usual is off, but never one tighter than [_loose] (in squares).
const double _worse = 1.7;
const double _loose = 0.2;

/// Tells reads whose board fits far worse than it has been: the board or the phone was knocked, and until the crop
/// follows, pieces are read on the squares beside their own. The usual fit is the median of the last reads, so when the
/// board stays harder to read, its reads count again after a while.
class FitWatch {
  final List<double> _recent = [];

  /// Whether to leave out a read with this fit ([BoardFit.sigma]).
  bool off(double sigma) {
    final sorted = [..._recent]..sort();
    final off = _recent.length >= _known && sigma > _loose && sigma > _worse * sorted[sorted.length ~/ 2];
    _recent.add(sigma);
    if (_recent.length > _span) _recent.removeAt(0);
    return off;
  }
}

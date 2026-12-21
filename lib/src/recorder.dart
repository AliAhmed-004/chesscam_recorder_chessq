import 'dart:async';
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart' show Board, Square;
import 'package:meta/meta.dart';

import 'chess/game_board.dart';
import 'constants.dart';
import 'flutter/frame.dart';
import 'flutter/model.dart';
import 'game.dart';
import 'types.dart';
import 'vision/auto_crop.dart';
import 'vision/bayesian_tracker.dart';
import 'vision/beam_tracker.dart';
import 'vision/board_fit.dart';
import 'vision/detection.dart';
import 'vision/fit_watch.dart';
import 'vision/start_watch.dart';
import 'vision/take_back_watch.dart';
import 'vision/turn_watch.dart';

/// Timing of one frame read, for profiling.
class FrameStats {
  /// Time on the worker: crop + inference, for each read of the frame (two while the board is looked for).
  final List<double> workerMs;

  /// Time in the tracker, in ms.
  final double trackerMs;

  /// Histories the tracker follows.
  final int histories;

  /// Whether the read was used for moves (a good fit of the board's crop).
  final bool used;

  const FrameStats(this.workerMs, this.trackerMs, this.histories, this.used);
}

/// [BayesianOptions.takeBackChance] and [BayesianOptions.undoChance] with [ChessRecorder.corrections]: on recorded games, the most that changed no game
/// for the worse.
const double correctionChance = 1e-5;

/// [BayesianOptions.mistakeChance] with [ChessRecorder.tolerant]: from 0.05 to 0.3 all recorded games with known moves
/// come out right.
const double modelMistakeChance = 0.1;

/// How many frames to read all four ways up before settling on one.
const int _uprightFrames = 3;

/// The worst score a frame may have, best way up, to choose by (a wrong square costs up to 4.6): with other pieces on the
/// board than the game's, no way up fits it, and the best of them is chance.
const double _uprightScore = -40;

/// Reads moves off a board in camera frames. Feed it every camera frame with [addFrame]; it reads at most [maxFps] a
/// second and skips frames while a read is under way. Starts paused: call [start]. A port of the TypeScript library's
/// createRecorder.
class ChessRecorder {
  final Detector detector;
  final bool timed;

  /// Whether to turn the picture so the pieces stand up in it, as the model needs: from the side of the board they lie
  /// down, and it misses many. Found by reading the board all four ways and keeping the one that fits the game best,
  /// each time the crop changes. Not in the TypeScript library, so off by default.
  final bool upright;

  /// Whether a player may correct the last move on the board before the reply: by moving the same piece elsewhere, or by
  /// putting it back and moving another. Not in the TypeScript library, so off by default.
  final bool corrections;

  /// Whether to wait, at the start of a game, until the board shows its start position. Not in the TypeScript library,
  /// so off by default.
  final bool waitForStart;

  /// Whether to watch for one side moving twice in a row, and hold the game there ([extraTurn]) instead of making up a
  /// move between. Not in the TypeScript library, so off by default.
  final bool watchTurns;

  /// Whether to watch for moves taken back on the board, two to six half-moves at once, and give the game back to the
  /// position the pieces were set back to ([onTakeBack]). Not in the TypeScript library, so off by default.
  final bool watchTakeBacks;

  /// Whether to allow for the model's mistakes: one piece steadily taken for another, and reads that are off just after
  /// the board or the phone is knocked. Not in the TypeScript library, so off by default.
  final bool tolerant;

  /// Told the squares that don't show the start position while waiting for it, and null once it is there.
  void Function(List<int>? wrong)? onWaiting;

  /// Told when a move out of turn is seen, and null once the board is in order again.
  void Function(ExtraTurn? extra)? onExtraTurn;

  /// Moves were taken back on the board; the game is now [game].
  void Function(Game game)? onTakeBack;

  /// Reads a second, at most.
  double maxFps;

  /// The game, whenever the moves change. A later update may replace recent moves, so show the whole game each time.
  void Function(Game game)? onUpdate;

  /// The read rate about once a second while running, and null once it stops.
  void Function(double? fps)? onFps;

  /// The crop the recorder chose itself, when it changes: null while it looks for the board.
  void Function(Roi? roi)? onRoi;

  /// The board's corners (in upright frame pixels) on each read with a good fit, else null.
  void Function(List<List<double>>? corners)? onBoard;

  /// The board's corners clockwise from the region's top left, when the board turns.
  void Function(List<CornerName> corners)? onOrientation;

  /// A frame failed; reading carries on.
  void Function(RecorderException error)? onError;

  /// Timing of each read.
  void Function(FrameStats stats)? onStats;

  /// Every read, with whether its pieces were used for moves and the recording clock (ms) it was read at.
  void Function(Detection detection, bool used, double clock)? onDetect;

  Roi? _roi;
  Game _game;
  late BeamTracker _tracker = _newTracker();
  final TurnWatch _turnWatch = TurnWatch();
  final TakeBackWatch _takeBackWatch = TakeBackWatch();
  final FitWatch _fitWatch = FitWatch();
  StartWatch? _startWatch;
  double _turnedAt = 0;
  final AutoCrop _autoCrop = AutoCrop();
  Roi? _autoRoi;
  bool _playing = false;
  bool _running = false;
  bool _busy = false;
  bool _active = true;
  List<double>? _direction;
  // The quarter turns the model's picture is given, and while they are being chosen, the score of each and the frames
  // read so far
  int _turns = 0;
  List<double> _turnScores = List.filled(4, 0);
  int _turnFrames = 0;
  bool _turning = false;
  String _orientationKey = '';
  int _resets = 0;
  // A clock that runs only while recording, in ms: the tracker runs on it and moves are timed on it
  final Stopwatch _clock = Stopwatch();
  double _recordStart = 0;
  double _nextRunTime = 0;
  // Reads started since the rate was last reported
  double _fpsSince = 0;
  int _fpsFrames = 0;
  final Stopwatch _wall = Stopwatch()..start();
  // A clock to use instead of the recording clock, for tests
  final double Function()? _testClock;

  ChessRecorder({
    required this.detector,
    Roi? roi,
    String start = startFen,
    this.timed = true,
    this.maxFps = 8,
    this.upright = false,
    this.corrections = false,
    this.waitForStart = false,
    this.watchTurns = false,
    this.watchTakeBacks = false,
    this.tolerant = false,
    this.onWaiting,
    this.onExtraTurn,
    this.onTakeBack,
    this.onUpdate,
    this.onFps,
    this.onRoi,
    this.onBoard,
    this.onOrientation,
    this.onError,
    this.onStats,
    this.onDetect,
    @visibleForTesting double Function()? clock,
  })  : _roi = roi,
        _game = newGame(start),
        _testClock = clock {
    if (waitForStart) _startWatch = StartWatch();
  }

  Game get game => _game;
  bool get running => _running;
  bool get recording => _playing;

  /// The crop being read: the region given, or the one found, or null while looking.
  Roi? get currentRoi => _roi ?? _autoRoi;

  /// The quarter turns clockwise given to the picture before the model reads it.
  int get turns => _turns;

  /// Whether the board is still to show the start position.
  bool get waiting => _startWatch != null;

  /// The move out of turn now on the board, if any.
  ExtraTurn? get extraTurn => _turnWatch.extra;

  BeamTracker _newTracker() =>
      BeamTracker(
          trackerOptions: BayesianOptions(
              takeBackChance: corrections ? correctionChance : 0,
              undoChance: corrections ? correctionChance : 0,
              mistakeChance: tolerant ? modelMistakeChance : 0));

  double get _playClock => _testClock?.call() ?? _clock.elapsedMicroseconds / 1000;

  void start() {
    if (_playing) return;
    if (_game.lastMove.isEmpty) _recordStart = _playClock;
    _playing = true;
    _clock.start();
  }

  void pause() {
    _playing = false;
    _clock.stop();
    _stopped();
  }

  /// The board's region in upright frame pixels, or null to have the recorder find the board.
  void setRoi(Roi? roi) {
    _roi = roi;
    _resetAutoCrop();
    if (roi != null) _startTurning();
  }

  /// Changes the game other than by the board (a takeback, a correction); the tracker starts again from it.
  void setGame({required String moves, String? start, bool fromOpponent = false, List<double>? times}) {
    final s = start ?? _game.start;
    if (s == _game.start && moves == _game.moves && fromOpponent == _game.fromOpponent) return;
    final board = makeBoard(moves: moves, start: s);
    final kept = s == _game.start ? keptTimes(_game, board.moves) : <double>[];
    _game = Game(
        fen: board.fen,
        moves: board.moves,
        start: s,
        lastMove: board.lastMove,
        fromOpponent: fromOpponent,
        times: timed ? (times ?? kept) : const []);
    _clearTurns();
  }

  void _clearTurns() {
    final held = _turnWatch.extra != null;
    _turnWatch.reset();
    _takeBackWatch.reset();
    if (held) onExtraTurn?.call(null);
  }

  /// Starts a new game, and the tracker afresh.
  void reset([String? start]) {
    _game = newGame(start ?? _game.start);
    _tracker = _newTracker();
    _clearTurns();
    if (waitForStart) _startWatch = StartWatch();
    _recordStart = _playClock;
  }

  String pgn([Map<String, String> headers = const {}]) => makePgn(_game, headers);

  void dispose() {
    _active = false;
    pause();
  }

  void _resetAutoCrop() {
    _resets += 1;
    _autoCrop.reset();
    if (_autoRoi != null) {
      _autoRoi = null;
      onRoi?.call(null);
    }
    _direction = null;
    _orientationKey = '';
  }

  void _stopped() {
    if (_running) {
      onFps?.call(null);
      _fpsFrames = 0;
      _running = false;
    }
  }

  /// Takes a camera frame; reads it if recording, no read is under way and one is due.
  void addFrame(CameraFrame frame) {
    if (!_active || !_playing || _busy) return;
    final now = _wall.elapsedMicroseconds / 1000;
    if (now < _nextRunTime) return;
    final minFrameTime = 1000 / maxFps;
    _nextRunTime = (_nextRunTime + minFrameTime) > now + minFrameTime / 2 ? _nextRunTime + minFrameTime : now + minFrameTime / 2;
    _busy = true;
    _detectFrame(frame, now).catchError((Object e) {
      onError?.call(e is RecorderException ? e : RecorderException('detection-failed', '$e'));
    }).whenComplete(() => _busy = false);
  }

  /// Reads a frame now, ignoring the rate limit, and completes when it is done (for tests).
  @visibleForTesting
  Future<void> readFrame(CameraFrame frame) => _detectFrame(frame, _wall.elapsedMicroseconds / 1000);

  void _startTurning() {
    if (!upright || !detector.locates) return;
    _turning = true;
    _turnScores = List.filled(4, 0);
    _turnFrames = 0;
  }

  // Reads the frame all four ways up, scores each by how well it fits the game, and returns the best read
  Future<Detection> _chooseTurns(CameraFrame frame, Roi region, List<double> workerMs) async {
    final board = Board.parseFen(_game.fen.split(' ').first);
    final resets = _resets;
    Detection? best;
    var bestScore = double.negativeInfinity;
    final scores = List.filled(4, 0.0);
    for (var turns = 0; turns < 4; turns++) {
      final read = await detector.detect(frame, region, turns: turns);
      workerMs.add(detector.lastMs);
      if (_resets != resets) return read;
      var score = goodFit(read.board) ? 0.0 : -200.0;
      for (var square = 0; square < 64; square++) {
        final piece = board.pieceAt(Square(square));
        final p = read.update[square][piece == null ? emptyLabel : pieceToLabel(piece)];
        score += math.log(p > 0.01 ? p : 0.01);
      }
      scores[turns] = score;
      if (score > bestScore) {
        bestScore = score;
        best = read;
      }
    }
    // A frame that reads badly every way shows no board, or an arm over it. Before the pieces are set up, none of the
    // ways fits the game, so the turns stay as they are.
    if (_startWatch != null && !StartWatch.shows(best!.update, _labels(board))) {
      _turning = false;
      _turnedAt = _playClock;
    } else if (goodFit(best!.board)) {
      for (var turns = 0; turns < 4; turns++) {
        _turnScores[turns] += scores[turns];
      }
      if (++_turnFrames == _uprightFrames) {
        _turning = false;
        if (_turnScores.reduce(math.max) < _uprightFrames * _uprightScore) return best;
        // Only a clear gain changes the turns, so it doesn't flip between two that read alike
        for (var turns = 0; turns < 4; turns++) {
          if (_turnScores[turns] > _turnScores[_turns] + _uprightFrames) _turns = turns;
        }
      }
    }
    return best;
  }

  static List<int> _labels(Board board) => [
        for (var square = 0; square < 64; square++)
          board.pieceAt(Square(square)) == null ? emptyLabel : pieceToLabel(board.pieceAt(Square(square))!)
      ];

  // Whether the pieces are set up for the game
  bool _checkStart(List<List<double>> update, double clock) {
    final watch = _startWatch!;
    final board = Board.parseFen(_game.fen.split(' ').first);
    final ready = watch.update(update, _labels(board));
    if (ready) {
      _startWatch = null;
      // Now the board is known, so this choice counts
      _startTurning();
      _recordStart = clock;
      onWaiting?.call(null);
      return true;
    }
    onWaiting?.call(watch.wrong);
    // The right way up may not have been found yet, and the pieces not be readable without it
    if (!_turning && clock - _turnedAt > 3000) {
      _turnedAt = clock;
      _startTurning();
    }
    return false;
  }

  // Whether the board is at a position the game passed through a few moves ago: the game goes back to it once the board
  // has stayed there, and waits meanwhile
  bool _holdForTakeBack(List<List<double>> update, double clock) {
    final back = _takeBackWatch.update(update, clock, _game.start, _game.moves);
    if (back == null) return _takeBackWatch.pending;
    final board = makeBoard(moves: back, start: _game.start);
    _game = Game(
        fen: board.fen,
        moves: board.moves,
        start: _game.start,
        lastMove: board.lastMove,
        fromOpponent: false,
        times: timed ? keptTimes(_game, board.moves) : const []);
    _tracker = _newTracker();
    _clearTurns();
    onUpdate?.call(_game);
    onTakeBack?.call(_game);
    return true;
  }

  // Whether a move out of turn is on the board: the game goes back to before it, and waits
  bool _holdForTurn(List<List<double>> update, double clock) {
    final before = _turnWatch.extra;
    final extra = _turnWatch.update(update, clock, _game.start, _game.moves);
    if (extra != null && before == null) {
      if (extra.moves != _game.moves) {
        final board = makeBoard(moves: extra.moves, start: _game.start);
        _game = Game(
            fen: board.fen,
            moves: board.moves,
            start: _game.start,
            lastMove: board.lastMove,
            fromOpponent: false,
            times: timed ? keptTimes(_game, board.moves) : const []);
        onUpdate?.call(_game);
      }
      onExtraTurn?.call(extra);
    } else if (extra == null && before != null) {
      _tracker = _newTracker();
      onExtraTurn?.call(null);
    }
    return extra != null;
  }

  Future<void> _detectFrame(CameraFrame frame, double now) async {
    if (_fpsFrames == 0) {
      _fpsSince = now;
    } else if (now - _fpsSince >= 1000) {
      onFps?.call(1000 * _fpsFrames / (now - _fpsSince));
      _fpsSince = now;
      _fpsFrames = 0;
    }
    _fpsFrames += 1;

    final width = frame.uprightWidth.toDouble(), height = frame.uprightHeight.toDouble();
    final auto = _roi == null && detector.locates;
    final resetsBefore = _resets;
    final workerMs = <double>[];
    final region = auto ? _autoCrop.searchRoi() : _roi;
    final choosing = _turning && region != null;
    var detection = choosing
        ? await _chooseTurns(frame, region, workerMs)
        : await detector.detect(frame, region, turns: _turns);
    if (!choosing) workerMs.add(detector.lastMs);
    if (_resets != resetsBefore) return;
    final proposed = auto ? _autoCrop.propose(detection.board, width, height) : null;
    if (proposed != null) {
      detection = await detector.detect(frame, proposed, turns: _turns);
      workerMs.add(detector.lastMs);
      if (_resets != resetsBefore) return;
    }
    final update = detection.update;
    if (!update.every((row) => row.every((v) => v.isFinite))) return;
    if (!_active || !_playing) return;
    _running = true;
    final clock = _playClock;
    var useRead = true;
    if (auto && _roi == null) {
      useRead = _autoCrop.update(detection.board, width, height, clock);
      if (_autoCrop.roi != _autoRoi) {
        _autoRoi = _autoCrop.roi;
        if (_autoRoi != null) _startTurning();
        onRoi?.call(_autoRoi);
      }
    }
    List<double>? newDirection = detection.direction;
    if (detector.locates) {
      final good = goodFit(detection.board);
      newDirection = good ? boardDirection(detection.board!.corners) : null;
      onBoard?.call(good ? detection.board!.corners : null);
    }
    if (newDirection != null && newDirection.every((d) => d.isFinite)) {
      final nd = newDirection;
      _direction = _direction == null ? nd : [for (var i = 0; i < 2; i++) 0.5 * _direction![i] + 0.5 * nd[i]];
      final orientation = getOrientation(_direction!);
      final key = orientation.join(',');
      if (key != _orientationKey) {
        _orientationKey = key;
        onOrientation?.call(orientation);
      }
    }
    if (useRead && _startWatch != null) useRead = _checkStart(update, clock);
    if (useRead && tolerant && detection.board != null) useRead = !_fitWatch.off(detection.board!.sigma);
    onDetect?.call(detection, useRead, clock);
    if (!useRead) {
      onStats?.call(FrameStats(workerMs, 0, _tracker.historyCount, false));
      return;
    }
    final elapsed = timed ? clock - _recordStart : null;
    final sw = Stopwatch()..start();
    if ((watchTakeBacks && _holdForTakeBack(update, clock)) || (watchTurns && _holdForTurn(update, clock))) {
      onStats?.call(FrameStats(workerMs, sw.elapsedMicroseconds / 1000, _tracker.historyCount, true));
      return;
    }
    final shown =
        _tracker.update(update, clock, TrackedGame(start: _game.start, moves: _game.moves, fromOpponent: _game.fromOpponent));
    final trackerMs = sw.elapsedMicroseconds / 1000;
    if (shown != null) {
      final ago = shown.times.map((t) => t == null ? null : clock - t).toList();
      final board = shown.board;
      _game = Game(
          fen: board.fen,
          moves: board.moves,
          start: _game.start,
          lastMove: board.lastMove,
          fromOpponent: false,
          times: updateTimes(_game, board.moves, elapsed, ago));
      onUpdate?.call(_game);
    }
    onStats?.call(FrameStats(workerMs, trackerMs, _tracker.historyCount, true));
  }
}

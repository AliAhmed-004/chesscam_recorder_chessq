import 'dart:async';

import 'package:meta/meta.dart';

import 'chess/game_board.dart';
import 'constants.dart';
import 'flutter/frame.dart';
import 'flutter/model.dart';
import 'game.dart';
import 'types.dart';
import 'vision/auto_crop.dart';
import 'vision/beam_tracker.dart';
import 'vision/board_fit.dart';
import 'vision/detection.dart';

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

/// Reads moves off a board in camera frames. Feed it every camera frame with [addFrame]; it reads at most [maxFps] a
/// second and skips frames while a read is under way. Starts paused: call [start]. A port of the TypeScript library's
/// createRecorder.
class ChessRecorder {
  final Detector detector;
  final bool timed;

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
  BeamTracker _tracker = BeamTracker();
  final AutoCrop _autoCrop = AutoCrop();
  Roi? _autoRoi;
  bool _playing = false;
  bool _running = false;
  bool _busy = false;
  bool _active = true;
  List<double>? _direction;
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
        _testClock = clock;

  Game get game => _game;
  bool get running => _running;
  bool get recording => _playing;

  /// The crop being read: the region given, or the one found, or null while looking.
  Roi? get currentRoi => _roi ?? _autoRoi;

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
  }

  /// Starts a new game, and the tracker afresh.
  void reset([String? start]) {
    _game = newGame(start ?? _game.start);
    _tracker = BeamTracker();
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
    var detection = await detector.detect(frame, auto ? _autoCrop.searchRoi() : _roi);
    workerMs.add(detector.lastMs);
    if (_resets != resetsBefore) return;
    final proposed = auto ? _autoCrop.propose(detection.board, width, height) : null;
    if (proposed != null) {
      detection = await detector.detect(frame, proposed);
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
    onDetect?.call(detection, useRead, clock);
    if (!useRead) {
      onStats?.call(FrameStats(workerMs, 0, _tracker.historyCount, false));
      return;
    }
    final elapsed = timed ? clock - _recordStart : null;
    final sw = Stopwatch()..start();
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

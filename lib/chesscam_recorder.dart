/// Record chess games from a camera pointed at a real board, on-device. A Dart/Flutter port of
/// @chesscam/recorder (https://github.com/Pbatch/ChessCamRecorder).
library;

export 'src/chess/game_board.dart' show GameBoard, makeBoard, parseMoveText;
export 'src/constants.dart' show startFen, modelSize;
export 'src/flutter/camera.dart' show cameraFrameFromImage, uprightRotation;
export 'src/flutter/game_log.dart' show GameLog, readGameLog, LogRecord, LogFrame, LogGame, argmaxBoard;
export 'src/flutter/image_log.dart' show ImageLog, LogImage, readImageLog;
export 'src/flutter/frame.dart' show CameraFrame, frameToModelInput, rgbaToModelInput, turnImage, turnPointsBack;
export 'src/flutter/model.dart' show ChessModel, Detector, RecorderException;
export 'src/game.dart' show newGame, makePgn;
export 'src/recorder.dart' show ChessRecorder, FrameStats;
export 'src/types.dart' show Game, Roi, CornerName;
export 'src/vision/beam_tracker.dart' show BeamTracker, BeamMove, BeamOptions, TrackedGame;
export 'src/vision/bayesian_tracker.dart' show BayesianOptions;
export 'src/vision/board_fit.dart' show BoardFit, fitBoard, goodFit;
export 'src/vision/take_back_watch.dart' show TakeBackWatch;
export 'src/vision/turn_watch.dart' show ExtraTurn, TurnWatch;
export 'src/vision/detection.dart' show Detection, ModelOutputs, toUpdate, toDetection;

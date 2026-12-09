# chesscam_recorder

Record chess games from a camera pointed at a real board, on-device, in Flutter. A Dart port of
[@chesscam/recorder](https://github.com/Pbatch/ChessCamRecorder) (v0.4.4).

## What's ported, and how it's checked

| Part | Source | Checked against the TS library |
|---|---|---|
| Move pairs, game board, PGN | `chess/`, `game.ts` (rules from [dartchess](https://pub.dev/packages/dartchess)) | Every pair on 8 positions (castling, en passant, promotions, mate); PGN text |
| `BayesianTracker`, `BeamTracker` | `vision/` | Same games at the same frames, with the same move times, on 4 synthetic replays (hands over the board, a flipped read, quick exchanges) |
| Board fit, `AutoCrop`, output decoding | `vision/board.ts`, `autoCrop.ts`, `model.ts` | Corners/inliers/sigma within 1e-6 on 30 fits; crop decisions over a sequence |
| Model | `chesscam-mobilenetv4-320-v3-cal-fp16.tflite` | Same 320×320 image: probabilities within 1.1e-4 of LiteRT.js, same top label on all 64 squares |
| Recorder loop | `recorder.ts` | Replayed game through a fake model |

Golden data comes from the original library: `node tool/make_golden.mjs ../ChessCamRecorder` (needs its `dist/` built).
Play mode (`playTracker.ts`) isn't ported.

## Differences from the web library

- **Frames**: camera frames (YUV 4:2:0) are turned upright and cropped to 320×320 RGBA in the model's isolate, with
  area-averaged downscaling to approximate the browser canvas's high-quality smoothing.
- **Inference**: LiteRT `Interpreter` with XNNPACK on 4 CPU threads, in a background isolate. The model takes uint8
  input, and Android's GPU path (`CompiledModel`) only takes float input, so it runs on the CPU.
- **Frame rate**: frame-driven, capped at `maxFps` (default 8, the web library's is 4). The tracker scales evidence by the
  time between frames, so a higher rate mostly helps it catch brief clear views between hand movements.

## Use

```dart
final model = await ChessModel.fromAsset('assets/models/chesscam.tflite');
final recorder = ChessRecorder(
  detector: model,
  onUpdate: (game) => print(game.moves), // show the whole game each time: recent moves may be corrected
);
await camera.startImageStream((image) =>
    recorder.addFrame(cameraFrameFromImage(image, uprightRotation(camera.description, DeviceOrientation.portraitUp), 0)));
recorder.start();
// ...
recorder.pause();
print(recorder.pgn({'White': 'Alice', 'Black': 'Bob'}));
```

Use `ImageFormatGroup.yuv420` and `ResolutionPreset.high` (720p).

## Tests

```
flutter test                                                   # parity tests
CHESSCAM_MODEL=path/to/chesscam.tflite flutter test test/model # runs the real model on the host
```

## Licence

The ported code follows the original's MIT licence. The model is **not** included: it's under the PolyForm
Noncommercial License 1.0.0, so commercial use needs a separate licence from its author.

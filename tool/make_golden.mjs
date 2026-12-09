// Generates golden data from the original TypeScript library (ChessCamRecorder's dist/), which the Dart port's tests
// must reproduce exactly. Usage: node tool/make_golden.mjs <path to ChessCamRecorder>
import { writeFileSync } from "node:fs";
import { gzipSync } from "node:zlib";
import { resolve } from "node:path";

const root = resolve(process.argv[2] ?? "../ChessCamRecorder");
const lib = async (p) => import(resolve(root, "dist", p));
const { Position } = await lib("rules/position.js");
const { getMovesPairs } = await lib("chess/moves.js");
const { BeamTracker } = await lib("vision/beamTracker.js");
const { BayesianTracker } = await lib("vision/bayesianTracker.js");
const { toUpdate } = await lib("vision/model.js").catch(() => ({}));
const { fitBoard } = await lib("vision/board.js");
const { AutoCrop } = await lib("vision/autoCrop.js");
const { GameBoard } = await lib("chess/board.js");
const { makePgn } = await lib("game.js");
// Large files are gzipped, and the tests read them either way
const out = (name, data) => name.endsWith(".gz")
  ? writeFileSync(resolve("test/golden", name), gzipSync(JSON.stringify(data), { level: 9 }))
  : writeFileSync(resolve("test/golden", name), JSON.stringify(data));

// Deterministic random numbers
let seed = 12345;
const rand = () => {
  seed = (seed * 1103515245 + 12345) % 2147483648;
  return seed / 2147483648;
};

// 1. Moves pairs from positions covering castling, en passant, promotions, checks
const fens = [
  "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
  "r3k2r/pppq1ppp/2npbn2/2b1p3/2B1P3/2NPBN2/PPPQ1PPP/R3K2R w KQkq - 4 8",
  "r3k2r/pppq1ppp/2npbn2/2b1p3/2B1P3/2NPBN2/PPPQ1PPP/R3K2R b KQkq - 4 8",
  "rnbqkbnr/ppp1p1pp/8/3pPp2/8/8/PPPP1PPP/RNBQKBNR w KQkq f6 0 3",
  "8/1P4k1/8/8/8/8/6Kp/8 w - - 0 1",
  "8/1P4k1/8/8/8/8/6Kp/8 b - - 0 1",
  "4k3/8/8/8/8/8/8/R3K2R w KQ - 0 1",
  "7k/5Q2/6K1/8/8/8/8/8 w - - 0 1",
];
out("moves_pairs.json.gz", fens.map((fen) => ({
  fen,
  pairs: getMovesPairs(Position.fromFen(fen)).map((p) => [p.move1.san, p.move1.uci, p.move1.from, p.move1.to,
    p.move1.targets, p.move2?.uci ?? null, p.moves?.from ?? null, p.moves?.to ?? null, p.moves?.targets ?? null])
})));

// 2. Tracker replays: synthetic model outputs of real games, with noise, hands over the board and quick exchanges
const LABELS = ["b", "k", "n", "p", "q", "r", "B", "K", "N", "P", "Q", "R", "."];
const labelOf = (piece) => (piece === undefined) ? 12
  : ((piece.color === "white") ? 6 : 0) + ["bishop", "king", "knight", "pawn", "queen", "rook"].indexOf(piece.role);
// A 64x13 frame in square order for a FEN, as an imperfect model would read it
const frame = (fen, noise, hand) => {
  const board = Position.fromFen(fen).board;
  const rows = [];
  for (let sq = 0; sq < 64; sq++) {
    const truth = labelOf(board.get(sq));
    const covered = hand !== null && Math.abs((sq % 8) - hand[0]) <= 1 && Math.abs(Math.floor(sq / 8) - hand[1]) <= 1;
    const row = Array.from({ length: 13 }, () => rand() * noise);
    // Under a hand the model is unsure, and leans to empty or a random piece
    if (covered) {
      row[12] += 0.5 * rand();
      row[Math.floor(rand() * 12)] += 0.6 * rand();
      row[truth] += 0.3 * rand();
    } else {
      row[truth] += 1;
      if (rand() < 0.02) row[Math.floor(rand() * 13)] += 0.8; // occasional misread
    }
    const total = row.reduce((a, b) => a + b, 0);
    rows.push(row.map((v) => Number(Math.fround(v / total).toPrecision(9))));
  }
  return rows;
};
const games = [
  "e4 e5 Nf3 Nc6 Bb5 a6 Ba4 Nf6 O-O Be7 Re1 b5 Bb3 d6 c3 O-O h3 Nb8 d4 Nbd7",
  "e4 d5 exd5 Qxd5 Nc3 Qa5 d4 Nf6 Nf3 Bf5 Bc4 e6 Bd2 c6 Qe2 Bb4 O-O-O Nbd7",
  // Quick exchanges in a row
  "d4 d5 c4 dxc4 e4 e5 dxe5 Qxd1+ Kxd1 Nc6 Bxc4 Nxe5 Bb5+ c6 Be2 Bc5 f4 Ng4 Bxg4 Bxg4+",
  "e4 e5 f4 exf4 Nf3 g5 h4 g4 Ne5 Nf6 Bc4 d5 exd5 Bd6 d4 Nh5 Bb5+ c6 dxc6 bxc6",
];
const fps = 4;
const replays = [];
for (const [g, sans] of games.entries()) {
  const board = new GameBoard("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1");
  const fenSeq = [board.fen];
  for (const san of sans.split(" ")) {
    if (board.playSan(san) === null) throw new Error(`bad ${san}`);
    fenSeq.push(board.fen);
  }
  const frames = [];
  const quick = g === 2;
  for (let m = 0; m < fenSeq.length; m++) {
    // Hand over the board for a few frames while moving, then the position held
    const hold = quick ? 2 + Math.floor(rand() * 3) : 6 + Math.floor(rand() * 8);
    if (m > 0) {
      const hands = quick ? 1 : 2 + Math.floor(rand() * 3);
      const hand = [Math.floor(rand() * 8), Math.floor(rand() * 8)];
      for (let k = 0; k < hands; k++) frames.push(frame(fenSeq[m - (rand() < 0.5 ? 1 : 0)], 0.15, hand));
    }
    for (let k = 0; k < hold; k++) frames.push(frame(fenSeq[m], 0.1, null));
  }
  // A frame read turned round, as the model sometimes does
  frames.splice(10, 0, frame(fenSeq[2], 0.1, null).slice().reverse());
  const tracker = new BeamTracker();
  let game = { start: fenSeq[0], moves: "", fromOpponent: false };
  const shownEach = [];
  frames.forEach((update, i) => {
    const shown = tracker.update(update, 1000 * i / fps + (i % 3) * 7, game);
    if (shown !== null) {
      game = { ...game, moves: shown.board.moves };
      shownEach.push([i, shown.board.moves, shown.times]);
    }
  });
  replays.push({ frames, fps, shown: shownEach, final: game.moves });
}
out("replays.json.gz", replays);

// 3. Single Bayesian tracker steps (frameLogLikelihood and moves), on the first replay
{
  const { frames } = replays[0];
  const t = new BayesianTracker();
  const pos = Position.fromFen("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1");
  const pairs = getMovesPairs(pos);
  const steps = frames.slice(0, 40).map((u, i) => {
    const m = t.update(u, 250 * i, { movesPairs: pairs, position: pos });
    return [t.frameLogLikelihood, m];
  });
  out("bayesian.json", steps);
}

// 4. Board fits from random square positions
const fits = [];
for (let n = 0; n < 30; n++) {
  // A board seen in perspective, with noise and some squares off
  const cx = 0.3 + 0.4 * rand(), cy = 0.3 + 0.4 * rand(), s = 0.05 + 0.04 * rand(), skew = 0.3 * rand();
  const positions = new Float32Array(64 * 3);
  for (let i = 0; i < 64; i++) {
    const f = (i % 8) - 3.5, r = Math.floor(i / 8) - 3.5;
    const persp = 1 + skew * r / 8;
    positions[3 * i] = cx + s * f * persp + 0.003 * (rand() - 0.5);
    positions[3 * i + 1] = cy + s * r * 0.7 + 0.003 * (rand() - 0.5);
    positions[3 * i + 2] = (n % 7 === 0) ? 0.3 * rand() : 0.002 + 0.004 * rand();
    if (rand() < 0.1) positions[3 * i] += 0.2 * (rand() - 0.5);
  }
  const rect = (n % 2) ? { x: 0, y: 0, width: 1280, height: 720 } : { x: 100.5, y: 50.25, width: 600, height: 480 };
  fits.push({ positions: [...positions], rect, fit: fitBoard(positions, rect) });
}
out("fits.json", fits);

// 5. AutoCrop over a sequence of fits
{
  const crop = new AutoCrop();
  const seq = fits.map((f, i) => {
    const proposed = crop.propose(f.fit, 1280, 720);
    const used = crop.update(f.fit, 1280, 720, i * 400);
    return { proposed, used, roi: crop.roi };
  });
  out("autocrop.json", seq);
}

// 6. PGN
out("pgn.json", [
  { moves: "1. e4 e5 2. Nf3 Nc6 3. Bb5 a6", start: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
    times: [1000, 4000, 9000, 15500, 20000, 81000] },
  { moves: "1. f3 e5 2. g4 Qh4#", start: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", times: [] },
].map((g) => ({ ...g, pgn: makePgn(g, { White: "A", Black: "B" }) })));
console.log("golden data written");

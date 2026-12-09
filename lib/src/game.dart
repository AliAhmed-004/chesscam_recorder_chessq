import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';

import 'chess/game_board.dart';
import 'constants.dart';
import 'types.dart';

/// A game with no moves.
Game newGame([String start = startFen]) => Game(fen: start, moves: '', start: start);

/// The times of the moves [moves] shares with [game], from the start.
List<double> keptTimes(Game game, String moves) {
  final before = makeBoard(moves: game.moves, start: game.start).history;
  final after = makeBoard(moves: moves, start: game.start).history;
  var kept = 0;
  while (kept < math.min(before.length, game.times.length) &&
      kept < after.length &&
      before[kept].san == after[kept].san) {
    kept += 1;
  }
  return game.times.sublist(0, kept);
}

/// Moves kept from before keep their times; new moves are timed at [elapsed] less how long ago each was seen.
List<double> updateTimes(Game game, String moves, double? elapsed, [List<double?> ago = const []]) {
  if (elapsed == null) return [];
  final times = keptTimes(game, moves);
  final after = makeBoard(moves: moves, start: game.start).history;
  for (var i = times.length; i < after.length; i++) {
    final a = i < ago.length ? (ago[i] ?? 0) : 0;
    times.add(math.max(elapsed - a, i > 0 ? times[i - 1] : 0));
  }
  return times;
}

String _makeOutcome(Outcome? outcome) {
  if (outcome == null) return '*';
  if (outcome.winner == null) return '1/2-1/2';
  return outcome.winner == Side.white ? '1-0' : '0-1';
}

/// Seconds as H:MM:SS.
String makeClock(double seconds) {
  final whole = math.max(0, seconds.round());
  String pad(int n) => n.toString().padLeft(2, '0');
  return '${whole ~/ 3600}:${pad((whole ~/ 60) % 60)}:${pad(whole % 60)}';
}

/// Full PGN for export, with the seven standard tags plus any extra headers, and [%emt] move times.
String makePgn(Game game, [Map<String, String> headers = const {}]) {
  final board = makeBoard(moves: game.moves, start: game.start);
  final times = game.times;
  final tags = <String, String>{
    'Event': '?',
    'Site': '?',
    'Date': '????.??.??',
    'Round': '?',
    'White': '?',
    'Black': '?',
    'Result': _makeOutcome(board.position.outcome),
  };
  if (game.start != startFen) {
    tags['SetUp'] = '1';
    tags['FEN'] = game.start;
  }
  tags.addAll(headers);
  final start = Chess.fromSetup(Setup.parseFen(game.start));
  final lines = tags.entries
      .map((e) => '[${e.key} "${e.value.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"]')
      .join('\n');
  final tokens = <String>[];
  var white = start.turn == Side.white;
  var number = start.fullmoves;
  for (var i = 0; i < board.history.length; i++) {
    if (white) {
      tokens.add('$number.');
    } else if (i == 0) {
      tokens.add('$number...');
    }
    tokens.add(board.history[i].san);
    if (i < times.length) {
      tokens.add('{ [%emt ${makeClock((times[i] - (i > 0 ? times[i - 1] : 0)) / 1000)}] }');
    }
    if (!white) number += 1;
    white = !white;
  }
  tokens.add(tags['Result'] ?? '*');
  return '$lines\n\n${tokens.join(' ')}\n';
}

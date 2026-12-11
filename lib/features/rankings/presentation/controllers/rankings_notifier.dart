import 'dart:math';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/storage/hive_registrar.dart';
import '../../../tracker/presentation/controllers/library_notifier.dart';
import '../../data/rankings_repository.dart';
import '../../domain/models/canonical_game.dart';
import '../../domain/models/game_ranking_data.dart';
import '../../domain/models/ranking_comparison.dart';
import 'rankings_state.dart';

final rankingsRepositoryProvider = Provider<RankingsRepository>((ref) {
  return RankingsRepository(HiveRegistrar.rankingsBox);
});

final rankingsNotifierProvider = StateNotifierProvider<RankingsNotifier, RankingsState>((ref) {
  final repository = ref.watch(rankingsRepositoryProvider);
  final libraryNotifier = ref.watch(libraryNotifierProvider.notifier);
  final libraryGames = ref.watch(libraryNotifierProvider).allGames;
  return RankingsNotifier(repository, libraryGames, libraryNotifier);
});

class RankingsNotifier extends StateNotifier<RankingsState> {
  static const double _eloScale = 400.0 / ln10;
  static const double _priorLambda = 0.25;
  static const int _maxBtIterations = 500;
  static const double _btTolerance = 1e-6;

  final RankingsRepository _repository;
  final Random _rng = Random();
  final Set<String> _skippedPairKeys = {};

  RankingsNotifier(
    this._repository,
    List<dynamic> initialLibraryGames,
    dynamic libraryNotifier,
  ) : super(const RankingsState()) {
    _syncWithLibrary(initialLibraryGames.cast());
  }

  static String _pairKey(String keyA, String keyB) {
    return keyA.compareTo(keyB) < 0 ? '$keyA|$keyB' : '$keyB|$keyA';
  }

  static double _seedElo(CanonicalGame game) {
    return game.personalRating > 0
        ? (800.0 + (game.personalRating * 80.0))
        : 1200.0;
  }

  void updateLibraryGames(List<dynamic> rawGames) {
    _syncWithLibrary(rawGames.cast());
  }

  void _syncWithLibrary(List<dynamic> rawGames) {
    final entries = rawGames.whereType().toList();
    final canonical = CanonicalGame.fromGameEntries(entries.cast());
    final storedRatings = _repository.getAllRankings();
    final history = _repository.getHistory();

    final ratingMap = <String, GameRankingData>{};
    for (final game in canonical) {
      final existing = storedRatings[game.canonicalKey];
      if (existing != null && existing.comparisonCount > 0) {
        ratingMap[game.canonicalKey] = existing;
      } else {
        ratingMap[game.canonicalKey] =
            (existing ?? GameRankingData(canonicalKey: game.canonicalKey)).copyWith(
          eloRating: _seedElo(game),
        );
      }
    }

    final newUnranked = canonical.where((g) {
      final data = ratingMap[g.canonicalKey];
      return data == null || data.comparisonCount < 3;
    }).toList();

    state = state.copyWith(
      canonicalGames: canonical,
      rankingDataMap: ratingMap,
      newUnrankedGames: newUnranked,
      comparisonHistory: history,
    );
  }

  /// Synchronous (Jacobi) Regularized Bradley-Terry solver.
  /// Recomputes all ratings globally from [history] so rankings are 100% order-independent.
  Map<String, GameRankingData> _recomputeRatings(
    Map<String, GameRankingData> currentMap,
    List<ComparisonRecord> history,
  ) {
    final seedEloByKey = <String, double>{};
    for (final game in state.canonicalGames) {
      seedEloByKey[game.canonicalKey] = _seedElo(game);
    }
    for (final key in currentMap.keys) {
      seedEloByKey.putIfAbsent(key, () => 1200.0);
    }

    // Tally wins and pairwise match counts from comparisonHistory
    final totalWins = <String, double>{};
    final historyMatchCount = <String, int>{};
    final pairMatches = <String, Map<String, double>>{};

    for (final rec in history) {
      final a = rec.canonicalKeyA;
      final b = rec.canonicalKeyB;
      seedEloByKey.putIfAbsent(a, () => 1200.0);
      seedEloByKey.putIfAbsent(b, () => 1200.0);

      double wA;
      double wB;
      switch (rec.result) {
        case RankingChoice.aWins:
          wA = 1.0;
          wB = 0.0;
          break;
        case RankingChoice.bWins:
          wA = 0.0;
          wB = 1.0;
          break;
        case RankingChoice.draw:
          wA = 0.5;
          wB = 0.5;
          break;
      }

      totalWins[a] = (totalWins[a] ?? 0.0) + wA;
      totalWins[b] = (totalWins[b] ?? 0.0) + wB;
      historyMatchCount[a] = (historyMatchCount[a] ?? 0) + 1;
      historyMatchCount[b] = (historyMatchCount[b] ?? 0) + 1;

      pairMatches.putIfAbsent(a, () => {})[b] =
          (pairMatches[a]![b] ?? 0.0) + 1.0;
      pairMatches.putIfAbsent(b, () => {})[a] =
          (pairMatches[b]![a] ?? 0.0) + 1.0;
    }

    final allKeys = seedEloByKey.keys.toList();
    final gamma0 = <String, double>{};
    var gamma = <String, double>{};
    final priorWeight = <String, double>{};

    for (final key in allKeys) {
      final existing = currentMap[key];
      final hCount = historyMatchCount[key] ?? 0;
      // Preserve pre-existing ratings for legacy/seeded games with no history records
      final anchorElo = (hCount == 0 && existing != null && existing.comparisonCount > 0)
          ? existing.eloRating
          : seedEloByKey[key]!;
      final g0 = exp((anchorElo - 1200.0) / _eloScale);
      gamma0[key] = g0;
      gamma[key] = g0;
      priorWeight[key] = (hCount == 0 && existing != null && existing.comparisonCount > 0)
          ? max(_priorLambda, existing.comparisonCount * 0.5)
          : _priorLambda;
    }

    // Synchronous Jacobi MM iterations
    for (int iter = 0; iter < _maxBtIterations; iter++) {
      final nextGamma = <String, double>{};
      double maxDelta = 0.0;

      for (final key in allKeys) {
        final existing = currentMap[key];
        final totalMatches = (historyMatchCount[key] ?? 0) +
            ((historyMatchCount[key] ?? 0) == 0 ? (existing?.comparisonCount ?? 0) : 0);

        if (totalMatches == 0) {
          nextGamma[key] = gamma[key]!;
          continue;
        }

        final gI = gamma[key]!;
        final g0 = gamma0[key]!;
        final lambda = priorWeight[key]!;
        final num = (totalWins[key] ?? 0.0) + lambda;

        double den = (2.0 * lambda) / (gI + g0);
        final opps = pairMatches[key];
        if (opps != null) {
          for (final entry in opps.entries) {
            final gJ = gamma[entry.key]!;
            den += entry.value / (gI + gJ);
          }
        }

        final updatedG = max(1e-12, num / den);
        nextGamma[key] = updatedG;
        final delta = (log(updatedG) - log(gI)).abs();
        if (delta > maxDelta) {
          maxDelta = delta;
        }
      }

      gamma = nextGamma;
      if (maxDelta < _btTolerance) {
        break;
      }
    }

    final result = <String, GameRankingData>{};
    for (final key in allKeys) {
      final existing = currentMap[key] ?? GameRankingData(canonicalKey: key);
      final hCount = historyMatchCount[key] ?? 0;
      final newElo = (hCount == 0 && existing.comparisonCount == 0)
          ? seedEloByKey[key]!
          : (1200.0 + _eloScale * log(gamma[key]!));
      result[key] = existing.copyWith(eloRating: newElo);
    }
    return result;
  }

  /// Calculates Swiss-round comparison target for N games.
  int calculateTargetComparisons(int n) {
    if (n <= 1) return 0;
    if (n == 2) return 1;
    if (n == 3) return 3;
    final rounds = (log(n) / ln2).ceil() + 1;
    final maxPairs = (n * (n - 1)) ~/ 2;
    return min(maxPairs, max(n - 1, (n ~/ 2) * rounds));
  }

  /// Start a full ranking session across all eligible canonical games
  void startInitialRanking() {
    if (state.canonicalGames.length < 2) return;

    _skippedPairKeys.clear();
    final target = calculateTargetComparisons(state.canonicalGames.length);
    final firstPair = _findNextPair(onlyNewGames: false);
    if (firstPair == null) return;

    state = state.copyWith(
      currentComparison: () => firstPair,
      currentComparisonIndex: 1,
      totalComparisonsInSession: target,
      isComparisonActive: true,
      isRankingOnlyNewGames: false,
    );
  }

  /// Start ranking only newly added/uncalibrated games against the existing list
  void startRankNewGames() {
    if (state.canonicalGames.length < 2) return;
    if (state.newUnrankedGames.isEmpty) return;

    _skippedPairKeys.clear();
    final targetKeys = state.newUnrankedGames.map((g) => g.canonicalKey).toList();
    final n = state.canonicalGames.length;
    final log2N = log(max(2, n)) / ln2;
    final perGameComparisons = min(n - 1, max(4, log2N.ceil() + 1));
    final totalPlanned = perGameComparisons * state.newUnrankedGames.length;

    state = state.copyWith(
      activeNewGameKeys: targetKeys,
      isRankingOnlyNewGames: true,
    );

    final firstPair = _findNextPair(onlyNewGames: true);
    if (firstPair == null) return;

    state = state.copyWith(
      currentComparison: () => firstPair,
      currentComparisonIndex: 1,
      totalComparisonsInSession: totalPlanned,
      isComparisonActive: true,
      isRankingOnlyNewGames: true,
      activeNewGameKeys: targetKeys,
    );
  }

  /// Reset all rankings and start a brand new ranking session from scratch
  Future<void> startRerankAll() async {
    await _repository.clearAll();
    _skippedPairKeys.clear();

    final resetMap = <String, GameRankingData>{};
    for (final game in state.canonicalGames) {
      resetMap[game.canonicalKey] = GameRankingData(
        canonicalKey: game.canonicalKey,
        eloRating: _seedElo(game),
      );
    }

    state = state.copyWith(
      rankingDataMap: resetMap,
      comparisonHistory: [],
      newUnrankedGames: List.from(state.canonicalGames),
    );

    startInitialRanking();
  }

  /// Record user choice (A wins, B wins, or Draw) and recompute Bradley-Terry ratings
  Future<void> recordChoice(RankingChoice result) async {
    final comparison = state.currentComparison;
    if (comparison == null) return;

    final keyA = comparison.gameA.canonicalKey;
    final keyB = comparison.gameB.canonicalKey;

    final dataA = state.rankingDataMap[keyA] ?? GameRankingData(canonicalKey: keyA);
    final dataB = state.rankingDataMap[keyB] ?? GameRankingData(canonicalKey: keyB);

    final oldEloA = dataA.eloRating;
    final oldEloB = dataB.eloRating;

    int aWins = dataA.wins;
    int aLosses = dataA.losses;
    int aDraws = dataA.draws;
    int bWins = dataB.wins;
    int bLosses = dataB.losses;
    int bDraws = dataB.draws;

    switch (result) {
      case RankingChoice.aWins:
        aWins++;
        bLosses++;
        break;
      case RankingChoice.bWins:
        bWins++;
        aLosses++;
        break;
      case RankingChoice.draw:
        aDraws++;
        bDraws++;
        break;
    }

    final now = DateTime.now();
    final workingMap = Map<String, GameRankingData>.from(state.rankingDataMap);
    workingMap[keyA] = dataA.copyWith(
      wins: aWins,
      losses: aLosses,
      draws: aDraws,
      comparisonCount: dataA.comparisonCount + 1,
      lastRankedAt: now,
    );
    workingMap[keyB] = dataB.copyWith(
      wins: bWins,
      losses: bLosses,
      draws: bDraws,
      comparisonCount: dataB.comparisonCount + 1,
      lastRankedAt: now,
    );

    final preliminaryRecord = ComparisonRecord(
      canonicalKeyA: keyA,
      canonicalKeyB: keyB,
      result: result,
      deltaA: 0.0,
      deltaB: 0.0,
      timestamp: now,
    );
    final prelimHistory = [preliminaryRecord, ...state.comparisonHistory];
    final updatedMap = _recomputeRatings(workingMap, prelimHistory);

    final newEloA = updatedMap[keyA]?.eloRating ?? oldEloA;
    final newEloB = updatedMap[keyB]?.eloRating ?? oldEloB;

    final record = ComparisonRecord(
      canonicalKeyA: keyA,
      canonicalKeyB: keyB,
      result: result,
      deltaA: newEloA - oldEloA,
      deltaB: newEloB - oldEloB,
      timestamp: now,
    );
    final updatedHistory = [record, ...state.comparisonHistory];

    for (final entry in updatedMap.entries) {
      final prev = state.rankingDataMap[entry.key];
      if (entry.key == keyA ||
          entry.key == keyB ||
          prev == null ||
          (prev.eloRating - entry.value.eloRating).abs() > 1e-9) {
        await _repository.saveRanking(entry.value);
      }
    }
    await _repository.saveHistory(updatedHistory);

    final nextIndex = state.currentComparisonIndex + 1;
    final isDone = nextIndex > state.totalComparisonsInSession;

    final nextPair = isDone
        ? null
        : _findNextPair(
            onlyNewGames: state.isRankingOnlyNewGames,
            excludeA: keyA,
            excludeB: keyB,
            history: updatedHistory,
            rankingMap: updatedMap,
          );

    if (nextPair == null) {
      _skippedPairKeys.clear();
      // Finish early if total comparisons reached or no more valid uncompared pairs exist
      state = state.copyWith(
        rankingDataMap: updatedMap,
        comparisonHistory: updatedHistory,
        currentComparison: () => null,
        isComparisonActive: false,
        isRankingOnlyNewGames: false,
        activeNewGameKeys: const [],
        newUnrankedGames: state.canonicalGames.where((g) {
          final d = updatedMap[g.canonicalKey];
          return d == null || d.comparisonCount < 3;
        }).toList(),
      );
    } else {
      state = state.copyWith(
        rankingDataMap: updatedMap,
        comparisonHistory: updatedHistory,
        currentComparison: () => nextPair,
        currentComparisonIndex: nextIndex,
        newUnrankedGames: state.canonicalGames.where((g) {
          final d = updatedMap[g.canonicalKey];
          return d == null || d.comparisonCount < 3;
        }).toList(),
      );
    }
  }

  /// Undo the most recent comparison result and recompute exact Bradley-Terry ratings
  Future<void> undoLastChoice() async {
    if (state.comparisonHistory.isEmpty) return;

    final lastRecord = state.comparisonHistory.first;
    final updatedHistory = state.comparisonHistory.sublist(1);
    await _repository.saveHistory(updatedHistory);

    final keyA = lastRecord.canonicalKeyA;
    final keyB = lastRecord.canonicalKeyB;

    final dataA = state.rankingDataMap[keyA];
    final dataB = state.rankingDataMap[keyB];

    if (dataA != null && dataB != null) {
      int aWins = dataA.wins;
      int aLosses = dataA.losses;
      int aDraws = dataA.draws;
      int bWins = dataB.wins;
      int bLosses = dataB.losses;
      int bDraws = dataB.draws;

      switch (lastRecord.result) {
        case RankingChoice.aWins:
          aWins = max(0, aWins - 1);
          bLosses = max(0, bLosses - 1);
          break;
        case RankingChoice.bWins:
          bWins = max(0, bWins - 1);
          aLosses = max(0, aLosses - 1);
          break;
        case RankingChoice.draw:
          aDraws = max(0, aDraws - 1);
          bDraws = max(0, bDraws - 1);
          break;
      }

      final workingMap = Map<String, GameRankingData>.from(state.rankingDataMap);
      workingMap[keyA] = dataA.copyWith(
        wins: aWins,
        losses: aLosses,
        draws: aDraws,
        comparisonCount: max(0, dataA.comparisonCount - 1),
      );
      workingMap[keyB] = dataB.copyWith(
        wins: bWins,
        losses: bLosses,
        draws: bDraws,
        comparisonCount: max(0, dataB.comparisonCount - 1),
      );

      final updatedMap = _recomputeRatings(workingMap, updatedHistory);

      for (final entry in updatedMap.entries) {
        final prev = state.rankingDataMap[entry.key];
        if (entry.key == keyA ||
            entry.key == keyB ||
            prev == null ||
            (prev.eloRating - entry.value.eloRating).abs() > 1e-9) {
          await _repository.saveRanking(entry.value);
        }
      }

      // Re-load game instances for active comparison
      final gameA = state.canonicalGames.firstWhere((g) => g.canonicalKey == keyA, orElse: () => state.canonicalGames.first);
      final gameB = state.canonicalGames.firstWhere((g) => g.canonicalKey == keyB, orElse: () => state.canonicalGames.last);

      state = state.copyWith(
        rankingDataMap: updatedMap,
        comparisonHistory: updatedHistory,
        currentComparison: () => RankingComparison(gameA: gameA, gameB: gameB),
        currentComparisonIndex: max(1, state.currentComparisonIndex - 1),
        isComparisonActive: true,
        newUnrankedGames: state.canonicalGames.where((g) {
          final d = updatedMap[g.canonicalKey];
          return d == null || d.comparisonCount < 3;
        }).toList(),
      );
    }
  }

  /// Skip the current pair permanently for this session, advance progress, and pick the next match
  void skipComparison() {
    final current = state.currentComparison;
    if (current != null) {
      _skippedPairKeys.add(
        _pairKey(current.gameA.canonicalKey, current.gameB.canonicalKey),
      );
    }

    final nextIndex = state.currentComparisonIndex + 1;
    if (nextIndex > state.totalComparisonsInSession) {
      finishSessionEarly();
      return;
    }

    final nextPair = _findNextPair(
      onlyNewGames: state.isRankingOnlyNewGames,
      avoidSameAsCurrent: true,
    );
    if (nextPair != null) {
      state = state.copyWith(
        currentComparison: () => nextPair,
        currentComparisonIndex: nextIndex,
      );
    } else {
      finishSessionEarly();
    }
  }

  /// Conclude active session early and return to rankings view
  void finishSessionEarly() {
    _skippedPairKeys.clear();
    state = state.copyWith(
      isComparisonActive: false,
      isRankingOnlyNewGames: false,
      activeNewGameKeys: const [],
      currentComparison: () => null,
    );
  }

  static double _bracketAdjustment(
    double gameRating,
    double oppRating,
    int gameCount,
    RankingChoice? lastOutcome, // aWins means this game won; bWins means this game lost; draw means draw
  ) {
    if (gameCount >= 4 || lastOutcome == null || lastOutcome == RankingChoice.draw) {
      return 0.0;
    }
    if (lastOutcome == RankingChoice.bWins) {
      if (oppRating <= gameRating) return -200.0;
      if (oppRating > gameRating + 100.0) return 150.0;
      return 0.0;
    } else {
      if (oppRating >= gameRating) return -200.0;
      if (oppRating < gameRating - 100.0) return 150.0;
      return 0.0;
    }
  }

  /// Matchmaking algorithm: bracketed Swiss + adjacent-uncertainty refinement.
  /// Never repeats compared pairs or pairs skipped in the current session.
  RankingComparison? _findNextPair({
    required bool onlyNewGames,
    String? excludeA,
    String? excludeB,
    bool avoidSameAsCurrent = false,
    List<ComparisonRecord>? history,
    Map<String, GameRankingData>? rankingMap,
  }) {
    final games = state.canonicalGames;
    final n = games.length;
    if (n < 2) return null;

    final compHistory = history ?? state.comparisonHistory;
    final dataMap = rankingMap ?? state.rankingDataMap;
    final currentA = state.currentComparison?.gameA.canonicalKey;
    final currentB = state.currentComparison?.gameB.canonicalKey;

    // 1. O(1) lookup set for already compared and session-skipped pairs
    final blockedPairs = Set<String>.from(_skippedPairKeys);
    final lastOutcomeByKey = <String, RankingChoice>{};

    // compHistory is newest-first: first occurrence per game is its most recent match
    for (final rec in compHistory) {
      blockedPairs.add(_pairKey(rec.canonicalKeyA, rec.canonicalKeyB));

      if (!lastOutcomeByKey.containsKey(rec.canonicalKeyA)) {
        lastOutcomeByKey[rec.canonicalKeyA] = rec.result;
      }
      if (!lastOutcomeByKey.containsKey(rec.canonicalKeyB)) {
        switch (rec.result) {
          case RankingChoice.aWins:
            lastOutcomeByKey[rec.canonicalKeyB] = RankingChoice.bWins;
            break;
          case RankingChoice.bWins:
            lastOutcomeByKey[rec.canonicalKeyB] = RankingChoice.aWins;
            break;
          case RankingChoice.draw:
            lastOutcomeByKey[rec.canonicalKeyB] = RankingChoice.draw;
            break;
        }
      }
    }

    // 2. Rank order map by current Elo descending
    final sortedByElo = List<CanonicalGame>.from(games)
      ..sort((a, b) {
        final eA = dataMap[a.canonicalKey]?.eloRating ?? 1200.0;
        final eB = dataMap[b.canonicalKey]?.eloRating ?? 1200.0;
        return eB.compareTo(eA);
      });
    final rankByKey = <String, int>{};
    for (int i = 0; i < sortedByElo.length; i++) {
      rankByKey[sortedByElo[i].canonicalKey] = i;
    }

    // 3. Build candidate index pairs (with Large-N guard for N > 250)
    final candidatePairs = <(int, int)>[];
    if (n <= 250) {
      for (int i = 0; i < n; i++) {
        for (int j = i + 1; j < n; j++) {
          candidatePairs.add((i, j));
        }
      }
    } else {
      final indexByKey = <String, int>{};
      for (int i = 0; i < n; i++) {
        indexByKey[games[i].canonicalKey] = i;
      }

      final primaryIndices = <int>{};
      if (onlyNewGames) {
        for (int i = 0; i < n; i++) {
          final k = games[i].canonicalKey;
          final c = dataMap[k]?.comparisonCount ?? 0;
          if (state.activeNewGameKeys.contains(k) || c < 3) {
            primaryIndices.add(i);
          }
        }
      } else {
        final byCount = List<int>.generate(n, (i) => i)
          ..sort((a, b) {
            final cA = dataMap[games[a].canonicalKey]?.comparisonCount ?? 0;
            final cB = dataMap[games[b].canonicalKey]?.comparisonCount ?? 0;
            return cA.compareTo(cB);
          });
        primaryIndices.addAll(byCount.take(60));
      }

      // Pre-collect calibrated anchors for onlyNewGames large-N guard
      final anchorIndices = <int>[];
      if (onlyNewGames) {
        final calibratedSorted = <int>[];
        for (final g in sortedByElo) {
          final c = dataMap[g.canonicalKey]?.comparisonCount ?? 0;
          if (!state.activeNewGameKeys.contains(g.canonicalKey) && c >= 3) {
            calibratedSorted.add(indexByKey[g.canonicalKey]!);
          }
        }
        if (calibratedSorted.isNotEmpty) {
          final step = max(1, calibratedSorted.length ~/ 20);
          for (int k = 0; k < calibratedSorted.length && anchorIndices.length < 20; k += step) {
            anchorIndices.add(calibratedSorted[k]);
          }
        }
      }

      final seenPairs = <String>{};
      for (final pIdx in primaryIndices) {
        final pKey = games[pIdx].canonicalKey;
        final r = rankByKey[pKey]!;
        final oppIndices = <int>{};

        // 20 nearest-ranked neighbors
        final startR = max(0, r - 10);
        final endR = min(n - 1, r + 10);
        for (int rr = startR; rr <= endR; rr++) {
          oppIndices.add(indexByKey[sortedByElo[rr].canonicalKey]!);
        }

        // 10 evenly spaced across the rating spectrum
        final spectrumStep = max(1, n ~/ 10);
        for (int rr = 0; rr < n; rr += spectrumStep) {
          oppIndices.add(indexByKey[sortedByElo[rr].canonicalKey]!);
        }

        // Explicit calibrated anchors in onlyNewGames mode
        oppIndices.addAll(anchorIndices);

        for (final oIdx in oppIndices) {
          if (oIdx == pIdx) continue;
          final a = min(pIdx, oIdx);
          final b = max(pIdx, oIdx);
          final pairId = '$a|$b';
          if (seenPairs.add(pairId)) {
            candidatePairs.add((a, b));
          }
        }
      }
    }

    final candidates = <_PairCandidate>[];

    for (final (i, j) in candidatePairs) {
      final gA = games[i];
      final gB = games[j];
      final keyA = gA.canonicalKey;
      final keyB = gB.canonicalKey;

      // 1. Disqualify already compared or session-skipped pairs
      if (blockedPairs.contains(_pairKey(keyA, keyB))) continue;

      // 2. Skip if it is the current comparison and avoidSameAsCurrent is requested
      if (avoidSameAsCurrent &&
          ((keyA == currentA && keyB == currentB) ||
              (keyA == currentB && keyB == currentA))) {
        continue;
      }

      // 3. Skip if matches excludeA / excludeB
      if ((keyA == excludeA && keyB == excludeB) ||
          (keyA == excludeB && keyB == excludeA)) {
        continue;
      }

      final dataA = dataMap[keyA] ?? GameRankingData(canonicalKey: keyA);
      final dataB = dataMap[keyB] ?? GameRankingData(canonicalKey: keyB);
      final countA = dataA.comparisonCount;
      final countB = dataB.comparisonCount;

      final isAActive = state.activeNewGameKeys.contains(keyA) || countA < 3;
      final isBActive = state.activeNewGameKeys.contains(keyB) || countB < 3;

      // 4. If ranking only new games, at least one game MUST be active/uncalibrated
      if (onlyNewGames && !isAActive && !isBActive) continue;

      final anchorEligible = onlyNewGames &&
          ((isAActive && !isBActive && countB >= 3) ||
              (isBActive && !isAActive && countA >= 3));
      final anchorBonus = anchorEligible ? 450.0 : 0.0;

      final minCount = min(countA, countB);
      final countDiff = anchorEligible ? 0 : (countA - countB).abs();
      final coverageCost = (minCount * 120.0) + (countDiff * 40.0);

      final rA = dataA.eloRating;
      final rB = dataB.eloRating;
      final ratingDist = (rA - rB).abs();

      final bracketAdj = _bracketAdjustment(rA, rB, countA, lastOutcomeByKey[keyA]) +
          _bracketAdjustment(rB, rA, countB, lastOutcomeByKey[keyB]);

      final rankDist = (countA >= 3 && countB >= 3)
          ? (rankByKey[keyA]! - rankByKey[keyB]!).abs()
          : 0;

      final jitter = _rng.nextDouble() * 10.0;

      final score = ratingDist +
          (rankDist * 25.0) +
          coverageCost +
          bracketAdj -
          anchorBonus +
          jitter;

      candidates.add(_PairCandidate(gameA: gA, gameB: gB, score: score));
    }

    if (candidates.isEmpty) {
      return null;
    }

    candidates.sort((a, b) => a.score.compareTo(b.score));
    final chosen = candidates.first;

    // Randomize left vs right orientation
    if (_rng.nextBool()) {
      return RankingComparison(gameA: chosen.gameA, gameB: chosen.gameB);
    } else {
      return RankingComparison(gameA: chosen.gameB, gameB: chosen.gameA);
    }
  }
}

class _PairCandidate {
  final CanonicalGame gameA;
  final CanonicalGame gameB;
  final double score;

  _PairCandidate({
    required this.gameA,
    required this.gameB,
    required this.score,
  });
}

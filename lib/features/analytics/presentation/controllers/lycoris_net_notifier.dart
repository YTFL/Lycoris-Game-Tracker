import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/services/exchange_rate_service.dart';
import '../../../rankings/domain/models/game_ranking_data.dart';
import '../../../rankings/presentation/controllers/rankings_notifier.dart';
import '../../../rankings/presentation/controllers/rankings_state.dart';
import '../../../search/data/igdb_service.dart';
import '../../../sync/presentation/controllers/settings_notifier.dart';
import '../../../tracker/domain/models/game_entry.dart';
import '../../../tracker/domain/models/game_status.dart';
import '../../../tracker/presentation/controllers/library_notifier.dart';
import '../../../tracker/presentation/controllers/library_state.dart';
import '../../data/lycoris_net_repository.dart';
import '../../domain/models/backlog_recommendation.dart';
import '../../domain/models/lycoris_net_features.dart';
import '../../domain/models/lycoris_net_model_state.dart';
import '../../domain/services/lycoris_net_engine.dart';
import '../../domain/services/lycoris_net_feature_extractor.dart';
import 'lycoris_net_providers.dart';

class LycorisNetViewState {
  final List<BacklogRecommendation> queue;
  final List<BacklogRecommendation> allScored;
  final LycorisNetModelState modelState;
  final Map<int, GameFeatureMetadata> metadataByIgdbId;
  final bool isBackfilling;
  final String? backfillStatus;

  const LycorisNetViewState({
    this.queue = const [],
    this.allScored = const [],
    this.modelState = LycorisNetModelState.empty,
    this.metadataByIgdbId = const {},
    this.isBackfilling = false,
    this.backfillStatus,
  });

  BacklogRecommendation? get primary => queue.isNotEmpty ? queue.first : null;
  BacklogRecommendation? get alternate => queue.length > 1 ? queue[1] : null;
  BacklogRecommendation? get wildcard => queue.length > 2 ? queue[2] : null;

  int get enrichedGamesCount => metadataByIgdbId.length;

  LycorisNetViewState copyWith({
    List<BacklogRecommendation>? queue,
    List<BacklogRecommendation>? allScored,
    LycorisNetModelState? modelState,
    Map<int, GameFeatureMetadata>? metadataByIgdbId,
    bool? isBackfilling,
    String? Function()? backfillStatus,
  }) {
    return LycorisNetViewState(
      queue: queue ?? this.queue,
      allScored: allScored ?? this.allScored,
      modelState: modelState ?? this.modelState,
      metadataByIgdbId: metadataByIgdbId ?? this.metadataByIgdbId,
      isBackfilling: isBackfilling ?? this.isBackfilling,
      backfillStatus:
          backfillStatus != null ? backfillStatus() : this.backfillStatus,
    );
  }
}

final lycorisNetProvider =
    StateNotifierProvider<LycorisNetNotifier, LycorisNetViewState>((ref) {
  final repo = ref.watch(lycorisNetRepositoryProvider);
  final igdbService = ref.watch(igdbServiceProvider);
  final initialGames = ref.read(libraryNotifierProvider).allGames;
  final initialRankings = ref.read(rankingsNotifierProvider).rankingDataMap;
  final primaryCurrency = ref.watch(
    settingsNotifierProvider.select((s) => s.primaryCurrency),
  );
  final exchangeRates = ref.watch(exchangeRatesNotifierProvider);

  final notifier = LycorisNetNotifier(
    repository: repo,
    igdbService: igdbService,
    initialGames: initialGames,
    initialRankings: initialRankings,
    primaryCurrency: primaryCurrency,
    exchangeRates: exchangeRates,
  );

  ref.listen<LibraryState>(libraryNotifierProvider, (prev, next) {
    notifier.onLibraryChanged(prev?.allGames ?? const [], next.allGames);
  });

  ref.listen<RankingsState>(rankingsNotifierProvider, (prev, next) {
    final prevHistoryLen = prev?.comparisonHistory.length ?? 0;
    final nextHistoryLen = next.comparisonHistory.length;
    if (prevHistoryLen != nextHistoryLen) {
      notifier.onRankingsChanged(next.rankingDataMap);
    }
  });

  return notifier;
});

class LycorisNetNotifier extends StateNotifier<LycorisNetViewState> {
  final LycorisNetRepository _repo;
  final IGDBService _igdbService;
  final String _primaryCurrency;
  final ExchangeRates? _exchangeRates;

  List<GameEntry> _games;
  Map<String, GameRankingData> _rankings;
  Map<int, GameFeatureMetadata> _metadata;
  Map<String, DimensionRatings> _dimRatings;
  bool _hasRunSessionBackfill = false;
  String? _lastTrainingSignature;

  LycorisNetNotifier({
    required LycorisNetRepository repository,
    required this._igdbService,
    required List<GameEntry> initialGames,
    required Map<String, GameRankingData> initialRankings,
    required this._primaryCurrency,
    required this._exchangeRates,
  })  : _repo = repository,
        _games = List<GameEntry>.from(initialGames),
        _rankings = Map<String, GameRankingData>.from(initialRankings),
        _metadata = repository.loadAllMetadata(),
        _dimRatings = repository.loadAllDimensionRatings(),
        super(
          LycorisNetViewState(
            modelState: repository.loadModelState(),
            metadataByIgdbId: repository.loadAllMetadata(),
          ),
        ) {
    _recompute(advanceEpoch: false, respectHeroPin: true);
    unawaited(_maybeAutoBackfill());
  }

  /// Builds a lightweight signature of training data to avoid pointless
  /// Epoch increments when only cover URLs or notes changed.
  String _trainingSignature(List<GameEntry> games) {
    final buf = StringBuffer();
    for (final g in games) {
      if (g.status == GameStatus.wishlist) continue;
      buf.write('${g.id}:${g.status.index}:${g.personalRating}:'
          '${g.totalMinutesPlayed ~/ 30}:${g.genres.length}:'
          '${g.customCategories.length};');
    }
    return buf.toString();
  }

  void onLibraryChanged(List<GameEntry> prevGames, List<GameEntry> nextGames) {
    final prevById = {for (final g in prevGames) g.id: g};
    var frozen =
        Map<String, FrozenPrediction>.from(state.modelState.frozenPredictions);
    bool frozenChanged = false;
    final now = DateTime.now().toUtc();

    for (final next in nextGames) {
      final prev = prevById[next.id];
      if (prev == null) continue;

      // 1. Freeze prediction snapshot when leaving backlog -> playing
      if (prev.status == GameStatus.backlog &&
          next.status == GameStatus.playing) {
        final match = _findScoredById(next.id);
        if (match != null && !frozen.containsKey(next.id)) {
          frozen[next.id] = FrozenPrediction(
            gameId: next.id,
            canonicalKey: LycorisNetFeatureExtractor.canonicalKeyFor(next),
            title: next.title,
            predictedRaw: match.predictedRating,
            predictedSnapped: match.snappedRating,
            uncertaintySigma: match.uncertaintySigma,
            estimatedHours: match.estimatedHours,
            epoch: state.modelState.epoch,
            frozenAt: now,
          );
          frozenChanged = true;
        }
      }

      // 2. Grade frozen prediction out-of-sample when completed/mastered/abandoned + rated
      final isTerminal = next.status == GameStatus.completed ||
          next.status == GameStatus.mastered ||
          next.status == GameStatus.abandoned;
      if (isTerminal && next.personalRating > 0 && frozen.containsKey(next.id)) {
        final snap = frozen[next.id]!;
        if (!snap.isGraded ||
            (snap.actualRating != next.personalRating)) {
          frozen[next.id] = snap.grade(
            actualRating: next.personalRating,
            actualHours: next.hoursPlayed,
            statusAtGrade: next.status.name,
            gradedAt: now,
          );
          frozenChanged = true;
        }
      }
    }

    if (frozenChanged) {
      state = state.copyWith(
        modelState: state.modelState.copyWith(frozenPredictions: frozen),
      );
      unawaited(_repo.saveModelState(state.modelState));
    }

    final prevSig = _lastTrainingSignature;
    _games = List<GameEntry>.from(nextGames);
    _dimRatings = _repo.loadAllDimensionRatings();
    final nextSig = _trainingSignature(_games);

    final trainingChanged = prevSig != null && prevSig != nextSig;
    _lastTrainingSignature = nextSig;

    _recompute(
      advanceEpoch: trainingChanged,
      respectHeroPin: true,
    );

    if (!_hasRunSessionBackfill) {
      unawaited(_maybeAutoBackfill());
    }
  }

  void onRankingsChanged(Map<String, GameRankingData> rankings) {
    _rankings = Map<String, GameRankingData>.from(rankings);
    _recompute(advanceEpoch: true, respectHeroPin: true);
  }

  /// Marks a pick as accepted ("Start Playing Next"), freezing its prediction.
  Future<void> acceptPick(BacklogRecommendation rec) async {
    final now = DateTime.now().toUtc();
    final frozen =
        Map<String, FrozenPrediction>.from(state.modelState.frozenPredictions);
    frozen[rec.game.id] = FrozenPrediction(
      gameId: rec.game.id,
      canonicalKey: LycorisNetFeatureExtractor.canonicalKeyFor(rec.game),
      title: rec.game.title,
      predictedRaw: rec.predictedRating,
      predictedSnapped: rec.snappedRating,
      uncertaintySigma: rec.uncertaintySigma,
      estimatedHours: rec.estimatedHours,
      epoch: state.modelState.epoch,
      frozenAt: now,
    );

    final event = RecommendationFeedbackEvent(
      gameId: rec.game.id,
      canonicalKey: LycorisNetFeatureExtractor.canonicalKeyFor(rec.game),
      type: RecommendationFeedbackType.accepted,
      tags: LycorisNetFeatureExtractor.filterTagsForGame(
        rec.game,
        _metadata[rec.game.igdbId],
      ),
      timestamp: now,
    );

    final nextState = state.modelState.copyWith(
      frozenPredictions: frozen,
      feedbackLog: _appendFeedback(state.modelState.feedbackLog, event),
    );
    state = state.copyWith(modelState: nextState);
    await _repo.saveModelState(nextState);
  }

  /// Snoozes a recommendation for 14 days without biasing learned taste weights.
  Future<void> snoozeGame(BacklogRecommendation rec, {int days = 14}) async {
    final now = DateTime.now().toUtc();
    final until = now.add(Duration(days: days));
    final snoozed =
        Map<String, DateTime>.from(state.modelState.snoozedUntilByGameId);
    snoozed[rec.game.id] = until;

    final event = RecommendationFeedbackEvent(
      gameId: rec.game.id,
      canonicalKey: LycorisNetFeatureExtractor.canonicalKeyFor(rec.game),
      type: RecommendationFeedbackType.snoozed,
      timestamp: now,
      snoozeUntil: until,
    );

    final clearPin = state.modelState.pinnedHeroGameId == rec.game.id;
    state = state.copyWith(
      modelState: state.modelState.copyWith(
        snoozedUntilByGameId: snoozed,
        pinnedHeroGameId: clearPin ? () => null : null,
        isHeroManuallyPinned: clearPin ? false : state.modelState.isHeroManuallyPinned,
        feedbackLog: _appendFeedback(state.modelState.feedbackLog, event),
      ),
    );
    _recompute(advanceEpoch: false, respectHeroPin: true);
  }

  /// Records soft negative feedback ("Less Like This") on a game's tags and re-scores.
  Future<void> lessLikeThis(BacklogRecommendation rec) async {
    final now = DateTime.now().toUtc();
    final until = now.add(const Duration(days: 30));
    final snoozed =
        Map<String, DateTime>.from(state.modelState.snoozedUntilByGameId);
    snoozed[rec.game.id] = until;

    final tags = LycorisNetFeatureExtractor.filterTagsForGame(
      rec.game,
      _metadata[rec.game.igdbId],
    );
    final event = RecommendationFeedbackEvent(
      gameId: rec.game.id,
      canonicalKey: LycorisNetFeatureExtractor.canonicalKeyFor(rec.game),
      type: RecommendationFeedbackType.lessLikeThis,
      tags: tags,
      timestamp: now,
      snoozeUntil: until,
    );

    final clearPin = state.modelState.pinnedHeroGameId == rec.game.id;
    state = state.copyWith(
      modelState: state.modelState.copyWith(
        snoozedUntilByGameId: snoozed,
        pinnedHeroGameId: clearPin ? () => null : null,
        isHeroManuallyPinned: clearPin ? false : state.modelState.isHeroManuallyPinned,
        feedbackLog: _appendFeedback(state.modelState.feedbackLog, event),
      ),
    );
    _recompute(advanceEpoch: true, respectHeroPin: false);
  }

  void toggleManualPin() {
    final nextPin = !state.modelState.isHeroManuallyPinned;
    final nextState = state.modelState.copyWith(isHeroManuallyPinned: nextPin);
    state = state.copyWith(modelState: nextState);
    unawaited(_repo.saveModelState(nextState));
  }

  void refreshPicks() {
    final nextState = state.modelState.copyWith(
      isHeroManuallyPinned: false,
      pinnedHeroGameId: () => null,
    );
    state = state.copyWith(modelState: nextState);
    _recompute(advanceEpoch: false, respectHeroPin: false);
  }

  Future<void> addAvoidTag(String rawTag) async {
    final normalized = LycorisNetFeatureExtractor.normalizeTag(rawTag);
    if (normalized.isEmpty) return;
    final tags = List<String>.from(state.modelState.avoidTags);
    if (!tags.contains(normalized)) {
      tags.add(normalized);
      state = state.copyWith(
        modelState: state.modelState.copyWith(avoidTags: tags),
      );
      _recompute(advanceEpoch: false, respectHeroPin: false);
    }
  }

  Future<void> removeAvoidTag(String rawTag) async {
    final normalized = LycorisNetFeatureExtractor.normalizeTag(rawTag);
    final tags = List<String>.from(state.modelState.avoidTags)
      ..removeWhere((t) => t == normalized);
    state = state.copyWith(
      modelState: state.modelState.copyWith(avoidTags: tags),
    );
    _recompute(advanceEpoch: false, respectHeroPin: false);
  }

  Future<void> resetModel() async {
    await _repo.resetModelState();
    state = state.copyWith(modelState: LycorisNetModelState.empty);
    _recompute(advanceEpoch: true, respectHeroPin: false);
  }

  /// Automatically backfills up to 50 missing IGDB IDs once per app session
  /// (cached 90 days in Cloudflare KV).
  Future<void> _maybeAutoBackfill() async {
    if (_hasRunSessionBackfill) return;
    final missing = _findMissingIgdbIds();
    if (missing.isEmpty) return;
    _hasRunSessionBackfill = true;
    await backfillMetadataBatch(maxIds: 50);
  }

  /// Manual or automatic batched IGDB extended metadata enrichment.
  Future<int> backfillMetadataBatch({int maxIds = 50}) async {
    if (state.isBackfilling) return 0;
    final missing = _findMissingIgdbIds().take(maxIds).toList();
    if (missing.isEmpty) {
      state = state.copyWith(
        backfillStatus: () => 'All IGDB titles are enriched',
      );
      return 0;
    }

    state = state.copyWith(
      isBackfilling: true,
      backfillStatus: () => 'Enriching ${missing.length} titles…',
    );
    try {
      final fetched = await _igdbService.fetchExtendedMetadataByIds(missing);
      if (fetched.isNotEmpty) {
        await _repo.saveMetadataBatch(fetched);
        await _repo.setLastBackfillAt(DateTime.now().toUtc());
        _metadata = _repo.loadAllMetadata();
        state = state.copyWith(
          metadataByIgdbId: _metadata,
          isBackfilling: false,
          backfillStatus: () => 'Enriched ${fetched.length} titles',
        );
        _recompute(advanceEpoch: true, respectHeroPin: true);
        return fetched.length;
      }
      state = state.copyWith(
        isBackfilling: false,
        backfillStatus: () => 'Offline — using cached metadata',
      );
      return 0;
    } catch (e) {
      debugPrint('[LycorisNetNotifier] Backfill error: $e');
      state = state.copyWith(
        isBackfilling: false,
        backfillStatus: () => 'Offline — using cached metadata',
      );
      return 0;
    }
  }

  List<int> _findMissingIgdbIds() {
    final ids = <int>{};
    for (final g in _games) {
      if (g.igdbId > 0 && !_metadata.containsKey(g.igdbId)) {
        ids.add(g.igdbId);
      }
    }
    return ids.toList();
  }

  BacklogRecommendation? _findScoredById(String gameId) {
    for (final r in state.allScored) {
      if (r.game.id == gameId) return r;
    }
    return null;
  }

  static List<RecommendationFeedbackEvent> _appendFeedback(
    List<RecommendationFeedbackEvent> existing,
    RecommendationFeedbackEvent event,
  ) {
    final updated = [...existing, event];
    if (updated.length > 100) {
      return updated.sublist(updated.length - 100);
    }
    return updated;
  }

  void _recompute({
    required bool advanceEpoch,
    required bool respectHeroPin,
  }) {
    _lastTrainingSignature ??= _trainingSignature(_games);

    final output = LycorisNetEngine.trainAndRecommend(
      games: _games,
      metadataByIgdbId: _metadata,
      rankingDataMap: _rankings,
      dimensionRatingsMap: _dimRatings,
      previousState: state.modelState,
      primaryCurrency: _primaryCurrency,
      exchangeRates: _exchangeRates,
      advanceEpoch: advanceEpoch,
      respectHeroPin: respectHeroPin,
    );

    state = state.copyWith(
      queue: output.recommendations,
      allScored: output.allScoredCandidates,
      modelState: output.modelState,
      metadataByIgdbId: _metadata,
    );
    unawaited(_repo.saveModelState(output.modelState));
  }
}

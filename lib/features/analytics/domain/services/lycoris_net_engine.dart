import 'dart:math' as math;
import '../../../../core/services/exchange_rate_service.dart';
import '../../../rankings/domain/models/game_ranking_data.dart';
import '../../../tracker/domain/models/game_entry.dart';
import '../../../tracker/domain/models/game_status.dart';
import '../../presentation/controllers/analytics_state.dart';
import '../models/backlog_recommendation.dart';
import '../models/lycoris_net_features.dart';
import '../models/lycoris_net_model_state.dart';
import 'lycoris_net_feature_extractor.dart';
import 'lycoris_net_linalg.dart';

/// Complete output of a LycorisNet training + scoring run.
class LycorisNetOutput {
  /// Ordered recommendation queue (Hero Strong Pick, Alternate, UCB Wildcard).
  final List<BacklogRecommendation> recommendations;

  /// All scored backlog candidates sorted best-first (diagnostic / UI sheets).
  final List<BacklogRecommendation> allScoredCandidates;

  /// Updated serializable model state (epoch bumped when [advanceEpoch] is true).
  final LycorisNetModelState modelState;

  const LycorisNetOutput({
    required this.recommendations,
    required this.allScoredCandidates,
    required this.modelState,
  });

  BacklogRecommendation? get primary =>
      recommendations.isNotEmpty ? recommendations.first : null;
}

/// Core generalized, offline-first, continuously self-improving two-headed
/// recommendation model (`LycorisNet v3.0`).
///
/// Key properties:
/// - Neutral priors: zero hardcoded single-user tastes or reject gates.
/// - Progressive complexity (Stage 0 -> 1 -> 2 -> 3) based on library size N.
/// - Exact closed-form Weighted Ridge solved via Cholesky decomposition.
/// - Analytical Hat-matrix LOO-CV selects regularization lambda automatically.
/// - Exact predictive variance `sigma(x)` drives UCB `WILDCARD` exploration.
/// - Decoupled Clock Head predicts expected hours & `PlaytimeBucket`.
/// - Out-of-sample Epoch regression guard & soft diversity/slot awareness.
class LycorisNetEngine {
  LycorisNetEngine._();

  static const List<double> _lambdaGrid = [
    0.25,
    0.5,
    1.0,
    2.0,
    4.0,
    8.0,
    16.0,
  ];

  static const List<(int, int)> _synergyPairs = [
    (0, 1), // G_A x G_B (Perspective x Gameplay)
    (1, 2), // G_B x G_C (Gameplay x Theme)
    (1, 3), // G_B x G_D (Gameplay x Craft/Narrative)
    (2, 3), // G_C x G_D (Theme x Craft/Narrative)
  ];

  static const double _minHysteresisGain = 0.35;
  static const double _recencyHalfLifeMonths = 30.0;
  static const double _recencyFloor = 0.50;
  static const double _residualStdFloor = 0.35;
  static const int _maxEpochHistory = 30;

  static double snapHalf(double value) => (value * 2.0).round() / 2.0;

  static PlaytimeBucket bucketForHours(double hours) {
    if (hours < 5.0) return PlaytimeBucket.biteSized;
    if (hours < 20.0) return PlaytimeBucket.shortCampaign;
    if (hours < 50.0) return PlaytimeBucket.deepDive;
    if (hours < 100.0) return PlaytimeBucket.epicOdyssey;
    return PlaytimeBucket.endlessVoid;
  }

  /// Determines model complexity stage from number of training examples.
  static int stageForCount(int nTraining, int nExplicitRated) {
    if (nTraining == 0) return 0;
    if (nExplicitRated < 10 && nTraining < 10) return 1;
    if (nTraining < 25) return 2;
    return 3;
  }

  /// Trains LycorisNet on [games] + side-channel signals and scores all
  /// [GameStatus.backlog] candidates (strictly NEVER [GameStatus.wishlist]).
  static LycorisNetOutput trainAndRecommend({
    required List<GameEntry> games,
    Map<int, GameFeatureMetadata> metadataByIgdbId = const {},
    Map<String, GameRankingData> rankingDataMap = const {},
    Map<String, DimensionRatings> dimensionRatingsMap = const {},
    LycorisNetModelState? previousState,
    String primaryCurrency = 'USD',
    ExchangeRates? exchangeRates,
    DateTime? now,
    bool advanceEpoch = true,
    bool respectHeroPin = true,
  }) {
    final ts = (now ?? DateTime.now()).toUtc();
    final prev = previousState ?? LycorisNetModelState.empty;

    // 1. Gather active library context (live-service & genre fatigue)
    final activePlayingGenreCounts = <String, int>{};
    int activeLiveServiceCount = 0;
    for (final g in games) {
      if (g.status != GameStatus.playing) continue;
      final meta = g.igdbId > 0 ? metadataByIgdbId[g.igdbId] : null;
      if (LycorisNetFeatureExtractor.isLiveServiceLike(g, meta)) {
        activeLiveServiceCount++;
      }
      final seenGenres = <String>{};
      for (final raw in [...g.genres, ...(meta?.genres ?? const [])]) {
        final norm = LycorisNetFeatureExtractor.normalizeTag(raw);
        if (norm.isNotEmpty && seenGenres.add(norm)) {
          activePlayingGenreCounts[norm] =
              (activePlayingGenreCounts[norm] ?? 0) + 1;
        }
      }
    }

    // 2. Separate eligible backlog candidates from training set
    final allBacklog =
        games.where((g) => g.status == GameStatus.backlog).toList();
    if (allBacklog.isEmpty) {
      return LycorisNetOutput(
        recommendations: const [],
        allScoredCandidates: const [],
        modelState: prev,
      );
    }

    final avoidSet = prev.avoidTags
        .map(LycorisNetFeatureExtractor.normalizeTag)
        .where((s) => s.isNotEmpty)
        .toSet();

    final nonAvoidedCandidates = allBacklog.where((g) {
      final meta = g.igdbId > 0 ? metadataByIgdbId[g.igdbId] : null;
      return !LycorisNetFeatureExtractor.matchesAvoidList(g, meta, avoidSet);
    }).toList();

    final eligibleCandidates = nonAvoidedCandidates.isNotEmpty
        ? nonAvoidedCandidates
        : allBacklog; // Safety: never return empty if user over-filtered

    // Partition training set (exclude wishlist & backlog when possible)
    var explicitRated = games
        .where(
          (g) =>
              g.personalRating > 0 &&
              g.status != GameStatus.wishlist &&
              g.status != GameStatus.backlog,
        )
        .toList();
    if (explicitRated.isEmpty) {
      explicitRated = games
          .where((g) => g.personalRating > 0 && g.status != GameStatus.wishlist)
          .toList();
    }

    // Collect implicit abandoned negatives (personalRating == 0, status == abandoned)
    final implicitAbandoned = games
        .where(
          (g) =>
              g.personalRating <= 0 &&
              g.status == GameStatus.abandoned,
        )
        .toList();

    // Collect implicit unrated completed only when user has < 5 explicit ratings
    final implicitCompleted = explicitRated.length < 5
        ? games
            .where(
              (g) =>
                  g.personalRating <= 0 &&
                  (g.status == GameStatus.completed ||
                      g.status == GameStatus.mastered),
            )
            .toList()
        : <GameEntry>[];

    final trainingGames = <GameEntry>[
      ...explicitRated,
      ...implicitAbandoned,
      ...implicitCompleted,
    ];

    // 3. Stage 0: Cold Start (no ratings / no implicit history)
    if (trainingGames.isEmpty) {
      return _coldStartRecommend(
        candidates: eligibleCandidates,
        metadataByIgdbId: metadataByIgdbId,
        previousState: prev,
        exchangeRates: exchangeRates,
        now: ts,
        activePlayingGenreCounts: activePlayingGenreCounts,
        activeLiveServiceCount: activeLiveServiceCount,
      );
    }

    // 4. Build extracted features for training samples
    final trainExtracted = trainingGames
        .map(
          (g) => LycorisNetFeatureExtractor.extract(
            game: g,
            metadata: g.igdbId > 0 ? metadataByIgdbId[g.igdbId] : null,
            exchangeRates: exchangeRates,
            now: ts,
            activePlayingGenreCounts: activePlayingGenreCounts,
            activeLiveServiceCount: activeLiveServiceCount,
          ),
        )
        .toList();

    // 5. Compute hybrid targets (rating + BT Elo tie-break + soft abandoned)
    //    and rank/playtime/recency sample weights
    final globalMean = _computeWeightedExplicitMean(explicitRated, rankingDataMap);
    final targets = <double>[];
    final sampleWeights = <double>[];
    final isExplicitFlags = <bool>[];
    final btScores = <double>[];

    // Rank map across ranked training games for linear [1.50 .. 0.50] schedule
    final rankedKeys = <String, double>{};
    for (final f in trainExtracted) {
      final rd = rankingDataMap[f.canonicalKey];
      if (rd != null && rd.comparisonCount > 0) {
        rankedKeys[f.canonicalKey] = rd.eloRating;
      }
    }
    final rankWeightByKey = _computeLinearRankWeights(rankedKeys);

    final btEloValues = rankedKeys.values.toList()..sort();
    final btMin = btEloValues.isNotEmpty ? btEloValues.first : 1200.0;
    final btMax = btEloValues.isNotEmpty ? btEloValues.last : 1200.0;
    final btSpan = (btMax - btMin) > 20.0 ? (btMax - btMin) : 0.0;

    for (final f in trainExtracted) {
      final g = f.game;
      final isExplicit = g.personalRating > 0;
      isExplicitFlags.add(isExplicit);

      double y;
      double statusWeight;
      if (isExplicit) {
        y = g.personalRating;
        statusWeight = 1.0;

        // Gentle Bradley-Terry tie-breaker (max +/-0.35 nudge)
        final rd = rankingDataMap[f.canonicalKey];
        if (rd != null && rd.comparisonCount >= 2 && btSpan > 0) {
          final eloNorm = ((rd.eloRating - btMin) / btSpan).clamp(0.0, 1.0);
          final implied = globalMean + (eloNorm - 0.5) * 2.4;
          y = (0.86 * y + 0.14 * implied).clamp(1.0, 10.0);
        }
      } else if (g.status == GameStatus.abandoned) {
        // Early drop = stronger negative signal; late drop = milder
        final dropFactor =
            (1.0 - (g.hoursPlayed / 40.0)).clamp(0.15, 1.0);
        y = math.min(globalMean - 1.4, 5.8).clamp(2.5, 6.2);
        statusWeight = 0.35 + 0.25 * dropFactor;
      } else {
        // Unrated completed/mastered (only used when explicit N < 5)
        y = (globalMean + (g.status == GameStatus.mastered ? 0.6 : 0.3))
            .clamp(1.0, 10.0);
        statusWeight = 0.28;
      }

      // Rank weight (mean 1.00 across ranked games, 1.00 default if unranked)
      final wRank = rankWeightByKey[f.canonicalKey] ?? 1.0;

      // Playtime weight (log-bounded so 500h live-service doesn't dominate)
      final wPlay = 1.0 +
          0.35 * (math.log(1.0 + g.hoursPlayed.clamp(0.0, 200.0)) / math.log(61.0));

      // Gentle recency decay (30-month half-life, floor 0.50)
      final refDate = g.completedAt ?? g.updatedAt;
      final ageMonths =
          (ts.difference(refDate).inDays / 30.0).clamp(0.0, 240.0);
      final wRecency = math.max(
        _recencyFloor,
        math.pow(0.5, ageMonths / _recencyHalfLifeMonths).toDouble(),
      );

      targets.add(y);
      sampleWeights.add(statusWeight * wRank * wPlay * wRecency);
      btScores.add(rankingDataMap[f.canonicalKey]?.eloRating ?? y);
    }

    // Add soft negative feedback adjustments from explicit "Less Like This" events
    final feedbackPenaltyByTag = _computeFeedbackTagPenalties(
      prev.feedbackLog,
      ts,
    );

    // 6. Select model stage & build feature schema (strictly from training set)
    final stage = stageForCount(trainExtracted.length, explicitRated.length);

    // Compute empirical training mean (bias b)
    double wSum = 0.0;
    double wySum = 0.0;
    for (int i = 0; i < targets.length; i++) {
      wSum += sampleWeights[i];
      wySum += sampleWeights[i] * targets[i];
    }
    final bias = wSum > 0 ? (wySum / wSum) : globalMean;
    final yRes = [for (final y in targets) y - bias];

    // Tag empirical affinities (computed strictly on training items)
    final tagStats = _computeTagAffinities(
      trainExtracted,
      yRes,
      sampleWeights,
      shrinkage: 2.5,
      feedbackPenaltyByTag: feedbackPenaltyByTag,
    );

    // Compute narrative / embodiment correlations inside training set
    final narCorr = _weightedCorrelation(
      trainExtracted.map((f) => f.narrativeSignal).toList(),
      yRes,
      sampleWeights,
    );
    final embCorr = _weightedCorrelation(
      trainExtracted.map((f) => f.embodiedSignal).toList(),
      yRes,
      sampleWeights,
    );
    tagStats['_nar_corr'] = narCorr;
    tagStats['_emb_corr'] = embCorr;

    // 9-dimension ratings signal (if user rated games with HelpMeRateSheet)
    final dimBoostByTag = _computeDimensionAxisBoost(
      dimensionRatingsMap: dimensionRatingsMap,
      trainExtracted: trainExtracted,
      globalMean: globalMean,
    );
    dimBoostByTag.forEach((k, v) {
      tagStats[k] = (tagStats[k] ?? 0.0) + v * 0.25;
    });

    // Build active feature vocabulary by stage
    final vocabKeys = _buildVocabulary(trainExtracted, stage);
    final featureNames = <String>[
      ...LycorisNetFeatureExtractor.groupKeys, // 0..5
      ...vocabKeys, // 6..6+V-1
      if (stage >= 3)
        for (final (a, b) in _synergyPairs)
          'syn:${LycorisNetFeatureExtractor.groupKeys[a]}x${LycorisNetFeatureExtractor.groupKeys[b]}',
    ];

    // Construct dense design matrix X (with LOO-safe group scalars per row!)
    final designMatrix = <List<double>>[];
    for (int i = 0; i < trainExtracted.length; i++) {
      final f = trainExtracted[i];
      // Exclude row i from tag affinities when constructing row i's group scalars
      // to eliminate in-sample target leakage in G_A..G_F!
      final looTagStats = _computeTagAffinitiesExcluding(
        trainExtracted,
        yRes,
        sampleWeights,
        excludeIndex: i,
        shrinkage: 2.5,
        feedbackPenaltyByTag: feedbackPenaltyByTag,
      );
      looTagStats['_nar_corr'] = narCorr;
      looTagStats['_emb_corr'] = embCorr;

      final groups =
          LycorisNetFeatureExtractor.computeGroupScalars(f, looTagStats);
      designMatrix.add(_assembleVector(f, groups, vocabKeys, stage));
    }

    // Build shrinkage prior vector (0 for fresh, mild blend from previous epoch)
    final d = featureNames.length;
    final prevWeightMap = <String, double>{
      ...prev.groupWeights,
      ...prev.featureWeights,
      ...prev.synergyWeights,
    };
    final priorVec = List<double>.filled(d, 0.0);

    // 7. Analytical Hat-Matrix LOO-CV sweep over lambda grid
    final cvResult = _fitWithLooCv(
      x: designMatrix,
      yRes: yRes,
      sampleWeights: sampleWeights,
      featureNames: featureNames,
      prior: priorVec,
      bias: bias,
      targets: targets,
      btScores: btScores,
    );

    var finalWeights = cvResult.weights;
    var precisionInv = cvResult.precisionInverse;
    var chosenLambda = cvResult.lambda;
    var guardTriggered = false;

    // 8. Monotonic regression guard: if previous epoch exists with comparable N
    //    and LOO-RMSE jumped > 12%, blend conservatively toward previous weights.
    final prevMetrics = prev.latestMetrics;
    if (advanceEpoch &&
        prevMetrics != null &&
        prevMetrics.stage == stage &&
        prevMetrics.ratedCount > 0 &&
        (explicitRated.length - prevMetrics.ratedCount).abs() <= 2 &&
        cvResult.looRmse > prevMetrics.looRmse * 1.12 &&
        prevMetrics.looRmse > 0.15) {
      guardTriggered = true;
      finalWeights = List<double>.generate(d, (i) {
        final name = featureNames[i];
        final prevW = prevWeightMap[name] ?? 0.0;
        return 0.70 * finalWeights[i] + 0.30 * prevW;
      });
    }

    // 9. Split learned weights by layer for interpretability & persistence
    final groupWeights = <String, double>{};
    final featureWeights = <String, double>{};
    final synergyWeights = <String, double>{};
    for (int i = 0; i < d; i++) {
      final name = featureNames[i];
      final w = finalWeights[i];
      if (LycorisNetFeatureExtractor.groupKeys.contains(name)) {
        groupWeights[name] = w;
      } else if (name.startsWith('syn:')) {
        synergyWeights[name] = w;
      } else {
        featureWeights[name] = w;
      }
    }

    // 10. Train decoupled Clock (Playtime) Head on log(1 + hoursPlayed)
    final clockResult = _trainClockHead(trainExtracted);

    // 11. Compute top positive / negative learned drivers for Insights UI
    final labelLookup = <String, String>{};
    for (final f in trainExtracted) {
      labelLookup.addAll(f.displayLabels);
    }
    final topPos = <String, double>{};
    final topNeg = <String, double>{};
    final driverEntries = <MapEntry<String, double>>[
      ...featureWeights.entries,
      ...synergyWeights.entries,
    ]..sort((a, b) => b.value.abs().compareTo(a.value.abs()));

    for (final entry in driverEntries) {
      final label = labelLookup[entry.key] ??
          LycorisNetFeatureExtractor.prettyFeatureLabel(entry.key);
      if (entry.value > 0.04 && topPos.length < 6) {
        topPos[label] = entry.value;
      } else if (entry.value < -0.04 && topNeg.length < 6) {
        topNeg[label] = entry.value;
      }
    }

    // Fallback to group drivers when in Stage 1
    if (topPos.isEmpty && topNeg.isEmpty) {
      final gSorted = groupWeights.entries.toList()
        ..sort((a, b) => b.value.abs().compareTo(a.value.abs()));
      for (final entry in gSorted) {
        final label = LycorisNetFeatureExtractor.prettyFeatureLabel(entry.key);
        if (entry.value >= 0.01 && topPos.length < 4) {
          topPos[label] = entry.value;
        } else if (entry.value <= -0.01 && topNeg.length < 4) {
          topNeg[label] = entry.value;
        }
      }
    }

    final nextEpoch = advanceEpoch ? (prev.epoch + 1) : prev.epoch;
    final epochMetrics = EpochMetrics(
      epoch: nextEpoch,
      stage: stage,
      trainingCount: trainExtracted.length,
      ratedCount: explicitRated.length,
      lambda: chosenLambda,
      looRawMae: cvResult.looRawMae,
      looSnappedMae: cvResult.looSnappedMae,
      looRmse: cvResult.looRmse,
      looExactHitPct: cvResult.looExactHitPct,
      looWithinHalfPct: cvResult.looWithinHalfPct,
      spearmanRankCorr: cvResult.spearmanRankCorr,
      clockLogMae: clockResult.logMae,
      residualStd: cvResult.residualStd,
      topPositiveDrivers: topPos,
      topNegativeDrivers: topNeg,
      guardTriggered: guardTriggered,
      computedAt: ts,
    );

      // 12. Score all eligible backlog candidates
    final historicalSeriesLiked = <String>{};
    final historicalGenresLiked = <String>{};
    for (final f in trainExtracted) {
      if (f.game.personalRating >= math.max(7.5, globalMean)) {
        final col = f.metadata?.collectionName;
        if (col != null && col.isNotEmpty) {
          historicalSeriesLiked.add(LycorisNetFeatureExtractor.normalizeTag(col));
        }
        for (final g in [...f.game.genres, ...(f.metadata?.genres ?? const [])]) {
          final norm = LycorisNetFeatureExtractor.normalizeTag(g);
          if (norm.isNotEmpty) historicalGenresLiked.add(norm);
        }
      }
    }

    final scoredAll = <BacklogRecommendation>[];
    for (final candidate in eligibleCandidates) {
      final f = LycorisNetFeatureExtractor.extract(
        game: candidate,
        metadata: candidate.igdbId > 0 ? metadataByIgdbId[candidate.igdbId] : null,
        exchangeRates: exchangeRates,
        now: ts,
        activePlayingGenreCounts: activePlayingGenreCounts,
        activeLiveServiceCount: activeLiveServiceCount,
      );

      final groups = LycorisNetFeatureExtractor.computeGroupScalars(f, tagStats);
      final vec = _assembleVector(f, groups, vocabKeys, stage);

      double delta = LycorisNetLinalg.dot(vec, finalWeights);

      // Soft feedback penalty for "Less Like This" tags
      double feedbackPenalty = 0.0;
      for (final tag in LycorisNetFeatureExtractor.filterTagsForGame(
        candidate,
        f.metadata,
      )) {
        feedbackPenalty += feedbackPenaltyByTag[tag] ?? 0.0;
      }
      delta -= feedbackPenalty.clamp(0.0, 1.8);

      // Mild series continuity bonus if user loved another entry in same franchise
      double seriesBonus = 0.0;
      final colName = f.metadata?.collectionName;
      if (colName != null &&
          historicalSeriesLiked
              .contains(LycorisNetFeatureExtractor.normalizeTag(colName))) {
        seriesBonus = 0.30;
        delta += seriesBonus;
      }

      // Soft familiarity nudge for sparse libraries (Stage 1 / near-zero variance)
      // so a user whose only rated game is a 9.5 RPG sees another RPG before random genres.
      double familiarityBonus = 0.0;
      if (stage <= 1) {
        final matchesLikedGenre = [
          ...candidate.genres,
          ...(f.metadata?.genres ?? const []),
        ].any((g) => historicalGenresLiked
            .contains(LycorisNetFeatureExtractor.normalizeTag(g)));
        if (matchesLikedGenre) {
          familiarityBonus = 0.12;
          delta += familiarityBonus;
        }
      }

      // Soft live-service slot collision & genre fatigue nudges
      final contextPenalty =
          (f.liveCollisionSignal * 0.45) + (f.genreFatigueSignal * 0.20);
      final rawPred = (bias + delta - contextPenalty).clamp(1.0, 10.0);
      final snappedPred = snapHalf(rawPred);

      // Exact Ridge predictive variance sigma(x) = s_res * sqrt(1 + x^T C x)
      final quad = LycorisNetLinalg.quadraticForm(vec, precisionInv)
          .clamp(0.0, 16.0);
      final sigma = (cvResult.residualStd * math.sqrt(1.0 + quad))
          .clamp(_residualStdFloor, 1.85);

      // Clock Head playtime prediction
      final estHours = _predictClockHours(f, clockResult);
      final estBucket = bucketForHours(estHours);

      // Compute normalized match score (0.45 .. 0.99)
      final ratingNorm = ((rawPred - 4.0) / 6.0).clamp(0.0, 1.0);
      final confidenceBonus = (1.0 - ((sigma - 0.35) / 1.5)).clamp(0.0, 1.0) * 0.06;
      final matchScore = (0.46 + ratingNorm * 0.47 + confidenceBonus)
          .clamp(0.45, 0.99);

      // Build human-readable explanations (positive & risk drivers)
      final positives = <String>[];
      final risks = <String>[];
      final contribList = <MapEntry<String, double>>[];
      for (int i = 0; i < d; i++) {
        final contrib = vec[i] * finalWeights[i];
        if (contrib.abs() > 0.06) {
          contribList.add(MapEntry(featureNames[i], contrib));
        }
      }
      contribList.sort((a, b) => b.value.abs().compareTo(a.value.abs()));

      for (final entry in contribList) {
        final pretty = f.displayLabels[entry.key] ??
            LycorisNetFeatureExtractor.prettyFeatureLabel(entry.key);
        if (entry.value > 0 && positives.length < 3) {
          positives.add(pretty);
        } else if (entry.value < 0 && risks.length < 2) {
          risks.add(pretty);
        }
      }
      if (seriesBonus > 0 && colName != null && positives.length < 3) {
        positives.insert(0, 'Series: $colName');
      }
      if (f.hasIgdbRating &&
          f.metadata!.consensusScore01 >= 0.82 &&
          positives.length < 3) {
        positives.add('${(f.metadata!.consensusScore01 * 100).round()}% Consensus');
      }
      if (f.liveCollisionSignal > 0 && risks.length < 2) {
        risks.add('Live-service overlap');
      }
      if (f.genreFatigueSignal > 0 && risks.length < 2) {
        risks.add('Active genre overlap');
      }
      if (!f.hasIgdbMeta && risks.length < 2) {
        risks.add('Limited metadata');
      }

      // Build primary reason & compact chips
      final primaryReason = positives.isNotEmpty
          ? 'Aligned with ${positives.take(2).join(' & ')}'
          : 'Predicted ${snappedPred.toStringAsFixed(1)}★ from your library profile';

      final chips = <String>[
        ...positives.take(2),
        candidate.storefront.label,
        if (f.priceUsd <= 0.01) 'Free',
      ].take(3).toList();

      final verdict = rawPred < math.min(6.2, globalMean - 1.5)
          ? LycorisNetVerdict.lowFit
          : (sigma > 0.90
              ? LycorisNetVerdict.wildcard
              : LycorisNetVerdict.strongPick);

      scoredAll.add(
        BacklogRecommendation(
          game: candidate,
          matchScore: matchScore,
          predictedRating: rawPred,
          primaryReason: primaryReason,
          matchingFactors: chips,
          verdict: verdict,
          uncertaintySigma: sigma,
          estimatedHours: estHours,
          estimatedBucket: estBucket,
          positiveDrivers: positives,
          riskFactors: risks,
          modelEpoch: nextEpoch,
        ),
      );
    }

    // 13. Build Top-3 Queue strictly from the best 3 picks by score,
    //     respecting snoozes & soft hero hysteresis.
    final activeUnsnoozed = scoredAll
        .where((r) => !prev.isSnoozed(r.game.id, ts))
        .toList();
    final pool = activeUnsnoozed.isNotEmpty ? activeUnsnoozed : scoredAll;

    double exploitScore(BacklogRecommendation r) =>
        r.predictedRating - 0.15 * r.uncertaintySigma;

    final byExploit = List<BacklogRecommendation>.from(pool)
      ..sort((a, b) {
        final cmp = exploitScore(b).compareTo(exploitScore(a));
        if (cmp != 0) return cmp;
        return b.game.addedAt.compareTo(a.game.addedAt);
      });

    // Apply soft hysteresis on hero game
    BacklogRecommendation hero = byExploit.first;
    if (respectHeroPin && prev.pinnedHeroGameId != null) {
      BacklogRecommendation? prevHero;
      for (final r in pool) {
        if (r.game.id == prev.pinnedHeroGameId) {
          prevHero = r;
          break;
        }
      }
      if (prevHero != null) {
        final beatsByMargin =
            exploitScore(hero) - exploitScore(prevHero) >= _minHysteresisGain;
        if (prev.isHeroManuallyPinned || !beatsByMargin) {
          hero = prevHero;
        }
      }
    }
    hero = hero.copyWith(verdict: LycorisNetVerdict.strongPick);

    final queue = <BacklogRecommendation>[hero];
    final usedIds = <String>{hero.game.id};

    for (final candidate in byExploit) {
      if (queue.length >= 3) break;
      if (usedIds.add(candidate.game.id)) {
        queue.add(candidate.copyWith(verdict: LycorisNetVerdict.alternate));
      }
    }

    // Update epoch history cleanly (bounded)
    final updatedHistory = advanceEpoch
        ? ([...prev.epochHistory, epochMetrics].length > _maxEpochHistory
            ? [...prev.epochHistory, epochMetrics]
                .sublist(prev.epochHistory.length + 1 - _maxEpochHistory)
            : [...prev.epochHistory, epochMetrics])
        : prev.epochHistory;

    final updatedState = prev.copyWith(
      epoch: nextEpoch,
      stage: stage,
      lambda: chosenLambda,
      globalMean: globalMean,
      bias: bias,
      groupWeights: groupWeights,
      featureWeights: featureWeights,
      synergyWeights: synergyWeights,
      clockWeights: clockResult.weights,
      clockBias: clockResult.bias,
      residualStd: cvResult.residualStd,
      pinnedHeroGameId: () => hero.game.id,
      epochHistory: updatedHistory,
      lastTrainedAt: ts,
    );

    final sortedAll = List<BacklogRecommendation>.from(scoredAll)
      ..sort((a, b) => b.predictedRating.compareTo(a.predictedRating));

    return LycorisNetOutput(
      recommendations: queue,
      allScoredCandidates: sortedAll,
      modelState: updatedState,
    );
  }

  /// Cold-start recommendation when user has zero rated/completed/abandoned games.
  static LycorisNetOutput _coldStartRecommend({
    required List<GameEntry> candidates,
    required Map<int, GameFeatureMetadata> metadataByIgdbId,
    required LycorisNetModelState previousState,
    required ExchangeRates? exchangeRates,
    required DateTime now,
    required Map<String, int> activePlayingGenreCounts,
    required int activeLiveServiceCount,
  }) {
    final scored = candidates.map((g) {
      final meta = g.igdbId > 0 ? metadataByIgdbId[g.igdbId] : null;
      final f = LycorisNetFeatureExtractor.extract(
        game: g,
        metadata: meta,
        exchangeRates: exchangeRates,
        now: now,
        activePlayingGenreCounts: activePlayingGenreCounts,
        activeLiveServiceCount: activeLiveServiceCount,
      );
      final paidBoost = f.priceUsd > 0 ? 0.35 : 0.0;
      final consensus = f.hasIgdbRating
          ? (4.0 + f.metadata!.consensusScore01 * 5.6)
          : 7.5;
      final pred = (consensus + paidBoost * 0.4).clamp(5.0, 9.5);
      final match = (0.58 + ((pred - 5.0) / 4.5) * 0.30).clamp(0.55, 0.90);
      final chips = <String>[
        g.storefront.label,
        if (g.genres.isNotEmpty) g.genres.first,
        if (f.hasIgdbRating) '${(f.metadata!.consensusScore01 * 100).round()}% Consensus',
      ].take(3).toList();

      return BacklogRecommendation(
        game: g,
        matchScore: match,
        predictedRating: pred,
        primaryReason: f.hasIgdbRating
            ? 'Highly rated by players (${(f.metadata!.consensusScore01 * 100).round()}% consensus)'
            : 'Ready to jump into from your backlog',
        matchingFactors: chips,
        verdict: LycorisNetVerdict.strongPick,
        uncertaintySigma: 1.05,
        estimatedHours: 14.0,
        estimatedBucket: PlaytimeBucket.shortCampaign,
        positiveDrivers: f.hasIgdbRating ? ['Community consensus'] : const [],
        riskFactors: const ['Cold start — rate games to personalize'],
        modelEpoch: previousState.epoch,
      );
    }).toList()
      ..sort((a, b) {
        final cmp = b.predictedRating.compareTo(a.predictedRating);
        if (cmp != 0) return cmp;
        return b.game.addedAt.compareTo(a.game.addedAt);
      });

    final queue = <BacklogRecommendation>[];
    for (int i = 0; i < scored.length && i < 3; i++) {
      final v =
          i == 0 ? LycorisNetVerdict.strongPick : LycorisNetVerdict.alternate;
      queue.add(scored[i].copyWith(verdict: v));
    }

    return LycorisNetOutput(
      recommendations: queue,
      allScoredCandidates: scored,
      modelState: previousState.copyWith(
        stage: 0,
        pinnedHeroGameId: () => queue.isNotEmpty ? queue.first.game.id : null,
      ),
    );
  }

  static double _computeWeightedExplicitMean(
    List<GameEntry> explicitRated,
    Map<String, GameRankingData> rankingDataMap,
  ) {
    if (explicitRated.isEmpty) return 7.5;
    double sum = 0.0;
    double wSum = 0.0;
    for (final g in explicitRated) {
      final w = 1.0 + (g.hoursPlayed.clamp(0.0, 60.0) / 60.0) * 0.25;
      sum += w * g.personalRating;
      wSum += w;
    }
    return wSum > 0 ? sum / wSum : 7.5;
  }

  /// Linearly maps Elo rank order 1..N onto `[1.50, 0.50]` (mean 1.00),
  /// matching the spec sheet's 3x anchor ratio between top and bottom ranks.
  static Map<String, double> _computeLinearRankWeights(
    Map<String, double> eloByKey,
  ) {
    final n = eloByKey.length;
    if (n == 0) return const {};
    if (n == 1) return {eloByKey.keys.first: 1.0};

    final sorted = eloByKey.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final out = <String, double>{};
    for (int i = 0; i < n; i++) {
      out[sorted[i].key] = 1.50 - (1.00 * i / (n - 1));
    }
    return out;
  }

  static Map<String, double> _computeFeedbackTagPenalties(
    List<RecommendationFeedbackEvent> log,
    DateTime now,
  ) {
    final penalties = <String, double>{};
    for (final ev in log) {
      if (ev.type != RecommendationFeedbackType.lessLikeThis) continue;
      final ageDays = now.difference(ev.timestamp).inDays.clamp(0, 365);
      final decay = math.pow(0.5, ageDays / 90.0).toDouble();
      for (final tag in ev.tags) {
        penalties[tag] = (penalties[tag] ?? 0.0) + 0.18 * decay;
      }
    }
    return penalties;
  }

  static Map<String, double> _computeTagAffinities(
    List<ExtractedGameFeatures> items,
    List<double> yRes,
    List<double> weights, {
    required double shrinkage,
    required Map<String, double> feedbackPenaltyByTag,
  }) =>
      _computeTagAffinitiesExcluding(
        items,
        yRes,
        weights,
        excludeIndex: -1,
        shrinkage: shrinkage,
        feedbackPenaltyByTag: feedbackPenaltyByTag,
      );

  static Map<String, double> _computeTagAffinitiesExcluding(
    List<ExtractedGameFeatures> items,
    List<double> yRes,
    List<double> weights, {
    required int excludeIndex,
    required double shrinkage,
    required Map<String, double> feedbackPenaltyByTag,
  }) {
    final num = <String, double>{};
    final den = <String, double>{};
    for (int i = 0; i < items.length; i++) {
      if (i == excludeIndex) continue;
      final w = weights[i];
      final y = yRes[i];
      items[i].sparse.forEach((k, v) {
        final av = v.abs();
        num[k] = (num[k] ?? 0.0) + w * av * y;
        den[k] = (den[k] ?? 0.0) + w * av;
      });
    }
    final out = <String, double>{};
    num.forEach((k, n) {
      final d = den[k] ?? 0.0;
      out[k] = (n / (d + shrinkage)) - (feedbackPenaltyByTag[k] ?? 0.0) * 0.5;
    });
    return out;
  }

  static double _weightedCorrelation(
    List<double> x,
    List<double> y,
    List<double> w,
  ) {
    final n = x.length;
    if (n < 3) return 0.0;
    double wSum = 0.0;
    double mx = 0.0;
    double my = 0.0;
    for (int i = 0; i < n; i++) {
      wSum += w[i];
      mx += w[i] * x[i];
      my += w[i] * y[i];
    }
    if (wSum <= 0) return 0.0;
    mx /= wSum;
    my /= wSum;

    double cov = 0.0;
    double vx = 0.0;
    double vy = 0.0;
    for (int i = 0; i < n; i++) {
      final dx = x[i] - mx;
      final dy = y[i] - my;
      cov += w[i] * dx * dy;
      vx += w[i] * dx * dx;
      vy += w[i] * dy * dy;
    }
    final den = math.sqrt(vx * vy);
    if (den <= 1e-9) return 0.0;
    return (cov / den).clamp(-1.0, 1.0);
  }

  /// Bridges persisted 9-dimension `HelpMeRateSheet` ratings into tag biases.
  static Map<String, double> _computeDimensionAxisBoost({
    required Map<String, DimensionRatings> dimensionRatingsMap,
    required List<ExtractedGameFeatures> trainExtracted,
    required double globalMean,
  }) {
    if (dimensionRatingsMap.isEmpty) return const {};
    final axisMap = <String, List<String>>{
      'story': ['kw:story-rich', 'kw:narrative', 'kw:cinematic', 'kw:choices matter'],
      'gameplay': ['genre:action', 'genre:shooter', 'genre:platformer', 'genre:hack and slash/beat \'em up'],
      'world': ['kw:open world', 'kw:exploration', 'kw:atmospheric'],
      'audio': ['kw:great soundtrack', 'kw:rhythm'],
      'replayability': ['kw:roguelite', 'kw:roguelike', 'kw:sandbox'],
    };

    final sums = <String, double>{};
    final counts = <String, int>{};
    for (final f in trainExtracted) {
      final dr = dimensionRatingsMap[f.canonicalKey];
      if (dr == null || dr.scores.isEmpty) continue;
      axisMap.forEach((metricKey, tags) {
        final score = dr.scores[metricKey];
        if (score == null) return;
        final delta = score - globalMean;
        for (final tag in tags) {
          if (f.sparse.containsKey(tag)) {
            sums[tag] = (sums[tag] ?? 0.0) + delta;
            counts[tag] = (counts[tag] ?? 0) + 1;
          }
        }
      });
    }
    final out = <String, double>{};
    sums.forEach((k, s) {
      final c = counts[k] ?? 0;
      if (c > 0) out[k] = s / (c + 2.0);
    });
    return out;
  }

  static List<String> _buildVocabulary(
    List<ExtractedGameFeatures> trainExtracted,
    int stage,
  ) {
    if (stage <= 1) return const [];
    final freq = <String, int>{};
    for (final f in trainExtracted) {
      for (final k in f.sparse.keys) {
        freq[k] = (freq[k] ?? 0) + 1;
      }
    }
    final minFreq = trainExtracted.length >= 12 ? 2 : 1;
    final eligible = freq.entries
        .where((e) => e.value >= minFreq)
        .toList()
      ..sort((a, b) {
        final cmp = b.value.compareTo(a.value);
        if (cmp != 0) return cmp;
        return a.key.compareTo(b.key);
      });

    // Cap sparse feature count so Cholesky matrix stays <= ~56x56 (<2ms on mobile)
    final maxVocab = stage >= 3 ? 42 : 28;
    return eligible.take(maxVocab).map((e) => e.key).toList();
  }

  static List<double> _assembleVector(
    ExtractedGameFeatures f,
    List<double> groups,
    List<String> vocabKeys,
    int stage,
  ) {
    final vec = <double>[
      ...groups,
      for (final k in vocabKeys) f.sparse[k] ?? 0.0,
      if (stage >= 3)
        for (final (a, b) in _synergyPairs) groups[a] * groups[b],
    ];
    return vec;
  }

  static _CvFitResult _fitWithLooCv({
    required List<List<double>> x,
    required List<double> yRes,
    required List<double> sampleWeights,
    required List<String> featureNames,
    required List<double> prior,
    required double bias,
    required List<double> targets,
    required List<double> btScores,
  }) {
    final n = x.length;
    final d = featureNames.length;

    _CvFitResult? best;

    for (final baseLambda in _lambdaGrid) {
      // Mildly lower penalty on pooled group scalars, higher on synergies
      final lambdas = List<double>.generate(d, (i) {
        final name = featureNames[i];
        if (LycorisNetFeatureExtractor.groupKeys.contains(name)) {
          return baseLambda * 0.75;
        }
        if (name.startsWith('syn:')) {
          return baseLambda * 2.25;
        }
        return baseLambda;
      });

      final sol = LycorisNetLinalg.solveWeightedRidge(
        x: x,
        y: yRes,
        sampleWeights: sampleWeights,
        lambdas: lambdas,
        prior: prior,
      );

      double wSum = 0.0;
      double sqErrSum = 0.0;
      double absErrSum = 0.0;
      double snappedErrSum = 0.0;
      int exactHits = 0;
      int withinHalf = 0;
      final looPreds = List<double>.filled(n, bias);

      for (int i = 0; i < n; i++) {
        final row = x[i];
        final w = sampleWeights[i];
        final yHatRes = LycorisNetLinalg.dot(row, sol.weights);
        final err = yRes[i] - yHatRes;

        // Hat matrix diagonal h_ii = w_i * x_i^T C x_i
        final hii =
            (w * LycorisNetLinalg.quadraticForm(row, sol.precisionInverse))
                .clamp(0.0, 0.92);
        final looErr = err / (1.0 - hii);
        final looPred = (targets[i] - looErr).clamp(1.0, 10.0);
        looPreds[i] = looPred;

        final absErr = looErr.abs();
        final snappedErr = (targets[i] - snapHalf(looPred)).abs();

        wSum += w;
        sqErrSum += w * looErr * looErr;
        absErrSum += w * absErr;
        snappedErrSum += w * snappedErr;
        if (snappedErr < 1e-6) exactHits++;
        if (snappedErr <= 0.5 + 1e-6) withinHalf++;
      }

      final looRmse = wSum > 0 ? math.sqrt(sqErrSum / wSum) : 0.75;
      final looRawMae = wSum > 0 ? absErrSum / wSum : 0.65;
      final looSnappedMae = wSum > 0 ? snappedErrSum / wSum : 0.65;

      if (best == null || looRmse < best.looRmse) {
        best = _CvFitResult(
          lambda: baseLambda,
          weights: sol.weights,
          precisionInverse: sol.precisionInverse,
          looRmse: looRmse,
          looRawMae: looRawMae,
          looSnappedMae: looSnappedMae,
          looExactHitPct: n > 0 ? (exactHits / n) * 100.0 : 0.0,
          looWithinHalfPct: n > 0 ? (withinHalf / n) * 100.0 : 0.0,
          spearmanRankCorr:
              LycorisNetLinalg.spearmanCorrelation(looPreds, btScores),
          residualStd: math.max(_residualStdFloor, looRmse),
        );
      }
    }

    return best!;
  }

  static _ClockModel _trainClockHead(List<ExtractedGameFeatures> items) {
    final played =
        items.where((f) => f.game.totalMinutesPlayed >= 30).toList();
    if (played.length < 3) {
      double defaultLog = 2.6; // ~12.5h
      if (played.isNotEmpty) {
        final sum = played.fold<double>(
          0.0,
          (acc, f) => acc + math.log(1.0 + f.game.hoursPlayed),
        );
        defaultLog = sum / played.length;
      }
      return _ClockModel(bias: defaultLog, weights: const {}, logMae: null);
    }

    final yLog = played.map((f) => math.log(1.0 + f.game.hoursPlayed)).toList();
    final bias = yLog.reduce((a, b) => a + b) / yLog.length;
    final yRes = [for (final v in yLog) v - bias];

    final freq = <String, int>{};
    for (final f in played) {
      for (final k in f.clockFeatures.keys) {
        freq[k] = (freq[k] ?? 0) + 1;
      }
    }
    final keys = freq.entries
        .where((e) => e.value >= (played.length >= 10 ? 2 : 1))
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final vocab = keys.take(24).map((e) => e.key).toList();

    final x = played
        .map((f) => [for (final k in vocab) f.clockFeatures[k] ?? 0.0])
        .toList();
    final weights = List<double>.filled(played.length, 1.0);
    final lambdas = List<double>.filled(vocab.length, 2.5);

    final sol = LycorisNetLinalg.solveWeightedRidge(
      x: x,
      y: yRes,
      sampleWeights: weights,
      lambdas: lambdas,
    );

    double errSum = 0.0;
    for (int i = 0; i < played.length; i++) {
      final pred = bias + LycorisNetLinalg.dot(x[i], sol.weights);
      errSum += (yLog[i] - pred).abs();
    }

    final weightMap = <String, double>{};
    for (int i = 0; i < vocab.length; i++) {
      weightMap[vocab[i]] = sol.weights[i];
    }

    return _ClockModel(
      bias: bias,
      weights: weightMap,
      logMae: errSum / played.length,
    );
  }

  static double _predictClockHours(
    ExtractedGameFeatures f,
    _ClockModel clock,
  ) {
    double logPred = clock.bias;
    clock.weights.forEach((k, w) {
      final v = f.clockFeatures[k];
      if (v != null) logPred += w * v;
    });
    final hours = math.exp(logPred.clamp(0.4, 5.2)) - 1.0;
    return hours.clamp(1.0, 180.0);
  }
}

class _CvFitResult {
  final double lambda;
  final List<double> weights;
  final List<List<double>> precisionInverse;
  final double looRmse;
  final double looRawMae;
  final double looSnappedMae;
  final double looExactHitPct;
  final double looWithinHalfPct;
  final double? spearmanRankCorr;
  final double residualStd;

  const _CvFitResult({
    required this.lambda,
    required this.weights,
    required this.precisionInverse,
    required this.looRmse,
    required this.looRawMae,
    required this.looSnappedMae,
    required this.looExactHitPct,
    required this.looWithinHalfPct,
    this.spearmanRankCorr,
    required this.residualStd,
  });
}

class _ClockModel {
  final double bias;
  final Map<String, double> weights;
  final double? logMae;

  const _ClockModel({
    required this.bias,
    required this.weights,
    this.logMae,
  });
}

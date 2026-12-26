import 'lycoris_net_features.dart';

/// Audit metrics logged for every LycorisNet Epoch refit.
class EpochMetrics {
  final int epoch;
  final int stage; // 0 = cold start, 1 = grouped, 2 = linear, 3 = synergy
  final int trainingCount;
  final int ratedCount;
  final double lambda;
  final double looRawMae;
  final double looSnappedMae;
  final double looRmse;
  final double looExactHitPct;
  final double looWithinHalfPct;
  final double? spearmanRankCorr;
  final double? clockLogMae;
  final double residualStd;
  final Map<String, double> topPositiveDrivers;
  final Map<String, double> topNegativeDrivers;
  final bool guardTriggered;
  final DateTime computedAt;

  const EpochMetrics({
    required this.epoch,
    required this.stage,
    required this.trainingCount,
    required this.ratedCount,
    required this.lambda,
    required this.looRawMae,
    required this.looSnappedMae,
    required this.looRmse,
    required this.looExactHitPct,
    required this.looWithinHalfPct,
    this.spearmanRankCorr,
    this.clockLogMae,
    required this.residualStd,
    this.topPositiveDrivers = const {},
    this.topNegativeDrivers = const {},
    this.guardTriggered = false,
    required this.computedAt,
  });

  String get stageLabel {
    switch (stage) {
      case 0:
        return 'Cold Start Prior';
      case 1:
        return 'Stage 1 · Pooled Groups';
      case 2:
        return 'Stage 2 · Personalized Linear';
      default:
        return 'Stage 3 · Full LycorisNet';
    }
  }

  Map<String, dynamic> toJson() => {
        'epoch': epoch,
        'stage': stage,
        'trainingCount': trainingCount,
        'ratedCount': ratedCount,
        'lambda': lambda,
        'looRawMae': looRawMae,
        'looSnappedMae': looSnappedMae,
        'looRmse': looRmse,
        'looExactHitPct': looExactHitPct,
        'looWithinHalfPct': looWithinHalfPct,
        'spearmanRankCorr': spearmanRankCorr,
        'clockLogMae': clockLogMae,
        'residualStd': residualStd,
        'topPositiveDrivers': topPositiveDrivers,
        'topNegativeDrivers': topNegativeDrivers,
        'guardTriggered': guardTriggered,
        'computedAt': computedAt.toIso8601String(),
      };

  factory EpochMetrics.fromJson(Map<dynamic, dynamic> json) {
    Map<String, double> parseMap(dynamic raw) {
      final out = <String, double>{};
      if (raw is Map) {
        raw.forEach((k, v) {
          if (v is num) out[k.toString()] = v.toDouble();
        });
      }
      return out;
    }

    return EpochMetrics(
      epoch: (json['epoch'] as num?)?.toInt() ?? 0,
      stage: (json['stage'] as num?)?.toInt() ?? 0,
      trainingCount: (json['trainingCount'] as num?)?.toInt() ?? 0,
      ratedCount: (json['ratedCount'] as num?)?.toInt() ?? 0,
      lambda: (json['lambda'] as num?)?.toDouble() ?? 2.0,
      looRawMae: (json['looRawMae'] as num?)?.toDouble() ?? 0.0,
      looSnappedMae: (json['looSnappedMae'] as num?)?.toDouble() ?? 0.0,
      looRmse: (json['looRmse'] as num?)?.toDouble() ?? 0.0,
      looExactHitPct: (json['looExactHitPct'] as num?)?.toDouble() ?? 0.0,
      looWithinHalfPct: (json['looWithinHalfPct'] as num?)?.toDouble() ?? 0.0,
      spearmanRankCorr: (json['spearmanRankCorr'] as num?)?.toDouble(),
      clockLogMae: (json['clockLogMae'] as num?)?.toDouble(),
      residualStd: (json['residualStd'] as num?)?.toDouble() ?? 0.75,
      topPositiveDrivers: parseMap(json['topPositiveDrivers']),
      topNegativeDrivers: parseMap(json['topNegativeDrivers']),
      guardTriggered: json['guardTriggered'] == true,
      computedAt: json['computedAt'] != null
          ? DateTime.tryParse(json['computedAt'].toString()) ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }
}

/// Complete serializable state of the on-device LycorisNet model.
class LycorisNetModelState {
  static const int currentModelVersion = 3;

  final int modelVersion;
  final int epoch;
  final int stage;
  final double lambda;
  final double globalMean;
  final double bias;
  final Map<String, double> groupWeights; // G_A..G_F
  final Map<String, double> featureWeights; // sparse feature residual weights
  final Map<String, double> synergyWeights; // pairwise G_i*G_j (Stage 3)
  final Map<String, double> clockWeights; // log(1+hours) head
  final double clockBias;
  final double residualStd;
  final List<String> avoidTags; // optional user-defined hard filters (empty default)
  final String? pinnedHeroGameId;
  final bool isHeroManuallyPinned;
  final Map<String, DateTime> snoozedUntilByGameId;
  final List<RecommendationFeedbackEvent> feedbackLog;
  final Map<String, FrozenPrediction> frozenPredictions;
  final List<EpochMetrics> epochHistory;
  final DateTime? lastTrainedAt;

  const LycorisNetModelState({
    this.modelVersion = currentModelVersion,
    this.epoch = 0,
    this.stage = 0,
    this.lambda = 2.0,
    this.globalMean = 7.5,
    this.bias = 7.5,
    this.groupWeights = const {},
    this.featureWeights = const {},
    this.synergyWeights = const {},
    this.clockWeights = const {},
    this.clockBias = 2.6, // ~12.5h neutral prior
    this.residualStd = 0.75,
    this.avoidTags = const [],
    this.pinnedHeroGameId,
    this.isHeroManuallyPinned = false,
    this.snoozedUntilByGameId = const {},
    this.feedbackLog = const [],
    this.frozenPredictions = const {},
    this.epochHistory = const [],
    this.lastTrainedAt,
  });

  static const LycorisNetModelState empty = LycorisNetModelState();

  EpochMetrics? get latestMetrics =>
      epochHistory.isNotEmpty ? epochHistory.last : null;

  List<FrozenPrediction> get gradedPredictions {
    final list = frozenPredictions.values.where((p) => p.isGraded).toList()
      ..sort((a, b) => b.gradedAt!.compareTo(a.gradedAt!));
    return list;
  }

  /// Out-of-sample MAE computed strictly from frozen pre-play predictions.
  double? get outOfSampleRawMae {
    final graded = gradedPredictions;
    if (graded.isEmpty) return null;
    final sum = graded.fold<double>(
      0.0,
      (acc, p) => acc + (p.rawError ?? 0.0).abs(),
    );
    return sum / graded.length;
  }

  /// Percentage of out-of-sample graded predictions within ±0.5 stars.
  double? get outOfSampleWithinHalfPct {
    final graded = gradedPredictions;
    if (graded.isEmpty) return null;
    final hits =
        graded.where((p) => (p.snappedError ?? 99.0).abs() <= 0.5 + 1e-6).length;
    return (hits / graded.length) * 100.0;
  }

  /// True if [gameId] is currently snoozed past [now].
  bool isSnoozed(String gameId, DateTime now) {
    final until = snoozedUntilByGameId[gameId];
    return until != null && until.isAfter(now);
  }

  LycorisNetModelState copyWith({
    int? modelVersion,
    int? epoch,
    int? stage,
    double? lambda,
    double? globalMean,
    double? bias,
    Map<String, double>? groupWeights,
    Map<String, double>? featureWeights,
    Map<String, double>? synergyWeights,
    Map<String, double>? clockWeights,
    double? clockBias,
    double? residualStd,
    List<String>? avoidTags,
    String? Function()? pinnedHeroGameId,
    bool? isHeroManuallyPinned,
    Map<String, DateTime>? snoozedUntilByGameId,
    List<RecommendationFeedbackEvent>? feedbackLog,
    Map<String, FrozenPrediction>? frozenPredictions,
    List<EpochMetrics>? epochHistory,
    DateTime? lastTrainedAt,
  }) {
    return LycorisNetModelState(
      modelVersion: modelVersion ?? this.modelVersion,
      epoch: epoch ?? this.epoch,
      stage: stage ?? this.stage,
      lambda: lambda ?? this.lambda,
      globalMean: globalMean ?? this.globalMean,
      bias: bias ?? this.bias,
      groupWeights: groupWeights ?? this.groupWeights,
      featureWeights: featureWeights ?? this.featureWeights,
      synergyWeights: synergyWeights ?? this.synergyWeights,
      clockWeights: clockWeights ?? this.clockWeights,
      clockBias: clockBias ?? this.clockBias,
      residualStd: residualStd ?? this.residualStd,
      avoidTags: avoidTags ?? this.avoidTags,
      pinnedHeroGameId:
          pinnedHeroGameId != null ? pinnedHeroGameId() : this.pinnedHeroGameId,
      isHeroManuallyPinned: isHeroManuallyPinned ?? this.isHeroManuallyPinned,
      snoozedUntilByGameId: snoozedUntilByGameId ?? this.snoozedUntilByGameId,
      feedbackLog: feedbackLog ?? this.feedbackLog,
      frozenPredictions: frozenPredictions ?? this.frozenPredictions,
      epochHistory: epochHistory ?? this.epochHistory,
      lastTrainedAt: lastTrainedAt ?? this.lastTrainedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'modelVersion': modelVersion,
        'epoch': epoch,
        'stage': stage,
        'lambda': lambda,
        'globalMean': globalMean,
        'bias': bias,
        'groupWeights': groupWeights,
        'featureWeights': featureWeights,
        'synergyWeights': synergyWeights,
        'clockWeights': clockWeights,
        'clockBias': clockBias,
        'residualStd': residualStd,
        'avoidTags': avoidTags,
        'pinnedHeroGameId': pinnedHeroGameId,
        'isHeroManuallyPinned': isHeroManuallyPinned,
        'snoozedUntilByGameId': snoozedUntilByGameId.map(
          (k, v) => MapEntry(k, v.toIso8601String()),
        ),
        'feedbackLog': feedbackLog.map((e) => e.toJson()).toList(),
        'frozenPredictions': frozenPredictions.map(
          (k, v) => MapEntry(k, v.toJson()),
        ),
        'epochHistory': epochHistory.map((e) => e.toJson()).toList(),
        'lastTrainedAt': lastTrainedAt?.toIso8601String(),
      };

  factory LycorisNetModelState.fromJson(Map<dynamic, dynamic> json) {
    Map<String, double> doubleMap(dynamic raw) {
      final out = <String, double>{};
      if (raw is Map) {
        raw.forEach((k, v) {
          if (v is num) out[k.toString()] = v.toDouble();
        });
      }
      return out;
    }

    final snoozed = <String, DateTime>{};
    if (json['snoozedUntilByGameId'] is Map) {
      (json['snoozedUntilByGameId'] as Map).forEach((k, v) {
        final dt = DateTime.tryParse(v.toString());
        if (dt != null) snoozed[k.toString()] = dt;
      });
    }

    final feedback = <RecommendationFeedbackEvent>[];
    if (json['feedbackLog'] is List) {
      for (final item in json['feedbackLog'] as List) {
        if (item is Map) {
          feedback.add(RecommendationFeedbackEvent.fromJson(item));
        }
      }
    }

    final frozen = <String, FrozenPrediction>{};
    if (json['frozenPredictions'] is Map) {
      (json['frozenPredictions'] as Map).forEach((k, v) {
        if (v is Map) frozen[k.toString()] = FrozenPrediction.fromJson(v);
      });
    }

    final history = <EpochMetrics>[];
    if (json['epochHistory'] is List) {
      for (final item in json['epochHistory'] as List) {
        if (item is Map) history.add(EpochMetrics.fromJson(item));
      }
    }

    return LycorisNetModelState(
      modelVersion: (json['modelVersion'] as num?)?.toInt() ??
          LycorisNetModelState.currentModelVersion,
      epoch: (json['epoch'] as num?)?.toInt() ?? 0,
      stage: (json['stage'] as num?)?.toInt() ?? 0,
      lambda: (json['lambda'] as num?)?.toDouble() ?? 2.0,
      globalMean: (json['globalMean'] as num?)?.toDouble() ?? 7.5,
      bias: (json['bias'] as num?)?.toDouble() ?? 7.5,
      groupWeights: doubleMap(json['groupWeights']),
      featureWeights: doubleMap(json['featureWeights']),
      synergyWeights: doubleMap(json['synergyWeights']),
      clockWeights: doubleMap(json['clockWeights']),
      clockBias: (json['clockBias'] as num?)?.toDouble() ?? 2.6,
      residualStd: (json['residualStd'] as num?)?.toDouble() ?? 0.75,
      avoidTags: (json['avoidTags'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      pinnedHeroGameId: json['pinnedHeroGameId']?.toString(),
      isHeroManuallyPinned: json['isHeroManuallyPinned'] == true,
      snoozedUntilByGameId: snoozed,
      feedbackLog: feedback,
      frozenPredictions: frozen,
      epochHistory: history,
      lastTrainedAt: json['lastTrainedAt'] != null
          ? DateTime.tryParse(json['lastTrainedAt'].toString())
          : null,
    );
  }
}

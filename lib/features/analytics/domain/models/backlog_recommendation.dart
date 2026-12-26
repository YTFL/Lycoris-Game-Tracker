import '../../presentation/controllers/analytics_state.dart';
import '../../../tracker/domain/models/game_entry.dart';
import 'lycoris_net_features.dart';

class BacklogRecommendation {
  final GameEntry game;
  final double matchScore; // 0.0 - 1.0
  final double predictedRating; // 1.0 - 10.0 (raw continuous score)
  final String primaryReason;
  final List<String> matchingFactors;

  // LycorisNet v3.0 extended outputs (all optional for backward compatibility)
  final LycorisNetVerdict verdict;
  final double uncertaintySigma; // epistemic predictive std-dev band (±σ)
  final double? estimatedHours; // Clock Head predicted playtime
  final PlaytimeBucket? estimatedBucket;
  final List<String> positiveDrivers;
  final List<String> riskFactors;
  final int modelEpoch;

  const BacklogRecommendation({
    required this.game,
    required this.matchScore,
    required this.predictedRating,
    required this.primaryReason,
    this.matchingFactors = const [],
    this.verdict = LycorisNetVerdict.strongPick,
    this.uncertaintySigma = 0.75,
    this.estimatedHours,
    this.estimatedBucket,
    this.positiveDrivers = const [],
    this.riskFactors = const [],
    this.modelEpoch = 0,
  });

  /// Quantized 0.5-step rating matching the app's personal rating scale.
  double get snappedRating => (predictedRating * 2.0).round() / 2.0;

  String get confidenceLabel {
    if (uncertaintySigma <= 0.55) return 'High';
    if (uncertaintySigma <= 0.90) return 'Medium';
    return 'Low';
  }

  BacklogRecommendation copyWith({
    GameEntry? game,
    double? matchScore,
    double? predictedRating,
    String? primaryReason,
    List<String>? matchingFactors,
    LycorisNetVerdict? verdict,
    double? uncertaintySigma,
    double? estimatedHours,
    PlaytimeBucket? estimatedBucket,
    List<String>? positiveDrivers,
    List<String>? riskFactors,
    int? modelEpoch,
  }) {
    return BacklogRecommendation(
      game: game ?? this.game,
      matchScore: matchScore ?? this.matchScore,
      predictedRating: predictedRating ?? this.predictedRating,
      primaryReason: primaryReason ?? this.primaryReason,
      matchingFactors: matchingFactors ?? this.matchingFactors,
      verdict: verdict ?? this.verdict,
      uncertaintySigma: uncertaintySigma ?? this.uncertaintySigma,
      estimatedHours: estimatedHours ?? this.estimatedHours,
      estimatedBucket: estimatedBucket ?? this.estimatedBucket,
      positiveDrivers: positiveDrivers ?? this.positiveDrivers,
      riskFactors: riskFactors ?? this.riskFactors,
      modelEpoch: modelEpoch ?? this.modelEpoch,
    );
  }

  Map<String, dynamic> toJson() => {
        'gameId': game.id,
        'matchScore': matchScore,
        'predictedRating': predictedRating,
        'primaryReason': primaryReason,
        'matchingFactors': matchingFactors,
        'verdict': verdict.name,
        'uncertaintySigma': uncertaintySigma,
        'estimatedHours': estimatedHours,
        'estimatedBucket': estimatedBucket?.name,
        'positiveDrivers': positiveDrivers,
        'riskFactors': riskFactors,
        'modelEpoch': modelEpoch,
      };
}

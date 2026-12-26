/// Extended metadata and behavioral signal models for LycorisNet.
class GameFeatureMetadata {
  final int igdbId;
  final List<String> genres;
  final List<String> themes;
  final List<String> playerPerspectives;
  final List<String> gameModes;
  final List<String> keywords;
  final int? releaseYear;
  final double? aggregatedRating; // Critic consensus 0..100
  final double? totalRating; // Combined critic + community 0..100
  final int? totalRatingCount;
  final List<String> developers;
  final List<String> publishers;
  final String? collectionName;
  final DateTime fetchedAt;

  const GameFeatureMetadata({
    required this.igdbId,
    this.genres = const [],
    this.themes = const [],
    this.playerPerspectives = const [],
    this.gameModes = const [],
    this.keywords = const [],
    this.releaseYear,
    this.aggregatedRating,
    this.totalRating,
    this.totalRatingCount,
    this.developers = const [],
    this.publishers = const [],
    this.collectionName,
    required this.fetchedAt,
  });

  bool get hasRating =>
      (aggregatedRating != null && aggregatedRating! > 0) ||
      (totalRating != null && totalRating! > 0);

  /// Normalized 0..1 consensus quality score shrunk mildly toward 0.68 when count is tiny.
  double get consensusScore01 {
    final raw = totalRating ?? aggregatedRating;
    if (raw == null || raw <= 0) return 0.68;
    final count = (totalRatingCount ?? 10).clamp(0, 200);
    final confidence = count / (count + 12.0);
    final normalized = (raw / 100.0).clamp(0.0, 1.0);
    return 0.68 + confidence * (normalized - 0.68);
  }

  factory GameFeatureMetadata.fromIgdbJson(Map<String, dynamic> json) {
    List<String> extractNames(dynamic list) {
      if (list is! List) return const [];
      return list
          .map((e) => e is Map ? e['name']?.toString().trim() : null)
          .whereType<String>()
          .where((s) => s.isNotEmpty)
          .toList();
    }

    int? releaseYear;
    final ts = json['first_release_date'];
    if (ts is num && ts > 0) {
      releaseYear =
          DateTime.fromMillisecondsSinceEpoch(ts.toInt() * 1000, isUtc: true)
              .year;
    }

    final devs = <String>[];
    final pubs = <String>[];
    final companies = json['involved_companies'];
    if (companies is List) {
      for (final item in companies) {
        if (item is! Map) continue;
        final company = item['company'];
        final name =
            company is Map ? company['name']?.toString().trim() : null;
        if (name == null || name.isEmpty) continue;
        if (item['developer'] == true) devs.add(name);
        if (item['publisher'] == true) pubs.add(name);
      }
    }

    String? collectionName;
    final coll = json['collection'];
    if (coll is Map) {
      final name = coll['name']?.toString().trim();
      if (name != null && name.isNotEmpty) collectionName = name;
    }

    final rawKeywords = extractNames(json['keywords']);
    final cappedKeywords = rawKeywords.take(24).toList();

    return GameFeatureMetadata(
      igdbId: (json['id'] as num?)?.toInt() ?? 0,
      genres: extractNames(json['genres']),
      themes: extractNames(json['themes']),
      playerPerspectives: extractNames(json['player_perspectives']),
      gameModes: extractNames(json['game_modes']),
      keywords: cappedKeywords,
      releaseYear: releaseYear,
      aggregatedRating: (json['aggregated_rating'] as num?)?.toDouble(),
      totalRating: (json['total_rating'] as num?)?.toDouble(),
      totalRatingCount: (json['total_rating_count'] as num?)?.toInt(),
      developers: devs.take(3).toList(),
      publishers: pubs.take(2).toList(),
      collectionName: collectionName,
      fetchedAt: DateTime.now().toUtc(),
    );
  }

  Map<String, dynamic> toJson() => {
        'igdbId': igdbId,
        'genres': genres,
        'themes': themes,
        'playerPerspectives': playerPerspectives,
        'gameModes': gameModes,
        'keywords': keywords,
        'releaseYear': releaseYear,
        'aggregatedRating': aggregatedRating,
        'totalRating': totalRating,
        'totalRatingCount': totalRatingCount,
        'developers': developers,
        'publishers': publishers,
        'collectionName': collectionName,
        'fetchedAt': fetchedAt.toIso8601String(),
      };

  factory GameFeatureMetadata.fromJson(Map<dynamic, dynamic> json) {
    List<String> strList(dynamic v) =>
        (v as List?)?.map((e) => e.toString()).toList() ?? const [];

    return GameFeatureMetadata(
      igdbId: (json['igdbId'] as num?)?.toInt() ?? 0,
      genres: strList(json['genres']),
      themes: strList(json['themes']),
      playerPerspectives: strList(json['playerPerspectives']),
      gameModes: strList(json['gameModes']),
      keywords: strList(json['keywords']),
      releaseYear: (json['releaseYear'] as num?)?.toInt(),
      aggregatedRating: (json['aggregatedRating'] as num?)?.toDouble(),
      totalRating: (json['totalRating'] as num?)?.toDouble(),
      totalRatingCount: (json['totalRatingCount'] as num?)?.toInt(),
      developers: strList(json['developers']),
      publishers: strList(json['publishers']),
      collectionName: json['collectionName']?.toString(),
      fetchedAt: json['fetchedAt'] != null
          ? DateTime.tryParse(json['fetchedAt'].toString()) ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }
}

/// Persisted 9-dimension ratings from HelpMeRateSheet, keyed by ComparisonMetric.key.
class DimensionRatings {
  final String canonicalKey;
  final Map<String, int> scores; // metric.key -> 1..10
  final DateTime updatedAt;

  const DimensionRatings({
    required this.canonicalKey,
    required this.scores,
    required this.updatedAt,
  });

  double get average {
    if (scores.isEmpty) return 0.0;
    final sum = scores.values.fold<int>(0, (acc, v) => acc + v);
    return sum / scores.length;
  }

  Map<String, dynamic> toJson() => {
        'canonicalKey': canonicalKey,
        'scores': scores,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory DimensionRatings.fromJson(Map<dynamic, dynamic> json) {
    final rawScores = json['scores'];
    final parsed = <String, int>{};
    if (rawScores is Map) {
      rawScores.forEach((k, v) {
        if (v is num && v > 0) {
          parsed[k.toString()] = v.toInt().clamp(1, 10);
        }
      });
    }
    return DimensionRatings(
      canonicalKey: json['canonicalKey']?.toString() ?? '',
      scores: parsed,
      updatedAt: json['updatedAt'] != null
          ? DateTime.tryParse(json['updatedAt'].toString()) ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }
}

enum RecommendationFeedbackType {
  accepted,
  snoozed,
  lessLikeThis,
}

class RecommendationFeedbackEvent {
  final String gameId;
  final String canonicalKey;
  final RecommendationFeedbackType type;
  final List<String> tags;
  final DateTime timestamp;
  final DateTime? snoozeUntil;

  const RecommendationFeedbackEvent({
    required this.gameId,
    required this.canonicalKey,
    required this.type,
    this.tags = const [],
    required this.timestamp,
    this.snoozeUntil,
  });

  Map<String, dynamic> toJson() => {
        'gameId': gameId,
        'canonicalKey': canonicalKey,
        'type': type.name,
        'tags': tags,
        'timestamp': timestamp.toIso8601String(),
        'snoozeUntil': snoozeUntil?.toIso8601String(),
      };

  factory RecommendationFeedbackEvent.fromJson(Map<dynamic, dynamic> json) {
    final typeName = json['type']?.toString();
    final type = RecommendationFeedbackType.values.firstWhere(
      (e) => e.name == typeName,
      orElse: () => RecommendationFeedbackType.snoozed,
    );
    return RecommendationFeedbackEvent(
      gameId: json['gameId']?.toString() ?? '',
      canonicalKey: json['canonicalKey']?.toString() ?? '',
      type: type,
      tags: (json['tags'] as List?)?.map((e) => e.toString()).toList() ??
          const [],
      timestamp: json['timestamp'] != null
          ? DateTime.tryParse(json['timestamp'].toString()) ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      snoozeUntil: json['snoozeUntil'] != null
          ? DateTime.tryParse(json['snoozeUntil'].toString())
          : null,
    );
  }
}

/// Snapshot of a pre-play prediction frozen before the user finishes a game,
/// enabling true out-of-sample grading once completed/rated/abandoned.
class FrozenPrediction {
  final String gameId;
  final String canonicalKey;
  final String title;
  final double predictedRaw;
  final double predictedSnapped;
  final double uncertaintySigma;
  final double? estimatedHours;
  final int epoch;
  final DateTime frozenAt;
  final double? actualRating;
  final double? actualHours;
  final DateTime? gradedAt;
  final String? statusAtGrade;

  const FrozenPrediction({
    required this.gameId,
    required this.canonicalKey,
    required this.title,
    required this.predictedRaw,
    required this.predictedSnapped,
    required this.uncertaintySigma,
    this.estimatedHours,
    required this.epoch,
    required this.frozenAt,
    this.actualRating,
    this.actualHours,
    this.gradedAt,
    this.statusAtGrade,
  });

  bool get isGraded => gradedAt != null && actualRating != null;

  double? get rawError =>
      actualRating != null ? (actualRating! - predictedRaw) : null;

  double? get snappedError =>
      actualRating != null ? (actualRating! - predictedSnapped) : null;

  FrozenPrediction grade({
    required double actualRating,
    required double actualHours,
    required String statusAtGrade,
    DateTime? gradedAt,
  }) {
    return FrozenPrediction(
      gameId: gameId,
      canonicalKey: canonicalKey,
      title: title,
      predictedRaw: predictedRaw,
      predictedSnapped: predictedSnapped,
      uncertaintySigma: uncertaintySigma,
      estimatedHours: estimatedHours,
      epoch: epoch,
      frozenAt: frozenAt,
      actualRating: actualRating,
      actualHours: actualHours,
      gradedAt: gradedAt ?? DateTime.now().toUtc(),
      statusAtGrade: statusAtGrade,
    );
  }

  Map<String, dynamic> toJson() => {
        'gameId': gameId,
        'canonicalKey': canonicalKey,
        'title': title,
        'predictedRaw': predictedRaw,
        'predictedSnapped': predictedSnapped,
        'uncertaintySigma': uncertaintySigma,
        'estimatedHours': estimatedHours,
        'epoch': epoch,
        'frozenAt': frozenAt.toIso8601String(),
        'actualRating': actualRating,
        'actualHours': actualHours,
        'gradedAt': gradedAt?.toIso8601String(),
        'statusAtGrade': statusAtGrade,
      };

  factory FrozenPrediction.fromJson(Map<dynamic, dynamic> json) {
    return FrozenPrediction(
      gameId: json['gameId']?.toString() ?? '',
      canonicalKey: json['canonicalKey']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      predictedRaw: (json['predictedRaw'] as num?)?.toDouble() ?? 7.5,
      predictedSnapped: (json['predictedSnapped'] as num?)?.toDouble() ?? 7.5,
      uncertaintySigma: (json['uncertaintySigma'] as num?)?.toDouble() ?? 0.8,
      estimatedHours: (json['estimatedHours'] as num?)?.toDouble(),
      epoch: (json['epoch'] as num?)?.toInt() ?? 0,
      frozenAt: json['frozenAt'] != null
          ? DateTime.tryParse(json['frozenAt'].toString()) ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      actualRating: (json['actualRating'] as num?)?.toDouble(),
      actualHours: (json['actualHours'] as num?)?.toDouble(),
      gradedAt: json['gradedAt'] != null
          ? DateTime.tryParse(json['gradedAt'].toString())
          : null,
      statusAtGrade: json['statusAtGrade']?.toString(),
    );
  }
}

enum LycorisNetVerdict {
  strongPick('STRONG PICK'),
  alternate('ALTERNATE'),
  wildcard('WILDCARD'),
  lowFit('LOW FIT');

  final String label;
  const LycorisNetVerdict(this.label);
}

import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:lycoris/features/analytics/data/lycoris_net_repository.dart';
import 'package:lycoris/features/analytics/domain/models/lycoris_net_features.dart';
import 'package:lycoris/features/analytics/domain/models/lycoris_net_model_state.dart';
import 'package:lycoris/features/analytics/domain/services/lycoris_net_engine.dart';
import 'package:lycoris/features/analytics/domain/services/lycoris_net_linalg.dart';
import 'package:lycoris/features/analytics/presentation/controllers/analytics_state.dart';
import 'package:lycoris/features/analytics/presentation/controllers/lycoris_net_notifier.dart';
import 'package:lycoris/features/rankings/domain/models/game_ranking_data.dart';
import 'package:lycoris/features/search/data/igdb_service.dart';
import 'package:lycoris/features/tracker/domain/models/game_entry.dart';
import 'package:lycoris/features/tracker/domain/models/game_status.dart';
import 'package:lycoris/features/tracker/domain/models/storefront.dart';

GameEntry _game({
  required String id,
  required int igdbId,
  required String title,
  required List<String> genres,
  GameStatus status = GameStatus.completed,
  double rating = 0.0,
  int minutes = 1200,
  double price = 20.0,
  Storefront sf = Storefront.steam,
  DateTime? addedAt,
}) {
  final ts = addedAt ?? DateTime(2026, 6, 1);
  return GameEntry(
    id: id,
    igdbId: igdbId,
    title: title,
    genres: genres,
    storefront: sf,
    status: status,
    totalMinutesPlayed: minutes,
    basePrice: price,
    personalRating: rating,
    addedAt: ts,
    completedAt: status == GameStatus.completed ? ts : null,
    updatedAt: ts,
  );
}

GameFeatureMetadata _meta({
  required int igdbId,
  List<String> genres = const [],
  List<String> themes = const [],
  List<String> perspectives = const [],
  List<String> modes = const ['Single player'],
  List<String> keywords = const [],
  double? totalRating = 82.0,
  int? count = 120,
  String? collection,
}) {
  return GameFeatureMetadata(
    igdbId: igdbId,
    genres: genres,
    themes: themes,
    playerPerspectives: perspectives,
    gameModes: modes,
    keywords: keywords,
    releaseYear: 2023,
    totalRating: totalRating,
    aggregatedRating: totalRating,
    totalRatingCount: count,
    collectionName: collection,
    fetchedAt: DateTime(2026, 6, 1),
  );
}

void main() {
  group('LycorisNetLinalg Tests', () {
    test('solveWeightedRidge matches exact analytical solution and inverse', () {
      // Simple 2x2 well-conditioned problem
      final x = [
        [1.0, 0.0],
        [0.0, 1.0],
        [1.0, 1.0],
      ];
      final y = [2.0, 3.0, 5.0];
      final w = [1.0, 1.0, 1.0];
      final lam = [0.001, 0.001];

      final sol = LycorisNetLinalg.solveWeightedRidge(
        x: x,
        y: y,
        sampleWeights: w,
        lambdas: lam,
      );

      expect(sol.weights[0], closeTo(2.0, 0.01));
      expect(sol.weights[1], closeTo(3.0, 0.01));
      // Precision matrix is roughly [[2,1],[1,2]], inverse [[2/3,-1/3],[-1/3,2/3]]
      expect(sol.precisionInverse[0][0], closeTo(2.0 / 3.0, 0.01));
      expect(sol.precisionInverse[0][1], closeTo(-1.0 / 3.0, 0.01));
      expect(
        LycorisNetLinalg.quadraticForm([1.0, 0.0], sol.precisionInverse),
        closeTo(2.0 / 3.0, 0.01),
      );
    });

    test('spearmanCorrelation handles monotonic, inverse, and tied ranks', () {
      expect(
        LycorisNetLinalg.spearmanCorrelation([1, 2, 3, 4], [10, 20, 30, 40]),
        closeTo(1.0, 1e-6),
      );
      expect(
        LycorisNetLinalg.spearmanCorrelation([1, 2, 3, 4], [40, 30, 20, 10]),
        closeTo(-1.0, 1e-6),
      );
      expect(LycorisNetLinalg.spearmanCorrelation([1, 2], [3, 4]), isNull);
    });
  });

  group('LycorisNetEngine Generalization & Self-Improvement Tests', () {
    test('Cold start uses IGDB consensus prior and never picks wishlist', () {
      final games = [
        _game(
          id: 'w1',
          igdbId: 10,
          title: 'Wishlist Masterpiece',
          genres: ['RPG'],
          status: GameStatus.wishlist,
          minutes: 0,
        ),
        _game(
          id: 'b_low',
          igdbId: 11,
          title: 'Low Consensus Backlog',
          genres: ['Action'],
          status: GameStatus.backlog,
          minutes: 0,
        ),
        _game(
          id: 'b_high',
          igdbId: 12,
          title: 'High Consensus Backlog',
          genres: ['RPG'],
          status: GameStatus.backlog,
          minutes: 0,
        ),
      ];
      final metas = {
        10: _meta(igdbId: 10, totalRating: 98.0),
        11: _meta(igdbId: 11, totalRating: 58.0),
        12: _meta(igdbId: 12, totalRating: 93.0),
      };

      final out = LycorisNetEngine.trainAndRecommend(
        games: games,
        metadataByIgdbId: metas,
      );

      expect(out.modelState.stage, 0);
      expect(out.primary?.game.id, 'b_high');
      expect(out.allScoredCandidates.any((r) => r.game.id == 'w1'), isFalse);
    });

    test('Adapts equally to opposite player archetypes (no hardcoded gates!)', () {
      // Archetype A: Loves 2D Roguelite Deckbuilders, dislikes 3D Cinema
      final gamesRogue = [
        _game(id: 'r1', igdbId: 1, title: 'Rogue 1', genres: ['Indie', 'Card'], rating: 9.5),
        _game(id: 'r2', igdbId: 2, title: 'Rogue 2', genres: ['Indie', 'Card'], rating: 9.0),
        _game(id: 'r3', igdbId: 3, title: 'Rogue 3', genres: ['Indie', 'Card'], rating: 9.2),
        _game(id: 'c1', igdbId: 4, title: 'Cinema 1', genres: ['Adventure'], rating: 4.5, status: GameStatus.abandoned, minutes: 120),
        _game(id: 'c2', igdbId: 5, title: 'Cinema 2', genres: ['Adventure'], rating: 5.0, status: GameStatus.abandoned, minutes: 90),
        _game(id: 'b_rogue', igdbId: 6, title: 'Backlog Rogue', genres: ['Indie', 'Card'], status: GameStatus.backlog, minutes: 0),
        _game(id: 'b_cinema', igdbId: 7, title: 'Backlog Cinema', genres: ['Adventure'], status: GameStatus.backlog, minutes: 0),
      ];
      final metasRogue = {
        1: _meta(igdbId: 1, keywords: ['roguelite', '2d', 'deckbuilder'], perspectives: ['Side view']),
        2: _meta(igdbId: 2, keywords: ['roguelike', '2d', 'deckbuilder'], perspectives: ['Side view']),
        3: _meta(igdbId: 3, keywords: ['roguelite', '2d', 'pixel graphics'], perspectives: ['Side view']),
        4: _meta(igdbId: 4, keywords: ['cinematic', 'story-rich'], perspectives: ['Third person']),
        5: _meta(igdbId: 5, keywords: ['cinematic', 'narrative'], perspectives: ['Third person']),
        6: _meta(igdbId: 6, keywords: ['roguelite', '2d', 'deckbuilder'], perspectives: ['Side view'], totalRating: 80.0),
        7: _meta(igdbId: 7, keywords: ['cinematic', 'story-rich'], perspectives: ['Third person'], totalRating: 80.0),
      };

      final outRogue = LycorisNetEngine.trainAndRecommend(
        games: gamesRogue,
        metadataByIgdbId: metasRogue,
      );
      expect(outRogue.primary?.game.id, 'b_rogue');

      // Archetype B: Exact opposite — loves Cozy Farming & Simulation
      final gamesCozy = [
        _game(id: 'z1', igdbId: 101, title: 'Cozy 1', genres: ['Simulator'], rating: 9.5),
        _game(id: 'z2', igdbId: 102, title: 'Cozy 2', genres: ['Simulator'], rating: 9.2),
        _game(id: 'z3', igdbId: 103, title: 'Cozy 3', genres: ['Simulator'], rating: 9.0),
        _game(id: 's1', igdbId: 104, title: 'Shooter 1', genres: ['Shooter'], rating: 4.0, status: GameStatus.abandoned, minutes: 60),
        _game(id: 'b_cozy', igdbId: 105, title: 'Backlog Cozy', genres: ['Simulator'], status: GameStatus.backlog, minutes: 0),
        _game(id: 'b_shoot', igdbId: 106, title: 'Backlog Shooter', genres: ['Shooter'], status: GameStatus.backlog, minutes: 0),
      ];
      final outCozy = LycorisNetEngine.trainAndRecommend(games: gamesCozy);
      expect(outCozy.primary?.game.id, 'b_cozy');
    });

    test('Avoid List excludes tagged games while preserving defaults', () {
      final games = [
        _game(id: 'r1', igdbId: 1, title: 'RPG Hit', genres: ['RPG'], rating: 9.5),
        _game(id: 'r2', igdbId: 2, title: 'RPG Hit 2', genres: ['RPG'], rating: 9.0),
        _game(id: 'b_rpg', igdbId: 3, title: 'Backlog RPG', genres: ['RPG'], status: GameStatus.backlog, minutes: 0),
        _game(id: 'b_act', igdbId: 4, title: 'Backlog Action', genres: ['Action'], status: GameStatus.backlog, minutes: 0),
      ];
      final out = LycorisNetEngine.trainAndRecommend(
        games: games,
        previousState: const LycorisNetModelState(avoidTags: ['genre:rpg']),
      );
      expect(out.primary?.game.id, 'b_act');
    });

    test('Stage 3 unlocks at N>=25, predicts Clock Head & Top-3 queue quickly', () {
      final games = <GameEntry>[];
      final metas = <int, GameFeatureMetadata>{};
      final rankings = <String, GameRankingData>{};

      for (int i = 1; i <= 28; i++) {
        final isRpg = i % 2 == 0;
        games.add(
          _game(
            id: 't$i',
            igdbId: i,
            title: 'Train $i',
            genres: [isRpg ? 'RPG' : 'Shooter'],
            rating: isRpg ? (8.5 + (i % 3) * 0.4) : (6.0 + (i % 3) * 0.3),
            minutes: isRpg ? 2400 : 480,
          ),
        );
        metas[i] = _meta(
          igdbId: i,
          genres: [isRpg ? 'RPG' : 'Shooter'],
          themes: [isRpg ? 'Fantasy' : 'Sci-fi'],
          perspectives: [isRpg ? 'Third person' : 'First person'],
        );
        rankings['igdb_$i'] = GameRankingData(
          canonicalKey: 'igdb_$i',
          eloRating: isRpg ? 1320.0 + i : 1120.0 - i,
          comparisonCount: 4,
        );
      }

      // 3 distinct backlog candidates
      games.add(_game(id: 'b1', igdbId: 201, title: 'Epic RPG', genres: ['RPG'], status: GameStatus.backlog, minutes: 0));
      games.add(_game(id: 'b2', igdbId: 202, title: 'Action Indie', genres: ['Action'], status: GameStatus.backlog, minutes: 0));
      games.add(_game(id: 'b3', igdbId: 203, title: 'Wild Puzzle', genres: ['Puzzle'], status: GameStatus.backlog, minutes: 0));
      metas[201] = _meta(igdbId: 201, genres: ['RPG'], themes: ['Fantasy'], perspectives: ['Third person']);
      metas[202] = _meta(igdbId: 202, genres: ['Action'], themes: ['Comedy'], perspectives: ['Isometric']);
      metas[203] = _meta(igdbId: 203, genres: ['Puzzle'], themes: ['Mystery'], perspectives: ['Side view']);

      final sw = Stopwatch()..start();
      final out = LycorisNetEngine.trainAndRecommend(
        games: games,
        metadataByIgdbId: metas,
        rankingDataMap: rankings,
      );
      sw.stop();

      expect(out.modelState.stage, 3);
      expect(out.recommendations.length, 3);
      expect(out.recommendations[0].verdict, LycorisNetVerdict.strongPick);
      expect(out.recommendations[0].game.id, 'b1');
      expect(out.recommendations[1].verdict, LycorisNetVerdict.alternate);
      expect(out.recommendations[2].verdict, LycorisNetVerdict.alternate);
      expect(out.recommendations[0].estimatedHours, greaterThan(15.0));
      expect(out.recommendations[0].estimatedBucket, isNotNull);
      expect(out.modelState.latestMetrics, isNotNull);
      expect(out.modelState.latestMetrics!.looWithinHalfPct, greaterThanOrEqualTo(50.0));
      expect(sw.elapsedMilliseconds, lessThan(500));
    });

    test('bucketForHours maps cleanly into 5 PlaytimeBucket tiers', () {
      expect(LycorisNetEngine.bucketForHours(2.5), PlaytimeBucket.biteSized);
      expect(LycorisNetEngine.bucketForHours(12.0), PlaytimeBucket.shortCampaign);
      expect(LycorisNetEngine.bucketForHours(35.0), PlaytimeBucket.deepDive);
      expect(LycorisNetEngine.bucketForHours(70.0), PlaytimeBucket.epicOdyssey);
      expect(LycorisNetEngine.bucketForHours(120.0), PlaytimeBucket.endlessVoid);
    });
  });

  group('LycorisNetRepository & Notifier Integration Tests', () {
    late Directory tempDir;
    late Box<dynamic> box;
    late LycorisNetRepository repo;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('hive_lycorisnet_test_');
      Hive.init(tempDir.path);
      box = await Hive.openBox<dynamic>('test_lycoris_net_box');
      repo = LycorisNetRepository(box);
    });

    tearDown(() async {
      await box.close();
      await Hive.deleteBoxFromDisk('test_lycoris_net_box');
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    test('exportSyncPayload and mergeSyncPayload roundtrip with LWW', () async {
      await repo.saveDimensionRatings(
        DimensionRatings(
          canonicalKey: 'igdb_42',
          scores: {'story': 10, 'audio': 9},
          updatedAt: DateTime.utc(2026, 6, 1),
        ),
      );
      await repo.saveMetadataBatch([
        _meta(igdbId: 42, genres: ['RPG'], themes: ['Sci-fi']),
      ]);

      final exported = repo.exportSyncPayload();
      await box.clear();
      await repo.mergeSyncPayload(exported);

      expect(repo.loadAllDimensionRatings()['igdb_42']?.scores['story'], 10);
      expect(repo.loadAllMetadata()[42]?.themes, contains('Sci-fi'));
    });

    test('Freezes pre-play prediction on playing and grades out-of-sample on completion', () async {
      final rated = _game(id: 'r1', igdbId: 1, title: 'Hit', genres: ['RPG'], rating: 9.0);
      final backlog = _game(id: 'b1', igdbId: 2, title: 'Target', genres: ['RPG'], status: GameStatus.backlog, minutes: 0);

      final notifier = LycorisNetNotifier(
        repository: repo,
        igdbService: IGDBService(workerProxyUrl: 'http://invalid.local'),
        initialGames: [rated, backlog],
        initialRankings: const {},
        primaryCurrency: 'USD',
        exchangeRates: null,
      );

      final playing = backlog.copyWith(status: GameStatus.playing, totalMinutesPlayed: 120);
      notifier.onLibraryChanged([rated, backlog], [rated, playing]);
      expect(notifier.state.modelState.frozenPredictions.containsKey('b1'), isTrue);
      expect(notifier.state.modelState.frozenPredictions['b1']!.isGraded, isFalse);

      final completed = playing.copyWith(
        status: GameStatus.completed,
        personalRating: 8.5,
        totalMinutesPlayed: 960,
      );
      notifier.onLibraryChanged([rated, playing], [rated, completed]);

      final graded = notifier.state.modelState.frozenPredictions['b1']!;
      expect(graded.isGraded, isTrue);
      expect(graded.actualRating, 8.5);
      expect(graded.actualHours, closeTo(16.0, 0.01));
      expect(notifier.state.modelState.outOfSampleRawMae, isNotNull);
    });
  });
}

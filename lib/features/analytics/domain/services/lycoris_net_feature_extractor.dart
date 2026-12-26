import 'dart:math' as math;
import '../../../../core/services/exchange_rate_service.dart';
import '../../../../core/utils/currency_helper.dart';
import '../../../tracker/domain/models/game_entry.dart';
import '../../../tracker/domain/models/game_status.dart';
import '../models/lycoris_net_features.dart';

/// Automated, leak-free feature extractor mapping a [GameEntry] + optional
/// [GameFeatureMetadata] into the 6 generalized latent groups (`G_A..G_F`),
/// L2-normalized sparse sub-features, explicit missingness flags, and
/// human-readable attribute labels.
///
/// Zero single-user bias: every tag and group starts completely neutral.
class LycorisNetFeatureExtractor {
  LycorisNetFeatureExtractor._();

  static const List<String> groupKeys = [
    'G_A', // Presentation & Perspective
    'G_B', // Gameplay & Mechanics
    'G_C', // Theme, World & Vibe
    'G_D', // Craft, Consensus & Narrative
    'G_E', // Lineage & Studio Affinity
    'G_F', // Meta, Value & Context
  ];

  static const Map<String, String> groupDisplayNames = {
    'G_A': 'Perspective & Era',
    'G_B': 'Gameplay & Modes',
    'G_C': 'Theme & Atmosphere',
    'G_D': 'Critical & Story Craft',
    'G_E': 'Series & Studio',
    'G_F': 'Value & Library Fit',
  };

  /// Curated high-signal gameplay/structure keywords retained from IGDB.
  /// Any other keyword is ignored so high-cardinality noise cannot overfit.
  static const Set<String> _curatedKeywords = {
    'story-rich',
    'narrative',
    'cinematic',
    'atmospheric',
    'exploration',
    'open world',
    'linear',
    'stealth',
    'roguelike',
    'roguelite',
    'metroidvania',
    'soulslike',
    'souls-like',
    'deckbuilder',
    'card game',
    'visual novel',
    'turn-based',
    'co-op',
    'multiplayer',
    'sandbox',
    'parkour',
    'cyberpunk',
    'sci-fi',
    'horror',
    'survival horror',
    'psychological horror',
    'mystery',
    'comedy',
    'cozy',
    'relaxing',
    'management',
    'farming',
    'crafting',
    'survival',
    'puzzle',
    'rhythm',
    'pixel graphics',
    '2d',
    '3d',
    'choices matter',
    'multiple endings',
    'great soundtrack',
    'live service',
    'gacha',
    'free to play',
  };

  static const Set<String> _liveServiceMarkers = {
    'live service',
    'gacha',
    'mmo',
    'massively multiplayer',
    'massively multiplayer online (mmo)',
    'battle royale',
    'free to play',
  };

  static const Set<String> _narrativeMarkers = {
    'story-rich',
    'narrative',
    'cinematic',
    'choices matter',
    'multiple endings',
    'visual novel',
    'drama',
    'interactive fiction',
  };

  static const Set<String> _perspective3dMarkers = {
    'first person',
    'third person',
    'virtual reality',
  };

  static const Set<String> _perspective2dMarkers = {
    'side view',
    'text',
  };

  /// Matches `CanonicalGame.getCanonicalKey` so rankings, 9-dim ratings, and
  /// LycorisNet share identical entity keys.
  static String canonicalKeyFor(GameEntry game) {
    if (game.igdbId > 0) return 'igdb_${game.igdbId}';
    return 'title_${game.title.trim().toLowerCase()}';
  }

  /// Normalizes a tag key (`"genre:Action RPG"` -> `"genre:action rpg"`).
  static String normalizeTag(String raw) => raw.trim().toLowerCase();

  /// Returns a human-friendly label for any feature key.
  static String prettyFeatureLabel(String key) {
    if (groupDisplayNames.containsKey(key)) return groupDisplayNames[key]!;
    if (key.startsWith('syn:')) {
      final parts = key.substring(4).split('x');
      if (parts.length == 2) {
        return '${groupDisplayNames[parts[0]] ?? parts[0]} × '
            '${groupDisplayNames[parts[1]] ?? parts[1]}';
      }
      return key.substring(4);
    }
    final colon = key.indexOf(':');
    if (colon < 0) return key;
    final prefix = key.substring(0, colon);
    final value = key.substring(colon + 1);
    final titled = value
        .split(' ')
        .where((w) => w.isNotEmpty)
        .map((w) => '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');
    switch (prefix) {
      case 'genre':
        return titled;
      case 'theme':
        return '$titled Theme';
      case 'persp':
        return titled;
      case 'mode':
        return titled;
      case 'kw':
        return titled;
      case 'series':
        return 'Series: $titled';
      case 'dev':
        return 'Studio: $titled';
      case 'cat':
        return titled;
      case 'sf':
        return titled;
      case 'price':
        return '$titled Price';
      case 'era':
        return '$titled Era';
      default:
        return titled;
    }
  }

  /// Returns normalized filterable tags for a game (used for Avoid List &
  /// "Less Like This" feedback).
  static List<String> filterTagsForGame(
    GameEntry game,
    GameFeatureMetadata? meta,
  ) {
    final tags = <String>{};
    for (final g in [...game.genres, ...(meta?.genres ?? const [])]) {
      final n = normalizeTag(g);
      if (n.isNotEmpty) tags.add('genre:$n');
    }
    if (meta != null) {
      for (final t in meta.themes) {
        final n = normalizeTag(t);
        if (n.isNotEmpty) tags.add('theme:$n');
      }
      for (final p in meta.playerPerspectives) {
        final n = normalizeTag(p);
        if (n.isNotEmpty) tags.add('persp:$n');
      }
      for (final m in meta.gameModes) {
        final n = normalizeTag(m);
        if (n.isNotEmpty) tags.add('mode:$n');
      }
      for (final kw in meta.keywords) {
        final n = normalizeTag(kw);
        if (_curatedKeywords.contains(n)) tags.add('kw:$n');
      }
    }
    for (final c in game.customCategories) {
      final n = normalizeTag(c);
      if (n.isNotEmpty) tags.add('cat:$n');
    }
    return tags.toList();
  }

  /// True if the game matches any user-configured avoid tag.
  static bool matchesAvoidList(
    GameEntry game,
    GameFeatureMetadata? meta,
    Set<String> avoidTags,
  ) {
    if (avoidTags.isEmpty) return false;
    final tags = filterTagsForGame(game, meta);
    for (final tag in tags) {
      if (avoidTags.contains(tag)) return true;
      final valueOnly = tag.contains(':') ? tag.substring(tag.indexOf(':') + 1) : tag;
      if (avoidTags.contains(valueOnly)) return true;
    }
    return false;
  }

  /// Detects if a game appears to be an ongoing live-service / endless game.
  static bool isLiveServiceLike(GameEntry game, GameFeatureMetadata? meta) {
    for (final g in [...game.genres, ...(meta?.genres ?? const [])]) {
      if (_liveServiceMarkers.contains(normalizeTag(g))) return true;
    }
    if (meta != null) {
      for (final m in meta.gameModes) {
        if (_liveServiceMarkers.contains(normalizeTag(m))) return true;
      }
      for (final kw in meta.keywords) {
        if (_liveServiceMarkers.contains(normalizeTag(kw))) return true;
      }
    }
    for (final cat in game.customCategories) {
      final n = normalizeTag(cat);
      if (n.contains('gacha') || n.contains('live') || n.contains('daily')) {
        return true;
      }
    }
    return false;
  }

  static double priceInUsd(GameEntry game, ExchangeRates? exchangeRates) {
    return CurrencyHelper.convert(
      amount: game.totalSpent,
      fromCurrency: game.currency,
      toCurrency: 'USD',
      rates: exchangeRates,
    );
  }

  static String _priceBucket(double usd) {
    if (usd <= 0.01) return 'free';
    if (usd <= 15.0) return 'budget';
    if (usd <= 40.0) return 'mid';
    return 'aaa';
  }

  static String? _eraBucket(int? year) {
    if (year == null || year < 1970) return null;
    if (year < 2005) return 'retro';
    if (year < 2015) return 'classic';
    if (year < 2021) return 'modern';
    return 'recent';
  }

  /// Builds raw sparse features + explicit missingness indicators for a single game.
  static ExtractedGameFeatures extract({
    required GameEntry game,
    GameFeatureMetadata? metadata,
    ExchangeRates? exchangeRates,
    required DateTime now,
    Map<String, int> activePlayingGenreCounts = const {},
    int activeLiveServiceCount = 0,
  }) {
    final sparse = <String, double>{};
    final displayLabels = <String, String>{};
    final hasMeta = metadata != null;

    void addGroup(String prefix, Iterable<String> values, double weight) {
      final cleaned = <String>[];
      final seen = <String>{};
      for (final raw in values) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty) continue;
        final key = trimmed.toLowerCase();
        if (seen.add(key)) {
          cleaned.add(key);
          displayLabels.putIfAbsent('$prefix:$key', () => trimmed);
        }
      }
      if (cleaned.isEmpty) return;
      final norm = weight / math.sqrt(cleaned.length);
      for (final key in cleaned) {
        sparse['$prefix:$key'] = norm;
      }
    }

    // Combined genres (never drop existing GameEntry.genres)
    final allGenres = <String>{
      ...game.genres,
      ...(metadata?.genres ?? const []),
    };
    addGroup('genre', allGenres, 1.0);

    // Custom categories
    addGroup('cat', game.customCategories, 0.75);

    // IGDB extended attributes (missing-safe)
    double narrativeSignal = 0.0;
    double embodiedSignal = 0.5;
    if (metadata != null) {
      addGroup('theme', metadata.themes, 0.85);
      addGroup('persp', metadata.playerPerspectives, 0.70);
      addGroup('mode', metadata.gameModes, 0.60);

      final filteredKeywords = metadata.keywords
          .where((kw) => _curatedKeywords.contains(normalizeTag(kw)))
          .toList();
      addGroup('kw', filteredKeywords, 0.65);

      if (metadata.collectionName != null &&
          metadata.collectionName!.trim().isNotEmpty) {
        final colKey = normalizeTag(metadata.collectionName!);
        sparse['series:$colKey'] = 0.90;
        displayLabels['series:$colKey'] = metadata.collectionName!.trim();
      }

      addGroup('dev', metadata.developers, 0.60);

      final era = _eraBucket(metadata.releaseYear);
      if (era != null) {
        sparse['era:$era'] = 0.45;
      }

      // Compute soft narrative & embodiment structural cues (neutral prior when absent)
      int narHits = 0;
      for (final kw in metadata.keywords) {
        if (_narrativeMarkers.contains(normalizeTag(kw))) narHits++;
      }
      for (final t in metadata.themes) {
        if (_narrativeMarkers.contains(normalizeTag(t))) narHits++;
      }
      narrativeSignal = (narHits / 3.0).clamp(0.0, 1.0);

      bool has3d = false;
      bool has2d = false;
      for (final p in metadata.playerPerspectives) {
        final n = normalizeTag(p);
        if (_perspective3dMarkers.contains(n)) has3d = true;
        if (_perspective2dMarkers.contains(n)) has2d = true;
      }
      for (final kw in metadata.keywords) {
        final n = normalizeTag(kw);
        if (n == '3d') has3d = true;
        if (n == '2d' || n == 'pixel graphics') has2d = true;
      }
      if (has3d && !has2d) {
        embodiedSignal = 0.9;
      } else if (has2d && !has3d) {
        embodiedSignal = 0.15;
      }
    }

    // Storefront & USD-normalized price tier
    sparse['sf:${game.storefront.name}'] = 0.35;
    final usd = priceInUsd(game, exchangeRates);
    final priceTier = _priceBucket(usd);
    sparse['price:$priceTier'] = 0.40;

    // Explicit missingness & consensus signals (centered around 0)
    final hasRating = metadata?.hasRating ?? false;
    final consensusCentered =
        hasRating ? ((metadata!.consensusScore01 - 0.68) * 2.5) : 0.0;
    final popularityNorm = (metadata?.totalRatingCount ?? 0) > 0
        ? (math.log(1 + metadata!.totalRatingCount!) / math.log(1 + 500))
            .clamp(0.0, 1.0)
        : 0.0;

    // Soft context signals (computed at scoring time; zero during training)
    final liveService = isLiveServiceLike(game, metadata);
    final liveCollision =
        (liveService && activeLiveServiceCount >= 2) ? 1.0 : 0.0;

    int sameGenrePlaying = 0;
    for (final g in allGenres) {
      final count = activePlayingGenreCounts[normalizeTag(g)] ?? 0;
      if (count > sameGenrePlaying) sameGenrePlaying = count;
    }
    final genreFatigue =
        sameGenrePlaying >= 2 ? ((sameGenrePlaying - 1) / 2.0).clamp(0.0, 1.0) : 0.0;

    final backlogMonths = game.status == GameStatus.backlog
        ? (now.difference(game.addedAt).inDays / 30.0).clamp(0.0, 36.0)
        : 0.0;

    // Structural raw vector for the Clock (playtime) Head
    final clockFeatures = <String, double>{
      for (final entry in sparse.entries)
        if (entry.key.startsWith('genre:') ||
            entry.key.startsWith('mode:') ||
            entry.key.startsWith('kw:') ||
            entry.key.startsWith('price:') ||
            entry.key.startsWith('theme:'))
          entry.key: entry.value,
      'clock:popularity': popularityNorm,
      'clock:liveService': liveService ? 1.0 : 0.0,
      'clock:hasMeta': hasMeta ? 1.0 : 0.0,
    };

    return ExtractedGameFeatures(
      game: game,
      canonicalKey: canonicalKeyFor(game),
      metadata: metadata,
      sparse: sparse,
      clockFeatures: clockFeatures,
      displayLabels: displayLabels,
      hasIgdbMeta: hasMeta,
      hasIgdbRating: hasRating,
      consensusCentered: consensusCentered,
      popularityNorm: popularityNorm,
      narrativeSignal: narrativeSignal,
      embodiedSignal: embodiedSignal,
      priceUsd: usd,
      isLiveService: liveService,
      liveCollisionSignal: liveCollision,
      genreFatigueSignal: genreFatigue,
      backlogAgeMonths: backlogMonths,
    );
  }

  /// Computes the 6 pooled latent group scalars (`G_A..G_F`) for a game using
  /// **fold-local** shrunk tag affinities (`tagMeans`), guaranteeing zero data
  /// leakage during LOO-CV!
  static List<double> computeGroupScalars(
    ExtractedGameFeatures f,
    Map<String, double> tagAffinities,
  ) {
    double poolPrefix(List<String> prefixes) {
      double sum = 0.0;
      int count = 0;
      f.sparse.forEach((k, v) {
        for (final p in prefixes) {
          if (k.startsWith(p)) {
            final aff = tagAffinities[k];
            if (aff != null) {
              sum += aff * v.abs();
              count++;
            }
            break;
          }
        }
      });
      return count > 0 ? (sum / math.sqrt(count)) : 0.0;
    }

    final gA = poolPrefix(['persp:', 'era:']) +
        (f.hasIgdbMeta ? (f.embodiedSignal - 0.5) * 0.25 * (tagAffinities['_emb_corr'] ?? 0.0) : 0.0);
    final gB = poolPrefix(['genre:', 'mode:', 'kw:']);
    final gC = poolPrefix(['theme:']);
    final gD = f.consensusCentered +
        (f.narrativeSignal * (tagAffinities['_nar_corr'] ?? 0.0));
    final gE = poolPrefix(['series:', 'dev:']);
    final gF = poolPrefix(['price:', 'sf:', 'cat:']);

    return [gA, gB, gC, gD, gE, gF];
  }
}

class ExtractedGameFeatures {
  final GameEntry game;
  final String canonicalKey;
  final GameFeatureMetadata? metadata;
  final Map<String, double> sparse;
  final Map<String, double> clockFeatures;
  final Map<String, String> displayLabels;
  final bool hasIgdbMeta;
  final bool hasIgdbRating;
  final double consensusCentered;
  final double popularityNorm;
  final double narrativeSignal;
  final double embodiedSignal;
  final double priceUsd;
  final bool isLiveService;
  final double liveCollisionSignal;
  final double genreFatigueSignal;
  final double backlogAgeMonths;

  const ExtractedGameFeatures({
    required this.game,
    required this.canonicalKey,
    this.metadata,
    required this.sparse,
    required this.clockFeatures,
    required this.displayLabels,
    required this.hasIgdbMeta,
    required this.hasIgdbRating,
    required this.consensusCentered,
    required this.popularityNorm,
    required this.narrativeSignal,
    required this.embodiedSignal,
    required this.priceUsd,
    required this.isLiveService,
    required this.liveCollisionSignal,
    required this.genreFatigueSignal,
    required this.backlogAgeMonths,
  });
}

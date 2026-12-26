import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../domain/models/lycoris_net_features.dart';
import '../domain/models/lycoris_net_model_state.dart';

/// Persistent local repository for LycorisNet state, enriched IGDB metadata,
/// 9-dimension `HelpMeRateSheet` ratings, and sync payload merging.
///
/// Uses a dedicated untyped JSON Hive box (`lycoris_net`) to remain 100%
/// additive with zero binary `TypeAdapter` schema migrations.
class LycorisNetRepository {
  final Box<dynamic>? _box;

  static const String keyModelState = 'model_state';
  static const String keyMetadataMap = 'igdb_feature_metadata';
  static const String keyDimensionRatings = 'dimension_ratings';
  static const String keyLastBackfillAt = 'last_backfill_at';

  LycorisNetRepository(this._box);

  ValueListenable<Box<dynamic>>? listenable() => _box?.listenable();

  // --- Model State ---

  LycorisNetModelState loadModelState() {
    final box = _box;
    if (box == null || !box.isOpen) return LycorisNetModelState.empty;
    try {
      final raw = box.get(keyModelState);
      if (raw is String && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return LycorisNetModelState.fromJson(decoded);
        }
      } else if (raw is Map) {
        return LycorisNetModelState.fromJson(raw);
      }
    } catch (e) {
      debugPrint('[LycorisNetRepository] Failed to load model state: $e');
    }
    return LycorisNetModelState.empty;
  }

  Future<void> saveModelState(LycorisNetModelState state) async {
    final box = _box;
    if (box == null || !box.isOpen) return;
    try {
      await box.put(keyModelState, jsonEncode(state.toJson()));
    } catch (e) {
      debugPrint('[LycorisNetRepository] Failed to save model state: $e');
    }
  }

  // --- Extended IGDB Metadata ---

  Map<int, GameFeatureMetadata> loadAllMetadata() {
    final box = _box;
    if (box == null || !box.isOpen) return <int, GameFeatureMetadata>{};
    final result = <int, GameFeatureMetadata>{};
    try {
      final raw = box.get(keyMetadataMap);
      final Map<dynamic, dynamic>? decoded;
      if (raw is String && raw.isNotEmpty) {
        decoded = jsonDecode(raw) as Map<dynamic, dynamic>?;
      } else if (raw is Map) {
        decoded = raw;
      } else {
        decoded = null;
      }
      if (decoded != null) {
        decoded.forEach((k, v) {
          final id = int.tryParse(k.toString());
          if (id != null && v is Map) {
            result[id] = GameFeatureMetadata.fromJson(v);
          }
        });
      }
    } catch (e) {
      debugPrint('[LycorisNetRepository] Failed to load feature metadata: $e');
    }
    return result;
  }

  Future<void> saveMetadataBatch(List<GameFeatureMetadata> batch) async {
    if (batch.isEmpty) return;
    final current = loadAllMetadata();
    for (final item in batch) {
      if (item.igdbId > 0) {
        current[item.igdbId] = item;
      }
    }
    await _writeMetadataMap(current);
  }

  Future<void> _writeMetadataMap(Map<int, GameFeatureMetadata> map) async {
    final box = _box;
    if (box == null || !box.isOpen) return;
    try {
      final encoded = map.map((k, v) => MapEntry(k.toString(), v.toJson()));
      await box.put(keyMetadataMap, jsonEncode(encoded));
    } catch (e) {
      debugPrint('[LycorisNetRepository] Failed to save feature metadata: $e');
    }
  }

  // --- 9-Dimension Ratings (`HelpMeRateSheet`) ---

  Map<String, DimensionRatings> loadAllDimensionRatings() {
    final box = _box;
    if (box == null || !box.isOpen) return <String, DimensionRatings>{};
    final result = <String, DimensionRatings>{};
    try {
      final raw = box.get(keyDimensionRatings);
      final Map<dynamic, dynamic>? decoded;
      if (raw is String && raw.isNotEmpty) {
        decoded = jsonDecode(raw) as Map<dynamic, dynamic>?;
      } else if (raw is Map) {
        decoded = raw;
      } else {
        decoded = null;
      }
      if (decoded != null) {
        decoded.forEach((k, v) {
          if (v is Map) {
            result[k.toString()] = DimensionRatings.fromJson(v);
          }
        });
      }
    } catch (e) {
      debugPrint('[LycorisNetRepository] Failed to load dimension ratings: $e');
    }
    return result;
  }

  Future<void> saveDimensionRatings(DimensionRatings entry) async {
    if (entry.canonicalKey.isEmpty || entry.scores.isEmpty) return;
    final current = loadAllDimensionRatings();
    current[entry.canonicalKey] = entry;
    await _writeDimensionRatings(current);
  }

  Future<void> _writeDimensionRatings(Map<String, DimensionRatings> map) async {
    final box = _box;
    if (box == null || !box.isOpen) return;
    try {
      final encoded = map.map((k, v) => MapEntry(k, v.toJson()));
      await box.put(keyDimensionRatings, jsonEncode(encoded));
    } catch (e) {
      debugPrint('[LycorisNetRepository] Failed to save dimension ratings: $e');
    }
  }

  DateTime? get lastBackfillAt {
    final box = _box;
    if (box == null || !box.isOpen) return null;
    final millis = box.get(keyLastBackfillAt);
    return millis is int ? DateTime.fromMillisecondsSinceEpoch(millis) : null;
  }

  Future<void> setLastBackfillAt(DateTime dt) async {
    final box = _box;
    if (box == null || !box.isOpen) return;
    await box.put(keyLastBackfillAt, dt.millisecondsSinceEpoch);
  }

  // --- Sync & Backup Export / Merge ---

  /// Exports LycorisNet state, 9-dim ratings, and metadata for Drive/offline backup.
  Map<String, dynamic> exportSyncPayload() {
    return {
      'modelState': loadModelState().toJson(),
      'dimensionRatings': loadAllDimensionRatings()
          .map((k, v) => MapEntry(k, v.toJson())),
      'featureMetadata':
          loadAllMetadata().map((k, v) => MapEntry(k.toString(), v.toJson())),
    };
  }

  /// Merges a synced `lycorisNet` JSON section using Last-Write-Wins semantics.
  Future<void> mergeSyncPayload(Map<dynamic, dynamic> raw) async {
    try {
      // 1. Merge 9-dimension ratings (LWW by updatedAt)
      if (raw['dimensionRatings'] is Map) {
        final local = loadAllDimensionRatings();
        bool changed = false;
        (raw['dimensionRatings'] as Map).forEach((k, v) {
          if (v is Map) {
            final remote = DimensionRatings.fromJson(v);
            final existing = local[k.toString()];
            if (existing == null ||
                remote.updatedAt.isAfter(existing.updatedAt)) {
              local[k.toString()] = remote;
              changed = true;
            }
          }
        });
        if (changed) await _writeDimensionRatings(local);
      }

      // 2. Merge IGDB feature metadata (LWW by fetchedAt)
      if (raw['featureMetadata'] is Map) {
        final local = loadAllMetadata();
        bool changed = false;
        (raw['featureMetadata'] as Map).forEach((k, v) {
          final id = int.tryParse(k.toString());
          if (id != null && v is Map) {
            final remote = GameFeatureMetadata.fromJson(v);
            final existing = local[id];
            if (existing == null ||
                remote.fetchedAt.isAfter(existing.fetchedAt)) {
              local[id] = remote;
              changed = true;
            }
          }
        });
        if (changed) await _writeMetadataMap(local);
      }

      // 3. Merge model state (prefer newer lastTrainedAt, union frozen predictions & avoid tags)
      if (raw['modelState'] is Map) {
        final remote = LycorisNetModelState.fromJson(raw['modelState'] as Map);
        final local = loadModelState();

        final mergedFrozen = Map<String, FrozenPrediction>.from(local.frozenPredictions);
        remote.frozenPredictions.forEach((k, rPred) {
          final lPred = mergedFrozen[k];
          if (lPred == null ||
              (rPred.isGraded && !lPred.isGraded) ||
              (rPred.gradedAt != null &&
                  lPred.gradedAt != null &&
                  rPred.gradedAt!.isAfter(lPred.gradedAt!))) {
            mergedFrozen[k] = rPred;
          }
        });

        final mergedAvoid = <String>{...local.avoidTags, ...remote.avoidTags}.toList();

        final remoteNewer = remote.lastTrainedAt != null &&
            (local.lastTrainedAt == null ||
                remote.lastTrainedAt!.isAfter(local.lastTrainedAt!));
        final base = remoteNewer ? remote : local;

        await saveModelState(
          base.copyWith(
            frozenPredictions: mergedFrozen,
            avoidTags: mergedAvoid,
          ),
        );
      }
    } catch (e) {
      debugPrint('[LycorisNetRepository] Failed to merge sync payload: $e');
    }
  }

  /// Clears learned state & feedback while preserving cached IGDB metadata.
  Future<void> resetModelState() async {
    await saveModelState(LycorisNetModelState.empty);
  }
}

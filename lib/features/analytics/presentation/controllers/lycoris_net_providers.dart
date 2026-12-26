import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../../../core/storage/hive_registrar.dart';
import '../../data/lycoris_net_repository.dart';

/// Shared provider for LycorisNet local persistence (model state, 9-dim ratings,
/// extended IGDB feature metadata).
final lycorisNetRepositoryProvider = Provider<LycorisNetRepository>((ref) {
  final box = Hive.isBoxOpen(HiveRegistrar.lycorisNetBoxName)
      ? HiveRegistrar.lycorisNetBox
      : null;
  return LycorisNetRepository(box);
});

import '../../../../core/services/exchange_rate_service.dart';
import '../../../tracker/domain/models/game_entry.dart';
import '../models/backlog_recommendation.dart';
import 'lycoris_net_engine.dart';

/// Backward-compatible facade over [LycorisNetEngine] for callers/tests
/// requesting a single on-demand backlog recommendation.
class BacklogMlRecommender {
  /// Generates the single best backlog recommendation from [games].
  /// Strictly considers ONLY games with [GameStatus.backlog] and NEVER [GameStatus.wishlist].
  static BacklogRecommendation? recommend({
    required List<GameEntry> games,
    String primaryCurrency = 'USD',
    ExchangeRates? exchangeRates,
  }) {
    final output = LycorisNetEngine.trainAndRecommend(
      games: games,
      primaryCurrency: primaryCurrency,
      exchangeRates: exchangeRates,
      advanceEpoch: false,
      respectHeroPin: false,
    );
    return output.primary;
  }
}

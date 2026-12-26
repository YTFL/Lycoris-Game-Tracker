import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../domain/models/lycoris_net_model_state.dart';
import '../controllers/lycoris_net_notifier.dart';

/// Material 3 modal bottom sheet exposing LycorisNet's Epoch telemetry,
/// out-of-sample Gradebook, user-specific learned taste drivers, optional
/// Avoid List filters, and metadata enrichment controls.
class LycorisNetInsightsSheet extends ConsumerStatefulWidget {
  const LycorisNetInsightsSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const LycorisNetInsightsSheet(),
    );
  }

  @override
  ConsumerState<LycorisNetInsightsSheet> createState() =>
      _LycorisNetInsightsSheetState();
}

class _LycorisNetInsightsSheetState
    extends ConsumerState<LycorisNetInsightsSheet> {
  final TextEditingController _avoidController = TextEditingController();

  @override
  void dispose() {
    _avoidController.dispose();
    super.dispose();
  }

  void _submitAvoidTag() {
    final raw = _avoidController.text.trim();
    if (raw.isEmpty) return;
    ref.read(lycorisNetProvider.notifier).addAvoidTag(raw);
    _avoidController.clear();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final viewState = ref.watch(lycorisNetProvider);
    final modelState = viewState.modelState;
    final metrics = modelState.latestMetrics;
    final graded = modelState.gradedPredictions;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.90,
      ),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 12),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: colorScheme.outlineVariant.withAlpha(120),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colorScheme.primary.withAlpha(28),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.psychology_rounded,
                    color: colorScheme.primary,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'LycorisNet Insights',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.3,
                        ),
                      ),
                      Text(
                        metrics?.stageLabel ?? 'Cold Start Prior',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
              children: [
                // 1. Model Accuracy & Health
                _buildMetricsCard(context, modelState, metrics),
                const SizedBox(height: 14),

                // 2. Learned Taste Drivers
                if (metrics != null &&
                    (metrics.topPositiveDrivers.isNotEmpty ||
                        metrics.topNegativeDrivers.isNotEmpty)) ...[
                  _buildDriversCard(context, metrics),
                  const SizedBox(height: 14),
                ],

                // 4. Out-of-Sample Gradebook
                if (graded.isNotEmpty) ...[
                  _buildGradebookCard(context, modelState, graded),
                  const SizedBox(height: 14),
                ],

                // 5. Optional User Avoid List
                _buildAvoidListCard(context, modelState.avoidTags),
                const SizedBox(height: 16),

                // 6. Reset Learned State
                Align(
                  alignment: Alignment.center,
                  child: TextButton.icon(
                    onPressed: () async {
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('Reset LycorisNet?'),
                          content: const Text(
                            'This clears learned weights, feedback history, and '
                            'snoozes. Your games, ratings, rankings, and cached '
                            'IGDB metadata remain untouched.',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(ctx, false),
                              child: const Text('Cancel'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text('Reset'),
                            ),
                          ],
                        ),
                      );
                      if (confirmed == true) {
                        await ref
                            .read(lycorisNetProvider.notifier)
                            .resetModel();
                      }
                    },
                    icon: Icon(
                      Icons.restart_alt_rounded,
                      size: 16,
                      color: colorScheme.error,
                    ),
                    label: Text(
                      'Reset Learned Model',
                      style: TextStyle(
                        color: colorScheme.error,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricsCard(
    BuildContext context,
    LycorisNetModelState modelState,
    EpochMetrics? metrics,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'SELF-IMPROVEMENT METRICS',
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: colorScheme.primary,
                  letterSpacing: 0.6,
                ),
              ),
              const Spacer(),
              if (metrics?.guardTriggered == true)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: colorScheme.tertiary.withAlpha(35),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'Guard active',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: colorScheme.tertiary,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (metrics == null || metrics.trainingCount == 0)
            Text(
              'Rate or finish games to unlock personalized LOO-CV validation '
              'and continuous Epoch improvements.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            )
          else
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                _metricPill(
                  context,
                  'Training N',
                  '${metrics.trainingCount}',
                  '${metrics.ratedCount} rated',
                ),
                _metricPill(
                  context,
                  'LOO MAE',
                  '±${metrics.looRawMae.toStringAsFixed(2)}',
                  'raw error',
                ),
                _metricPill(
                  context,
                  'Within ±0.5',
                  '${metrics.looWithinHalfPct.toStringAsFixed(0)}%',
                  '${metrics.looExactHitPct.toStringAsFixed(0)}% exact',
                ),
                _metricPill(
                  context,
                  'Ridge λ',
                  metrics.lambda.toStringAsFixed(2),
                  'auto-tuned',
                ),
                if (metrics.spearmanRankCorr != null)
                  _metricPill(
                    context,
                    'Rank Corr',
                    metrics.spearmanRankCorr!.toStringAsFixed(2),
                    'Spearman',
                  ),
                if (modelState.outOfSampleRawMae != null)
                  _metricPill(
                    context,
                    'Pre-Play MAE',
                    '±${modelState.outOfSampleRawMae!.toStringAsFixed(2)}',
                    '${modelState.gradedPredictions.length} graded',
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _metricPill(
    BuildContext context,
    String label,
    String value,
    String sub,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      width: 102,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w900,
              color: colorScheme.onSurface,
            ),
          ),
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 9.5,
              color: colorScheme.onSurfaceVariant.withAlpha(190),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDriversCard(BuildContext context, EpochMetrics metrics) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    double maxAbs = 0.25;
    for (final v in [
      ...metrics.topPositiveDrivers.values,
      ...metrics.topNegativeDrivers.values,
    ]) {
      if (v.abs() > maxAbs) maxAbs = v.abs();
    }

    Widget barRow(String label, double weight, Color color) {
      final ratio = (weight.abs() / maxAbs).clamp(0.08, 1.0);
      final sign = weight >= 0 ? '+' : '';
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: colorScheme.onSurface,
                    ),
                  ),
                ),
                Text(
                  '$sign${weight.toStringAsFixed(2)}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: color,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 3),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 5,
                backgroundColor: colorScheme.surfaceContainerHighest,
                valueColor: AlwaysStoppedAnimation(color),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'YOUR LEARNED TASTE DRIVERS',
            style: theme.textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: colorScheme.primary,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(height: 10),
          if (metrics.topPositiveDrivers.isNotEmpty) ...[
            Text(
              'Boosts your score',
              style: theme.textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            ...metrics.topPositiveDrivers.entries.map(
              (e) => barRow(e.key, e.value, colorScheme.secondary),
            ),
          ],
          if (metrics.topNegativeDrivers.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Soft aversions learned from low ratings & drops',
              style: theme.textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            ...metrics.topNegativeDrivers.entries.map(
              (e) => barRow(e.key, e.value, colorScheme.error),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildGradebookCard(
    BuildContext context,
    LycorisNetModelState modelState,
    List<dynamic> graded,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'OUT-OF-SAMPLE GRADEBOOK',
            style: theme.textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: colorScheme.primary,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(height: 8),
          ...graded.take(5).map((p) {
            final err = (p.snappedError as double?) ?? 0.0;
            final hit = err.abs() <= 0.5 + 1e-6;
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      p.title as String,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    'Pred ${p.predictedSnapped.toStringAsFixed(1)} → Actual ${p.actualRating!.toStringAsFixed(1)}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    hit ? Icons.check_circle_rounded : Icons.info_outline_rounded,
                    size: 14,
                    color: hit ? colorScheme.secondary : colorScheme.error,
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildAvoidListCard(BuildContext context, List<String> avoidTags) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'OPTIONAL EXCLUDE TAGS',
            style: theme.textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: colorScheme.primary,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Empty by default. Add any genre, theme, or keyword you never want '
            'recommended.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
              fontSize: 11,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _avoidController,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submitAvoidTag(),
                  style: const TextStyle(fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'e.g. roguelite, visual novel, horror',
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    filled: true,
                    fillColor: colorScheme.surfaceContainerHigh,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                onPressed: _submitAvoidTag,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                ),
                child: const Text(
                  'Add',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          if (avoidTags.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: avoidTags.map((tag) {
                return InputChip(
                  label: Text(tag, style: const TextStyle(fontSize: 11.5)),
                  onDeleted: () =>
                      ref.read(lycorisNetProvider.notifier).removeAvoidTag(tag),
                  deleteIconColor: colorScheme.onSurfaceVariant,
                  backgroundColor: colorScheme.surfaceContainerHigh,
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }
}

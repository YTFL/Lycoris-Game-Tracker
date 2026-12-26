import 'dart:math' as math;

/// Minimal, zero-dependency pure-Dart linear algebra helpers for LycorisNet
/// closed-form weighted Ridge regression, exact Cholesky solving, predictive
/// variance (`x^T C x`), Hat-matrix LOO-CV, and Spearman rank correlation.
class LycorisNetLinalg {
  LycorisNetLinalg._();

  /// Dot product of two equal-length vectors.
  static double dot(List<double> a, List<double> b) {
    double sum = 0.0;
    final len = math.min(a.length, b.length);
    for (int i = 0; i < len; i++) {
      sum += a[i] * b[i];
    }
    return sum;
  }

  /// Quadratic form `x^T M x` for a square matrix `M` (`d x d`).
  static double quadraticForm(List<double> x, List<List<double>> m) {
    final d = x.length;
    double total = 0.0;
    for (int i = 0; i < d; i++) {
      final xi = x[i];
      if (xi == 0.0) continue;
      final row = m[i];
      double rowSum = 0.0;
      for (int j = 0; j < d; j++) {
        final xj = x[j];
        if (xj != 0.0) {
          rowSum += row[j] * xj;
        }
      }
      total += xi * rowSum;
    }
    return total;
  }

  /// Computes lower-triangular Cholesky factor `L` such that `A = L L^T`.
  /// Adds tiny diagonal jitter automatically if floating-point rounding causes
  /// a near-zero pivot.
  static List<List<double>>? cholesky(List<List<double>> a) {
    final n = a.length;
    if (n == 0) return const [];

    double jitter = 0.0;
    for (int attempt = 0; attempt < 5; attempt++) {
      final l = List.generate(n, (_) => List<double>.filled(n, 0.0));
      bool ok = true;

      for (int i = 0; i < n; i++) {
        for (int j = 0; j <= i; j++) {
          double sum = a[i][j];
          if (i == j) sum += jitter;
          for (int k = 0; k < j; k++) {
            sum -= l[i][k] * l[j][k];
          }
          if (i == j) {
            if (sum <= 1e-12 || sum.isNaN || sum.isInfinite) {
              ok = false;
              break;
            }
            l[i][j] = math.sqrt(sum);
          } else {
            l[i][j] = sum / l[j][j];
          }
        }
        if (!ok) break;
      }

      if (ok) return l;
      jitter = jitter == 0.0 ? 1e-6 : jitter * 10.0;
    }
    return null;
  }

  /// Solves `L L^T x = b` given lower-triangular Cholesky factor `L`.
  static List<double> solveWithCholesky(List<List<double>> l, List<double> b) {
    final n = l.length;
    final y = List<double>.filled(n, 0.0);
    for (int i = 0; i < n; i++) {
      double sum = b[i];
      for (int k = 0; k < i; k++) {
        sum -= l[i][k] * y[k];
      }
      y[i] = sum / l[i][i];
    }

    final x = List<double>.filled(n, 0.0);
    for (int i = n - 1; i >= 0; i--) {
      double sum = y[i];
      for (int k = i + 1; k < n; k++) {
        sum -= l[k][i] * x[k];
      }
      x[i] = sum / l[i][i];
    }
    return x;
  }

  /// Inverts a symmetric positive-definite matrix using its Cholesky factor `L`.
  static List<List<double>> invertFromCholesky(List<List<double>> l) {
    final n = l.length;
    final inv = List.generate(n, (_) => List<double>.filled(n, 0.0));
    for (int col = 0; col < n; col++) {
      final e = List<double>.filled(n, 0.0);
      e[col] = 1.0;
      final sol = solveWithCholesky(l, e);
      for (int row = 0; row < n; row++) {
        inv[row][col] = sol[row];
      }
    }
    return inv;
  }

  /// Solves `(X^T W X + diag(lambda)) theta = X^T W y + diag(lambda) * prior`.
  /// Returns solved weights `theta` and inverse precision matrix `C`.
  static RidgeSolution solveWeightedRidge({
    required List<List<double>> x,
    required List<double> y,
    required List<double> sampleWeights,
    required List<double> lambdas,
    List<double>? prior,
  }) {
    final n = x.length;
    final d = n > 0 ? x.first.length : lambdas.length;
    if (d == 0) {
      return const RidgeSolution(
        weights: [],
        precisionInverse: [],
      );
    }

    final a = List.generate(d, (_) => List<double>.filled(d, 0.0));
    final b = List<double>.filled(d, 0.0);

    for (int i = 0; i < d; i++) {
      final lam = lambdas[i];
      a[i][i] = lam;
      if (prior != null) {
        b[i] = lam * prior[i];
      }
    }

    for (int r = 0; r < n; r++) {
      final w = sampleWeights[r];
      final row = x[r];
      final yr = y[r];
      for (int i = 0; i < d; i++) {
        final xi = row[i];
        if (xi == 0.0) continue;
        final wxi = w * xi;
        b[i] += wxi * yr;
        final aRow = a[i];
        for (int j = i; j < d; j++) {
          final xj = row[j];
          if (xj != 0.0) {
            aRow[j] += wxi * xj;
          }
        }
      }
    }

    // Symmetrize lower triangle
    for (int i = 0; i < d; i++) {
      for (int j = 0; j < i; j++) {
        a[i][j] = a[j][i];
      }
    }

    final l = cholesky(a);
    if (l == null) {
      return RidgeSolution(
        weights: List<double>.from(prior ?? List<double>.filled(d, 0.0)),
        precisionInverse: List.generate(
          d,
          (i) => List<double>.generate(
            d,
            (j) => i == j ? 1.0 / math.max(1e-3, lambdas[i]) : 0.0,
          ),
        ),
      );
    }

    final weights = solveWithCholesky(l, b);
    final inv = invertFromCholesky(l);
    return RidgeSolution(weights: weights, precisionInverse: inv);
  }

  /// Computes Spearman rank correlation between [a] and [b].
  /// Returns null when fewer than 3 samples or zero variance.
  static double? spearmanCorrelation(List<double> a, List<double> b) {
    final n = math.min(a.length, b.length);
    if (n < 3) return null;

    final rankA = _averageRanks(a.sublist(0, n));
    final rankB = _averageRanks(b.sublist(0, n));

    double meanA = 0.0;
    double meanB = 0.0;
    for (int i = 0; i < n; i++) {
      meanA += rankA[i];
      meanB += rankB[i];
    }
    meanA /= n;
    meanB /= n;

    double num = 0.0;
    double denA = 0.0;
    double denB = 0.0;
    for (int i = 0; i < n; i++) {
      final da = rankA[i] - meanA;
      final db = rankB[i] - meanB;
      num += da * db;
      denA += da * da;
      denB += db * db;
    }

    final den = math.sqrt(denA * denB);
    if (den <= 1e-12) return null;
    return (num / den).clamp(-1.0, 1.0);
  }

  static List<double> _averageRanks(List<double> values) {
    final idx = List<int>.generate(values.length, (i) => i)
      ..sort((i, j) => values[i].compareTo(values[j]));
    final ranks = List<double>.filled(values.length, 0.0);

    int i = 0;
    while (i < idx.length) {
      int j = i;
      while (j + 1 < idx.length &&
          (values[idx[j + 1]] - values[idx[i]]).abs() < 1e-12) {
        j++;
      }
      final avgRank = (i + j) / 2.0 + 1.0;
      for (int k = i; k <= j; k++) {
        ranks[idx[k]] = avgRank;
      }
      i = j + 1;
    }
    return ranks;
  }
}

class RidgeSolution {
  final List<double> weights;
  final List<List<double>> precisionInverse;

  const RidgeSolution({
    required this.weights,
    required this.precisionInverse,
  });
}

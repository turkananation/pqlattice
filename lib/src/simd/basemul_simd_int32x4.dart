import 'dart:typed_data';

import '../ntt/basemul.dart';
import '../ntt/mlkem_tables.dart';
import '../ntt/ntt_reduce.dart';
import '../poly/poly.dart';

/// `Int32x4` product kernel for ML-KEM pair basemul.
///
/// `Int32x4 *` is exact here: both factors are below `q = 3329`, so every
/// product is below `q^2 < 2^24` and a lane's low 32 bits are the full
/// product. The reduction stays scalar: the Barrett chain needs a 38-bit
/// intermediate and cannot run in 32-bit lanes.
///
/// Selected only for `KernelMode.simd`; the default accelerated path keeps the
/// typed scalar kernel until this one clears the measured adoption gate.
final class BasemulSimdInt32x4 {
  BasemulSimdInt32x4._();

  /// In-place ML-KEM pair basemul, 4 coefficients (2 pairs) per step.
  ///
  /// Falls back to [Basemul.mlKemPairsInPlace] when the storage is not
  /// `Int16List`, so the result is always the scalar residue.
  static void mlKemPairsInPlace(Poly dest, Poly aHat, Poly bHat) {
    if (dest.n != 256 || aHat.n != 256 || bHat.n != 256) {
      throw ArgumentError('length mismatch');
    }
    final a = aHat.coeffs;
    final b = bHat.coeffs;
    final d = dest.coeffs;
    if (a is! Int16List || b is! Int16List || d is! Int16List) {
      Basemul.mlKemPairsInPlace(dest, aHat, bHat);
      return;
    }
    const q = 3329;
    final gammas = mlKemGammas;
    for (var i = 0; i < 256; i += 4) {
      final av = Int32x4(a[i], a[i + 1], a[i + 2], a[i + 3]);
      final bv = Int32x4(b[i], b[i + 1], b[i + 2], b[i + 3]);
      final bs = Int32x4(b[i + 1], b[i], b[i + 3], b[i + 2]);
      final same = av * bv; // a0b0, a1b1, a2b2, a3b3
      final cross = av * bs; // a0b1, a1b0, a2b3, a3b2

      final g0 = gammas[i >> 1];
      final g1 = gammas[(i >> 1) + 1];

      final t0 = mlKemReduceProduct(same.x);
      final t1 = mlKemReduceProduct(mlKemReduceProduct(same.y) * g0);
      d[i] = maskCsub(t0 + t1, q);

      final s1 = mlKemReduceProduct(cross.x) + mlKemReduceProduct(cross.y);
      d[i + 1] = maskCsub(s1, q);

      final t2 = mlKemReduceProduct(same.z);
      final t3 = mlKemReduceProduct(mlKemReduceProduct(same.w) * g1);
      d[i + 2] = maskCsub(t2 + t3, q);

      final s3 = mlKemReduceProduct(cross.z) + mlKemReduceProduct(cross.w);
      d[i + 3] = maskCsub(s3, q);
    }
  }
}

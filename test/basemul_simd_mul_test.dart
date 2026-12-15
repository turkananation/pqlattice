import 'dart:math';

import 'package:pqlattice/pqlattice.dart';
import 'package:pqlattice/src/simd/basemul_simd_int32x4.dart';
import 'package:test/test.dart';

/// Parity for the `Int32x4` product kernel: the vector multiply is exact
/// (products of ML-KEM residues are below q^2 < 2^24), so every lane must
/// match the typed scalar pair kernel exactly.
void main() {
  const ring = RingParams.mlKem;

  List<int> boundary(int seed) {
    return List<int>.generate(ring.n, (i) {
      switch (i % 8) {
        case 0:
          return 0;
        case 1:
          return ring.q - 1;
        case 2:
          return ring.q >> 1;
        case 3:
          return 1;
        default:
          return (seed * 31 + i * 17) % ring.q;
      }
    });
  }

  void check(List<int> av, List<int> bv, String label) {
    final a = Poly.fromCoeffs(ring, av);
    final b = Poly.fromCoeffs(ring, bv);
    final scalar = Poly.zero(ring);
    final vector = Poly.zero(ring);
    Basemul.mlKemPairsInPlace(scalar, a, b);
    BasemulSimdInt32x4.mlKemPairsInPlace(vector, a, b);
    expect(vector.coeffs, scalar.coeffs, reason: label);
  }

  test('vector product matches scalar pair basemul', () {
    final rnd = Random(0x5151);
    for (var t = 0; t < 64; t++) {
      final av = List<int>.generate(ring.n, (_) => rnd.nextInt(ring.q));
      final bv = List<int>.generate(ring.n, (_) => rnd.nextInt(ring.q));
      check(av, bv, 'random t=$t');
    }
    check(boundary(1), boundary(2), 'boundary');
    check(List<int>.filled(ring.n, 0), boundary(3), 'zero lhs');
    check(boundary(4), List<int>.filled(ring.n, 0), 'zero rhs');
  });

  test('forced-simd engine basemul matches the default engine', () {
    final rnd = Random(0xC0DE);
    final av = List<int>.generate(ring.n, (_) => rnd.nextInt(ring.q));
    final bv = List<int>.generate(ring.n, (_) => rnd.nextInt(ring.q));
    final a = Poly.fromCoeffs(ring, av);
    final b = Poly.fromCoeffs(ring, bv);
    final plain = NttEngine(ring);
    final simd = NttEngine(ring, mode: KernelMode.simd);
    final aHat = plain.forward(a);
    final bHat = plain.forward(b);
    expect(simd.basemul(aHat, bHat).coeffs, plain.basemul(aHat, bHat).coeffs);
  });
}

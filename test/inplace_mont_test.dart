import 'dart:math';

import 'package:pqlattice/pqlattice.dart';
import 'package:test/test.dart';

/// In-place APIs match the allocating APIs, and a Montgomery engine matches
/// the default Barrett engine on the plain-residue product.
void main() {
  final rings = <RingParams>[
    RingParams.mlKem,
    RingParams.mlDsa,
    RingParams.fnDsa512,
    RingParams.fnDsa1024,
  ];

  for (final ring in rings) {
    test(
      '${ring.name} in-place matches allocating, Montgomery matches Barrett',
      () {
        final rnd = Random(0x1A17 ^ ring.q ^ ring.n);
        final a = Poly.fromCoeffs(
          ring,
          List<int>.generate(ring.n, (_) => rnd.nextInt(ring.q)),
        );
        final b = Poly.fromCoeffs(
          ring,
          List<int>.generate(ring.n, (_) => rnd.nextInt(ring.q)),
        );
        final barrett = NttEngine(ring);
        final mont = NttEngine(
          ring,
          montgomeryParams: MontgomeryParams.forQ(ring.q),
        );

        final barrettHat = barrett.forward(a);
        final barrettIn = a.clone();
        barrett.forwardInPlace(barrettIn);
        expect(barrettIn.coeffs, barrettHat.coeffs, reason: 'forward');

        final backAlloc = barrett.inverse(barrettHat);
        final backIn = barrettHat.clone();
        barrett.inverseInPlace(backIn);
        expect(backIn.coeffs, backAlloc.coeffs, reason: 'inverse');
        expect(backAlloc.coeffs, a.coeffs, reason: 'round-trip');

        final product = barrett.inverse(
          barrett.basemul(barrett.forward(a), barrett.forward(b)),
        );
        final montProduct = mont.inverse(
          mont.basemul(mont.forward(a), mont.forward(b)),
        );
        expect(
          montProduct.coeffs,
          product.coeffs,
          reason: 'montgomery product',
        );

        final left = a.clone();
        final right = b.clone();
        final dest = Poly.zero(ring);
        barrett.forwardInPlace(left);
        barrett.forwardInPlace(right);
        barrett.basemulInPlace(dest, left, right);
        barrett.inverseInPlace(dest);
        expect(
          dest.coeffs,
          product.coeffs,
          reason: 'barrett in-place pipeline',
        );

        final mLeft = a.clone();
        final mRight = b.clone();
        final mDest = Poly.zero(ring);
        mont.forwardInPlace(mLeft);
        mont.forwardInPlace(mRight);
        mont.basemulInPlace(mDest, mLeft, mRight);
        mont.inverseInPlace(mDest);
        expect(
          mDest.coeffs,
          product.coeffs,
          reason: 'montgomery in-place pipeline',
        );
      },
    );
  }
}

/// Exact 32-bit-word Montgomery reduction for the web integer model.
///
/// `dart2js` bit operations are 32-bit, so the usual single-limb REDC
/// (`(a + m*q) >> 32`) cannot run there: the sum reaches 2^55 for ML-DSA,
/// beyond the exact range of JavaScript doubles. This routine evaluates the
/// same REDC in 16-bit limbs, where every intermediate stays below 2^34 and is
/// exactly representable.
library;

/// `a * R^-1 mod [q]` for `R = 2^32`, exact on `dart2js`.
///
/// [a] must be a non-negative integer below 2^53, [q] below 2^23, and
/// [nPrime] must be `-q^-1 mod 2^32`. The result is the canonical residue in
/// `[0, q)`; it equals the VM single-limb REDC on the same input.
///
/// The computation is split into 16-bit digits:
/// `m = (a mod R) * nPrime mod R` is built from two digit products, and
/// `(a + m*q) / R` is assembled digit-wise with carries. No value exceeds
/// 2^34, so no rounding occurs in the JavaScript number model.
int montgomeryRedc32Web(int a, int q, int nPrime) {
  const two16 = 65536;

  final p0 = a % two16;
  final p1 = (a ~/ two16) % two16;
  final p2 = (a ~/ (two16 * two16)) % two16;
  final p3 = a ~/ (two16 * two16 * two16);

  final n0 = nPrime % two16;
  final n1 = nPrime ~/ two16;
  final t0 = p0 * n0;
  final m0 = t0 % two16;
  final t1 = p0 * n1 + p1 * n0 + t0 ~/ two16;
  final m1 = t1 % two16;

  final q0 = q % two16;
  final q1 = q ~/ two16;
  final l0 = p0 + m0 * q0;
  final l1 = p1 + m0 * q1 + m1 * q0 + l0 ~/ two16;
  final l2 = p2 + m1 * q1 + l1 ~/ two16;
  final l3 = p3 + l2 ~/ two16;

  final u = (l2 % two16) + (l3 % two16) * two16;
  final r = u - q;
  return r + ((r >> 63) & q);
}

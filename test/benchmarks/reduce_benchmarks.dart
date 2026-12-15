/// Modular reduction benchmark suite.
///
/// Measures Barrett reduction vs the `%` reference, and Montgomery
/// `montMul`/`montReduce`, for every ready modulus. All inputs are
/// deterministic fixed-seed products in [0, q^2]; timing excludes setup.
library;

import 'dart:math';

import 'package:pqlattice/pqlattice.dart';

import 'benchmark_harness.dart';

/// Runs all reduce benchmarks and appends results to [out].
List<BenchmarkResult> runReduceBenchmarks({
  required BenchmarkContext ctx,
  required String buildMode,
}) {
  final results = <BenchmarkResult>[];

  final moduli = <(int, String)>[
    (3329, 'mlKem'),
    (12289, 'fnDsa'),
    (8380417, 'mlDsa'),
  ];

  for (final (q, name) in moduli) {
    final barrett = BarrettParams.forQ(q);
    final mont = MontgomeryParams.forQ(q);

    // ── Barrett vs % reference ──
    results.add(_benchReduceBarrett(q, name, barrett, ctx, buildMode));
    results.add(_benchReducePercent(q, name, ctx, buildMode));

    // ── ML-DSA pointwise recipes (same product, two reductions) ──
    if (q == 8380417) {
      results.add(
        _benchMlDsaPointwiseRecipe(ctx, buildMode, doubleRedc: false),
      );
      results.add(_benchMlDsaPointwiseRecipe(ctx, buildMode, doubleRedc: true));
    }

    // ── Montgomery ──
    if (mont.isReady) {
      results.add(_benchMontMul(q, name, mont, ctx, buildMode));
      results.add(_benchMontReduce(q, name, mont, ctx, buildMode));
    }
  }

  drainBenchmarkSink();
  return results;
}

// ── Barrett reduction ────────────────────────────────────────────────

BenchmarkResult _benchReduceBarrett(
  int q,
  String name,
  BarrettParams barrett,
  BenchmarkContext ctx,
  String buildMode,
) {
  final rnd = Random(q);
  // Pre-generate products outside timing.
  final products = List<int>.generate(
    kDefaultIterations * kDefaultRounds,
    (_) => rnd.nextInt(q) * rnd.nextInt(q),
  );
  var idx = 0;
  var blackHole = 0;

  final (ns, _) = measureRounds(
    () {
      for (var i = 0; i < kDefaultIterations; i++) {
        final r = ModQ.reduceBarrett(products[idx++], barrett);
        blackHole += r;
      }
      observeInt(blackHole);
      idx = 0; // reset for next round
    },
    iterations: kDefaultIterations,
    rounds: kDefaultRounds,
    warmup: kDefaultWarmup,
    observe: (i) => observeInt(i),
  );

  return BenchmarkResult(
    suite: 'reduce',
    operation: 'reduceBarrett',
    profile: name,
    q: q,
    n: 0, // not a poly op
    kernelMode: 'accelerated',
    reduceStrategy: 'barrett',
    layout: 'allocating',
    domain: 'plain',
    buildMode: buildMode,
    iterationsPerRound: kDefaultIterations,
    rounds: kDefaultRounds,
    warmupIterations: kDefaultWarmup,
    roundNs: ns,
    sink: drainBenchmarkSink(),
    sdkVersion: ctx.sdkVersion,
    os: ctx.os,
    cpuCount: ctx.cpuCount,
    gitSha: ctx.gitSha,
  );
}

// ── % reference reduction ────────────────────────────────────────────

BenchmarkResult _benchReducePercent(
  int q,
  String name,
  BenchmarkContext ctx,
  String buildMode,
) {
  final rnd = Random(q);
  final products = List<int>.generate(
    kDefaultIterations * kDefaultRounds,
    (_) => rnd.nextInt(q) * rnd.nextInt(q),
  );
  var idx = 0;
  var blackHole = 0;

  final (ns, _) = measureRounds(
    () {
      for (var i = 0; i < kDefaultIterations; i++) {
        final r = ModQ.reduce(products[idx++], q);
        blackHole += r;
      }
      observeInt(blackHole);
      idx = 0;
    },
    iterations: kDefaultIterations,
    rounds: kDefaultRounds,
    warmup: kDefaultWarmup,
    observe: (i) => observeInt(i),
  );

  return BenchmarkResult(
    suite: 'reduce',
    operation: 'reducePercent',
    profile: name,
    q: q,
    n: 0,
    kernelMode: 'reference',
    reduceStrategy: 'percent',
    layout: 'allocating',
    domain: 'plain',
    buildMode: buildMode,
    iterationsPerRound: kDefaultIterations,
    rounds: kDefaultRounds,
    warmupIterations: kDefaultWarmup,
    roundNs: ns,
    sink: drainBenchmarkSink(),
    sdkVersion: ctx.sdkVersion,
    os: ctx.os,
    cpuCount: ctx.cpuCount,
    gitSha: ctx.gitSha,
  );
}

// ── ML-DSA pointwise product recipes ────────────────────────────────
//
// The ML-DSA basemul path computes a plain product of canonical residues.
// It uses a constant-modulus remainder today; the previous form was two
// 32-bit-word REDCs. Both rows consume identical pre-generated products,
// so the only difference is the reduction recipe.

const int _mlDsaQ = 8380417;
const int _mlDsaR2 = 2365951; // R² mod q, R = 2^32.

/// Local mirror of the 32-bit-word REDC used by ML-DSA butterflies.
///
/// Comparator code, not production code: it exists only so the benchmark
/// can time the previous pointwise recipe. Same chain as `mlDsaRedc` in
/// `lib/src/ntt/ntt_reduce.dart`.
int _mlDsaRedc(int prod) {
  const mask = 0xFFFFFFFF;
  const nPrime = 4236238847; // -q^{-1} mod 2^32
  final m = ((prod & mask) * nPrime) & mask;
  final u = (prod + m * _mlDsaQ) >> 32;
  final sn = u - _mlDsaQ;
  return u - (_mlDsaQ & ~(sn >> 63));
}

BenchmarkResult _benchMlDsaPointwiseRecipe(
  BenchmarkContext ctx,
  String buildMode, {
  required bool doubleRedc,
}) {
  final rnd = Random(_mlDsaQ);
  // Canonical products a·b with a, b in [0, q): the basemul input bound.
  final products = List<int>.generate(
    kDefaultIterations * kDefaultRounds,
    (_) => rnd.nextInt(_mlDsaQ) * rnd.nextInt(_mlDsaQ),
  );
  var idx = 0;
  var blackHole = 0;

  final (ns, _) = measureRounds(
    () {
      if (doubleRedc) {
        for (var i = 0; i < kDefaultIterations; i++) {
          final t = _mlDsaRedc(products[idx++]);
          blackHole += _mlDsaRedc(t * _mlDsaR2);
        }
      } else {
        for (var i = 0; i < kDefaultIterations; i++) {
          blackHole += products[idx++] % _mlDsaQ;
        }
      }
      observeInt(blackHole);
      idx = 0;
    },
    iterations: kDefaultIterations,
    rounds: kDefaultRounds,
    warmup: kDefaultWarmup,
    observe: (i) => observeInt(i),
  );

  return BenchmarkResult(
    suite: 'reduce',
    operation: doubleRedc ? 'mlDsaPointwiseDoubleRedc' : 'mlDsaPointwiseMod',
    profile: 'mlDsa',
    q: _mlDsaQ,
    n: 256,
    kernelMode: 'accelerated',
    reduceStrategy: doubleRedc ? 'montgomery' : 'percent',
    layout: 'kernel',
    domain: 'plain',
    buildMode: buildMode,
    iterationsPerRound: kDefaultIterations,
    rounds: kDefaultRounds,
    warmupIterations: kDefaultWarmup,
    roundNs: ns,
    sink: drainBenchmarkSink(),
    sdkVersion: ctx.sdkVersion,
    os: ctx.os,
    cpuCount: ctx.cpuCount,
    gitSha: ctx.gitSha,
  );
}

// ── Montgomery montMul ───────────────────────────────────────────────

BenchmarkResult _benchMontMul(
  int q,
  String name,
  MontgomeryParams mont,
  BenchmarkContext ctx,
  String buildMode,
) {
  final rnd = Random(q);
  // Pre-generate Montgomery-domain operands outside timing.
  final ops = List<int>.generate(
    kDefaultIterations * kDefaultRounds * 2,
    (_) => ModQ.toMont(rnd.nextInt(q), mont),
  );
  var idx = 0;
  var blackHole = 0;

  final (ns, _) = measureRounds(
    () {
      for (var i = 0; i < kDefaultIterations; i++) {
        final r = ModQ.montMul(ops[idx++], ops[idx++], mont);
        blackHole += r;
      }
      observeInt(blackHole);
      idx = 0;
    },
    iterations: kDefaultIterations,
    rounds: kDefaultRounds,
    warmup: kDefaultWarmup,
    observe: (i) => observeInt(i),
  );

  return BenchmarkResult(
    suite: 'reduce',
    operation: 'montMul',
    profile: name,
    q: q,
    n: 0,
    kernelMode: 'accelerated',
    reduceStrategy: 'montgomery',
    layout: 'allocating',
    domain: 'montgomery',
    buildMode: buildMode,
    iterationsPerRound: kDefaultIterations,
    rounds: kDefaultRounds,
    warmupIterations: kDefaultWarmup,
    roundNs: ns,
    sink: drainBenchmarkSink(),
    sdkVersion: ctx.sdkVersion,
    os: ctx.os,
    cpuCount: ctx.cpuCount,
    gitSha: ctx.gitSha,
  );
}

// ── Montgomery montReduce ────────────────────────────────────────────

BenchmarkResult _benchMontReduce(
  int q,
  String name,
  MontgomeryParams mont,
  BenchmarkContext ctx,
  String buildMode,
) {
  final rnd = Random(q);
  final bound = q * mont.r;
  // nextInt is limited to 2^32; cap input generation accordingly.
  // montReduce's theoretical bound is q*R, but 2^31-1 is sufficient for
  // benchmarking purposes across all profiles.
  final cap = bound > 0x7fffffff ? 0x7fffffff : bound;
  // Pre-generate inputs within [0, cap) outside timing.
  final inputs = List<int>.generate(
    kDefaultIterations * kDefaultRounds,
    (_) => rnd.nextInt(cap),
  );
  var idx = 0;
  var blackHole = 0;

  final (ns, _) = measureRounds(
    () {
      for (var i = 0; i < kDefaultIterations; i++) {
        final r = ModQ.montReduce(inputs[idx++], mont);
        blackHole += r;
      }
      observeInt(blackHole);
      idx = 0;
    },
    iterations: kDefaultIterations,
    rounds: kDefaultRounds,
    warmup: kDefaultWarmup,
    observe: (i) => observeInt(i),
  );

  return BenchmarkResult(
    suite: 'reduce',
    operation: 'montReduce',
    profile: name,
    q: q,
    n: 0,
    kernelMode: 'accelerated',
    reduceStrategy: 'montgomery',
    layout: 'allocating',
    domain: 'montgomery',
    buildMode: buildMode,
    iterationsPerRound: kDefaultIterations,
    rounds: kDefaultRounds,
    warmupIterations: kDefaultWarmup,
    roundNs: ns,
    sink: drainBenchmarkSink(),
    sdkVersion: ctx.sdkVersion,
    os: ctx.os,
    cpuCount: ctx.cpuCount,
    gitSha: ctx.gitSha,
  );
}

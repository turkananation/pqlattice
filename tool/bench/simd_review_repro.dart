/// One-shot review probe for the split-pass Int32x4 NTT claims in doc/SIMD.md §4.
///
/// Not a package benchmark. It checks AOT bit-exactness, replicates the
/// kernel-only suite methodology, and measures the engine-level comparison
/// the adoption gate is based on (that comparison is not in the suite).
///
/// The split-pass scalar kernels in this file are local mirrors used only
/// for attribution. This probe is not a correctness gate and must be
/// re-synced by hand if the library kernels change.
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:pqlattice/pqlattice.dart';
import 'package:pqlattice/src/ntt/ntt_reduce.dart';
import 'package:pqlattice/src/ntt/ntt_scalar.dart';
import 'package:pqlattice/src/simd/ntt_simd_int32x4.dart';
import 'package:pqlattice/src/simd/ntt_workspace.dart';

import '../../test/benchmarks/benchmark_harness.dart';
import '../../test/benchmarks/simd_parity_benchmarks.dart';

int _sink = 0x5A5A5A5A;

@pragma('vm:never-inline')
void _observe(int v) {
  _sink ^= v;
}

final List<RingParams> _rings = <RingParams>[
  RingParams.mlKem,
  RingParams.mlDsa,
  RingParams.fnDsa512,
  RingParams.fnDsa1024,
];

void main() {
  stdout.writeln('sdk ${Platform.version.split(' ').take(3).join(' ')}');
  stdout.writeln('cpu ${Platform.numberOfProcessors}  freq0=${_freq()}');
  stdout.writeln('shift31 ${_shiftCheck()}');
  stdout.writeln('--- parity ---');
  final parityFailures = _parity();
  stdout.writeln(
    parityFailures == 0 ? 'PARITY PASS' : 'PARITY FAIL $parityFailures',
  );
  if (parityFailures != 0) {
    stdout.writeln('SINK $_sink');
    exit(1);
  }

  stdout.writeln('--- official kernel suite (setAll inside the timer) ---');
  final ctx = BenchmarkContext.capture();
  final rows = runSimdParityBenchmarks(ctx: ctx, buildMode: 'aot');
  _printOfficial(rows);

  stdout.writeln('--- engine in-place (adoption metric) ---');
  for (final ring in _rings) {
    _engine(ring, inverse: false);
    _engine(ring, inverse: true);
  }

  stdout.writeln(
    '--- attribution: fused vs split-scalar vs simd (forward) ---',
  );
  for (final ring in _rings) {
    _attribute(ring);
  }

  stdout.writeln('--- workspace allocation ---');
  _alloc();

  stdout.writeln('freq0_end=${_freq()}');
  stdout.writeln('SINK $_sink');
}

String _freq() {
  const path = '/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq';
  try {
    return File(path).readAsStringSync().trim();
  } catch (_) {
    return 'n/a';
  }
}

String _shiftCheck() {
  final s = Int32x4(-5, -1, 0, 1) >> 31;
  return '${s.x},${s.y},${s.z},${s.w}';
}

int _parity() {
  var failures = 0;
  for (final ring in _rings) {
    final n = ring.n;
    final params = NttParams.forRing(ring);
    final zetas = _zetas(ring, params);
    final inv = _inv(ring, params);
    final patterns = <String, List<int>>{
      'zeros': List<int>.filled(n, 0),
      'ones': List<int>.filled(n, 1),
      'q-1': List<int>.filled(n, ring.q - 1),
      'alt': List<int>.generate(n, (i) => i.isEven ? 0 : ring.q - 1),
      'half': List<int>.filled(n, ring.q >> 1),
    };
    final rnd = Random(0xA11CE ^ ring.q ^ n);
    for (var t = 0; t < 8; t++) {
      patterns['rnd$t'] = List<int>.generate(n, (_) => rnd.nextInt(ring.q));
    }
    for (final entry in patterns.entries) {
      failures += _kernelEq(ring, zetas, inv, entry.value, entry.key);
    }
    failures += _engineEq(ring);
    stdout.writeln('${ring.name} checked');
  }
  return failures;
}

int _kernelEq(
  RingParams ring,
  List<int> zetas,
  int inv,
  List<int> values,
  String label,
) {
  final scalarF = Int32List.fromList(values);
  final scalarI = Int32List.fromList(values);
  final vecF = NttWorkspace(ring.n)..lanes.setAll(0, values);
  final vecI = NttWorkspace(ring.n)..lanes.setAll(0, values);
  final split = Int32List.fromList(values);
  final splitBl = Int32List.fromList(values);
  _scalarForward(ring, scalarF, zetas);
  _simdForward(ring, vecF, zetas);
  _splitForward(ring, split, zetas, branchless: false);
  _splitForward(ring, splitBl, zetas, branchless: true);
  _scalarInverse(ring, scalarI, zetas, inv);
  _simdInverse(ring, vecI, zetas, inv);
  var failures = 0;
  failures += _diff('${ring.name} $label fwd simd', scalarF, vecF.lanes);
  failures += _diff('${ring.name} $label fwd split', scalarF, split);
  failures += _diff('${ring.name} $label fwd splitBL', scalarF, splitBl);
  failures += _diff('${ring.name} $label inv simd', scalarI, vecI.lanes);
  return failures;
}

int _engineEq(RingParams ring) {
  final rnd = Random(0xC0FFEE ^ ring.q ^ ring.n);
  final values = List<int>.generate(ring.n, (_) => rnd.nextInt(ring.q));
  final modes = <KernelMode>[
    KernelMode.reference,
    KernelMode.optimizedScalar,
    KernelMode.accelerated,
    KernelMode.simd,
  ];
  final engines = <NttEngine>[
    for (final mode in modes) NttEngine(ring, mode: mode),
  ];
  final base = Poly.fromCoeffs(ring, values);
  final reference = engines[0].forward(base);
  var failures = 0;
  for (var i = 0; i < engines.length; i++) {
    final out = engines[i].forward(base);
    for (var j = 0; j < ring.n; j++) {
      if (out.coeffs[j] != reference.coeffs[j]) {
        stdout.writeln(
          'ENGINE ${ring.name} ${modes[i].name} fwd [$j] '
          '${out.coeffs[j]} != ${reference.coeffs[j]}',
        );
        failures++;
        break;
      }
    }
    final back = engines[i].inverse(out);
    for (var j = 0; j < ring.n; j++) {
      if (back.coeffs[j] != values[j]) {
        stdout.writeln(
          'ENGINE ${ring.name} ${modes[i].name} roundtrip [$j] '
          '${back.coeffs[j]} != ${values[j]}',
        );
        failures++;
        break;
      }
    }
  }
  return failures;
}

int _diff(String label, List<int> a, List<int> b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      stdout.writeln('$label [$i] ${a[i]} != ${b[i]}');
      return 1;
    }
  }
  return 0;
}

void _printOfficial(List<BenchmarkResult> rows) {
  final byKey = <String, BenchmarkResult>{};
  for (final row in rows) {
    byKey['${row.profile}|${row.operation}|${row.kernelMode}'] = row;
  }
  for (final profile in <String>['mlKem', 'mlDsa', 'fnDsa512', 'fnDsa1024']) {
    for (final op in <String>['nttForward', 'nttInverse']) {
      final scalar = byKey['$profile|$op|typedScalar']!;
      final simd = byKey['$profile|$op|simd']!;
      final speedup = scalar.medianNs / simd.medianNs;
      stdout.writeln(
        'kernel $profile $op  '
        'scalar ${scalar.medianNs.toStringAsFixed(0)} ns  '
        'simd ${simd.medianNs.toStringAsFixed(0)} ns  '
        'speedup ${speedup.toStringAsFixed(3)}x  '
        'rstd ${scalar.rstdPct.toStringAsFixed(1)}/'
        '${simd.rstdPct.toStringAsFixed(1)}%',
      );
    }
  }
}

void _engine(RingParams ring, {required bool inverse}) {
  final src = benchPoly(ring, 0x51D ^ ring.q ^ ring.n ^ (inverse ? 1 : 0));
  final work = Poly.fromCoeffs(ring, src.coeffs);
  final reloadNs = _median(() {
    _reload(work, src);
    _observe(work.coeffs[0]);
  });
  final modes = <String, KernelMode>{
    'optimizedScalar': KernelMode.optimizedScalar,
    'accelerated': KernelMode.accelerated,
    'simd': KernelMode.simd,
  };
  final gross = <String, double>{};
  for (final entry in modes.entries) {
    final engine = NttEngine(ring, mode: entry.value);
    gross[entry.key] = _median(() {
      _reload(work, src);
      if (inverse) {
        engine.inverseInPlace(work);
      } else {
        engine.forwardInPlace(work);
      }
      _observe(work.coeffs[0]);
    });
  }
  final scalar = gross['optimizedScalar']!;
  final accel = gross['accelerated']!;
  final simd = gross['simd']!;
  final dir = inverse ? 'inv' : 'fwd';
  final gate = LatticeKernels.preferSimdNtt(
    KernelMode.accelerated,
    ring,
    inverse: inverse,
  );
  stdout.writeln(
    'engine ${ring.name} $dir  '
    'reload ${reloadNs.toStringAsFixed(0)}  '
    'scalar ${(scalar - reloadNs).toStringAsFixed(0)} net / '
    '${scalar.toStringAsFixed(0)} gross  '
    'accel ${(accel - reloadNs).toStringAsFixed(0)} net / '
    '${accel.toStringAsFixed(0)} gross  '
    'simd ${(simd - reloadNs).toStringAsFixed(0)} net / '
    '${simd.toStringAsFixed(0)} gross  '
    'gross speedup ${(scalar / accel).toStringAsFixed(3)}x  '
    'net speedup ${((scalar - reloadNs) / (accel - reloadNs)).toStringAsFixed(3)}x  '
    'gate $gate  simdMode ${(scalar / simd).toStringAsFixed(3)}x gross',
  );
}

void _attribute(RingParams ring) {
  final params = NttParams.forRing(ring);
  final zetas = _zetas(ring, params);
  final rnd = Random(0xA77 ^ ring.q ^ ring.n);
  final source = Int32List.fromList(
    List<int>.generate(ring.n, (_) => rnd.nextInt(ring.q)),
  );
  final ws = NttWorkspace(ring.n);
  final copyNs = _median(() {
    ws.lanes.setAll(0, source);
    _observe(ws.lanes[0]);
  });

  double time(void Function() body) {
    return _median(() {
      ws.lanes.setAll(0, source);
      body();
      _observe(ws.lanes[0]);
    });
  }

  final fused = time(() => _scalarForward(ring, ws.lanes, zetas));
  final split = time(
    () => _splitForward(ring, ws.lanes, zetas, branchless: false),
  );
  final splitBl = time(
    () => _splitForward(ring, ws.lanes, zetas, branchless: true),
  );
  final simd = time(() => _simdForward(ring, ws, zetas));
  final fusedNet = fused - copyNs;
  stdout.writeln(
    'attr ${ring.name} fwd  copy ${copyNs.toStringAsFixed(0)}  '
    'fused ${fusedNet.toStringAsFixed(0)}  '
    'split ${(split - copyNs).toStringAsFixed(0)} '
    '(${(fusedNet / (split - copyNs)).toStringAsFixed(3)}x)  '
    'splitBL ${(splitBl - copyNs).toStringAsFixed(0)} '
    '(${(fusedNet / (splitBl - copyNs)).toStringAsFixed(3)}x)  '
    'simd ${(simd - copyNs).toStringAsFixed(0)} '
    '(${(fusedNet / (simd - copyNs)).toStringAsFixed(3)}x)',
  );
}

void _alloc() {
  for (final n in <int>[256, 512, 1024]) {
    final ns = _median(() {
      final ws = NttWorkspace(n);
      ws.lanes[0] = ws.lanes[0] ^ 1;
      _observe(ws.lanes[0] ^ ws.lanes[n - 1]);
    }, iters: 2000);
    stdout.writeln('alloc n=$n ${ns.toStringAsFixed(0)} ns');
  }
}

double _median(
  void Function() fn, {
  int warmup = 200,
  int iters = 1000,
  int rounds = 7,
}) {
  final samples = <double>[];
  for (var r = 0; r < rounds; r++) {
    for (var i = 0; i < warmup; i++) {
      fn();
    }
    final sw = Stopwatch()..start();
    for (var i = 0; i < iters; i++) {
      fn();
    }
    sw.stop();
    samples.add(sw.elapsedMicroseconds * 1000.0 / iters);
  }
  samples.sort();
  return samples[samples.length ~/ 2];
}

void _reload(Poly dst, Poly src) {
  final d = dst.coeffs;
  final s = src.coeffs;
  if (d is Int16List && s is Int16List) {
    d.setAll(0, s);
    return;
  }
  if (d is Int32List && s is Int32List) {
    d.setAll(0, s);
    return;
  }
  for (var i = 0; i < d.length; i++) {
    d[i] = s[i];
  }
}

List<int> _zetas(RingParams ring, NttParams params) {
  if (ring.q != 8380417) return params.zetas;
  return params.zetas
      .map((z) => ModQ.toMont(z, MontgomeryParams.mlDsa))
      .toList(growable: false);
}

int _inv(RingParams ring, NttParams params) {
  if (ring.q != 8380417) return params.invNScale;
  return ModQ.toMont(params.invNScale, MontgomeryParams.mlDsa);
}

void _scalarForward(RingParams ring, Int32List f, List<int> zetas) {
  switch (ring.name) {
    case 'ml-kem':
      NttScalar.mlKemForward(f, zetas);
    case 'ml-dsa':
      NttScalar.mlDsaForward(f, zetas);
    default:
      NttScalar.fnDsaForward(f, ring.n, zetas);
  }
}

void _simdForward(RingParams ring, NttWorkspace ws, List<int> zetas) {
  switch (ring.name) {
    case 'ml-kem':
      NttSimdInt32x4.mlKemForward(ws, zetas);
    case 'ml-dsa':
      NttSimdInt32x4.mlDsaForward(ws, zetas);
    default:
      NttSimdInt32x4.fnDsaForward(ws, ring.n, zetas);
  }
}

void _scalarInverse(RingParams ring, Int32List f, List<int> zetas, int inv) {
  switch (ring.name) {
    case 'ml-kem':
      NttScalar.mlKemInverse(f, zetas, inv);
    case 'ml-dsa':
      NttScalar.mlDsaInverse(f, zetas, inv);
    default:
      NttScalar.fnDsaInverse(f, ring.n, zetas, inv);
  }
}

void _simdInverse(RingParams ring, NttWorkspace ws, List<int> zetas, int inv) {
  switch (ring.name) {
    case 'ml-kem':
      NttSimdInt32x4.mlKemInverse(ws, zetas, inv);
    case 'ml-dsa':
      NttSimdInt32x4.mlDsaInverse(ws, zetas, inv);
    default:
      NttSimdInt32x4.fnDsaInverse(ws, ring.n, zetas, inv);
  }
}

/// Two-pass scalar: same multiply-then-combine shape as the SIMD kernel,
/// so a speedup can be attributed to the split rather than to Int32x4.
void _splitForward(
  RingParams ring,
  Int32List f,
  List<int> zetas, {
  required bool branchless,
}) {
  switch (ring.name) {
    case 'ml-kem':
      _splitMlKem(f, zetas, branchless: branchless);
    case 'ml-dsa':
      _splitMlDsa(f, zetas, branchless: branchless);
    default:
      _splitFn(f, ring.n, zetas, branchless: branchless);
  }
}

void _splitMlKem(Int32List f, List<int> zetas, {required bool branchless}) {
  const q = 3329;
  const n = 256;
  var k = 1;
  var len = 128;
  for (; len >= 4; len >>= 1) {
    for (var start = 0; start < n; start += 2 * len) {
      final zeta = zetas[k++];
      final hi = start + len;
      for (var j = 0; j < len; j++) {
        f[hi + j] = mlKemMulBarrett(zeta, f[hi + j]);
      }
    }
    _combine(f, n, len, q, branchless: branchless);
  }
  for (; len >= 2; len >>= 1) {
    for (var start = 0; start < n; start += 2 * len) {
      final zeta = zetas[k++];
      for (var j = start; j < start + len; j++) {
        final fj = f[j];
        final t = mlKemMulBarrett(zeta, f[j + len]);
        final diff = fj - t;
        f[j + len] = diff < 0 ? diff + q : diff;
        final sum = fj + t;
        f[j] = sum >= q ? sum - q : sum;
      }
    }
  }
}

void _splitMlDsa(Int32List f, List<int> zetas, {required bool branchless}) {
  const q = 8380417;
  const n = 256;
  var k = 1;
  var len = 128;
  for (; len >= 4; len >>= 1) {
    for (var start = 0; start < n; start += 2 * len) {
      final zetaM = zetas[k++];
      final hi = start + len;
      for (var j = 0; j < len; j++) {
        f[hi + j] = mlDsaRedc(zetaM * f[hi + j]);
      }
    }
    _combine(f, n, len, q, branchless: branchless);
  }
  for (; len >= 1; len >>= 1) {
    for (var start = 0; start < n; start += 2 * len) {
      final zetaM = zetas[k++];
      for (var j = start; j < start + len; j++) {
        final t = mlDsaRedc(zetaM * f[j + len]);
        final fj = f[j];
        final diff = fj - t;
        f[j + len] = diff < 0 ? diff + q : diff;
        final sum = fj + t;
        f[j] = sum >= q ? sum - q : sum;
      }
    }
  }
}

void _splitFn(Int32List f, int n, List<int> zetas, {required bool branchless}) {
  const q = 12289;
  var k = 1;
  var len = n >> 1;
  for (; len >= 4; len >>= 1) {
    for (var start = 0; start < n; start += 2 * len) {
      final zeta = zetas[k++];
      final hi = start + len;
      for (var j = 0; j < len; j++) {
        f[hi + j] = fnDsaReduceK27(zeta * f[hi + j]);
      }
    }
    _combine(f, n, len, q, branchless: branchless);
  }
  for (; len >= 1; len >>= 1) {
    for (var start = 0; start < n; start += 2 * len) {
      final zeta = zetas[k++];
      for (var j = start; j < start + len; j++) {
        final t = fnDsaReduceK27(zeta * f[j + len]);
        final fj = f[j];
        final diff = fj - t;
        f[j + len] = diff < 0 ? diff + q : diff;
        final sum = fj + t;
        f[j] = sum >= q ? sum - q : sum;
      }
    }
  }
}

void _combine(Int32List f, int n, int len, int q, {required bool branchless}) {
  // Chosen once per stage so the coefficient loop itself stays branch-stable.
  // Forward convention: hi' = lo - t.
  if (branchless) {
    for (var start = 0; start < n; start += 2 * len) {
      for (var j = start; j < start + len; j++) {
        final lo = f[j];
        final hi = f[j + len];
        final sn = lo + hi - q;
        f[j] = sn + ((sn >> 63) & q);
        final d = lo - hi;
        f[j + len] = d + ((d >> 63) & q);
      }
    }
    return;
  }
  for (var start = 0; start < n; start += 2 * len) {
    for (var j = start; j < start + len; j++) {
      final lo = f[j];
      final hi = f[j + len];
      final sum = lo + hi;
      f[j] = sum >= q ? sum - q : sum;
      final d = lo - hi;
      f[j + len] = d < 0 ? d + q : d;
    }
  }
}

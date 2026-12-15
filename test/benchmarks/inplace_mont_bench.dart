/// AOT comparison of allocating vs in-place, and Barrett vs Montgomery.
///
/// ```
/// dart compile exe test/benchmarks/inplace_mont_bench.dart -o /tmp/inplace_mont
/// /tmp/inplace_mont
/// ```
///
/// Parity is checked before any timing. A mismatch aborts the process.
/// In-place forward and pipeline rows include a typed reload of the original
/// coefficients so each iteration transforms the same input.
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:pqlattice/pqlattice.dart';

import 'benchmark_harness.dart';

void main() {
  final rings = <RingParams>[
    RingParams.mlKem,
    RingParams.mlDsa,
    RingParams.fnDsa512,
    RingParams.fnDsa1024,
  ];
  for (final ring in rings) {
    stderr.writeln('parity ${ring.name}');
    _check(ring);
  }
  stderr.writeln('PARITY PASS');

  stdout.writeln(
    [
      'profile',
      'operation',
      'domain',
      'layout',
      'medianNs',
      'rstdPct',
    ].join('\t'),
  );
  for (final ring in rings) {
    _time(ring);
  }
}

void _check(RingParams ring) {
  final rnd = Random(0xC0DE ^ ring.q ^ ring.n);
  final a = Poly.fromCoeffs(
    ring,
    List<int>.generate(ring.n, (_) => rnd.nextInt(ring.q)),
  );
  final b = Poly.fromCoeffs(
    ring,
    List<int>.generate(ring.n, (_) => rnd.nextInt(ring.q)),
  );
  final barrett = NttEngine(ring);
  final mont = NttEngine(ring, montgomeryParams: MontgomeryParams.forQ(ring.q));
  final expected = _pipeline(barrett, a, b, inPlace: false);
  _same(expected, _pipeline(barrett, a, b, inPlace: true), 'barrett in-place');
  _same(
    expected,
    _pipeline(mont, a, b, inPlace: false),
    'montgomery allocating',
  );
  _same(expected, _pipeline(mont, a, b, inPlace: true), 'montgomery in-place');
}

List<int> _pipeline(NttEngine engine, Poly a, Poly b, {required bool inPlace}) {
  if (!inPlace) {
    return engine
        .inverse(engine.basemul(engine.forward(a), engine.forward(b)))
        .coeffs
        .toList();
  }
  final left = a.clone();
  final right = b.clone();
  final dest = Poly.zero(engine.ring);
  engine.forwardInPlace(left);
  engine.forwardInPlace(right);
  engine.basemulInPlace(dest, left, right);
  engine.inverseInPlace(dest);
  return dest.coeffs.toList();
}

void _same(List<int> expected, List<int> actual, String label) {
  for (var i = 0; i < expected.length; i++) {
    if (expected[i] != actual[i]) {
      throw StateError('$label coeff $i ${actual[i]} != ${expected[i]}');
    }
  }
}

void _time(RingParams ring) {
  final rnd = Random(0x71E ^ ring.q ^ ring.n);
  final a = Poly.fromCoeffs(
    ring,
    List<int>.generate(ring.n, (_) => rnd.nextInt(ring.q)),
  );
  final b = Poly.fromCoeffs(
    ring,
    List<int>.generate(ring.n, (_) => rnd.nextInt(ring.q)),
  );
  final engines = <String, NttEngine>{
    'barrett': NttEngine(ring),
    'montgomery': NttEngine(
      ring,
      montgomeryParams: MontgomeryParams.forQ(ring.q),
    ),
  };
  for (final entry in engines.entries) {
    final engine = entry.value;
    final domain = entry.key;
    final work = a.clone();
    final left = a.clone();
    final right = b.clone();
    final dest = Poly.zero(ring);
    final aHat = engine.forward(a);
    final bHat = engine.forward(b);

    _row(ring, 'forward', domain, 'allocating', () {
      observeInt(engine.forward(a).coeffs[0]);
    });
    _row(ring, 'forward', domain, 'inPlace', () {
      _reload(work, a);
      engine.forwardInPlace(work);
      observeInt(work.coeffs[0]);
    });
    _row(ring, 'forward+inverse', domain, 'allocating', () {
      observeInt(engine.inverse(engine.forward(a)).coeffs[0]);
    });
    _row(ring, 'forward+inverse', domain, 'inPlace', () {
      _reload(work, a);
      engine.forwardInPlace(work);
      engine.inverseInPlace(work);
      observeInt(work.coeffs[0]);
    });
    _row(ring, 'basemul', domain, 'allocating', () {
      observeInt(engine.basemul(aHat, bHat).coeffs[0]);
    });
    _row(ring, 'basemul', domain, 'inPlace', () {
      engine.basemulInPlace(dest, aHat, bHat);
      observeInt(dest.coeffs[0]);
    });
    _row(ring, 'pipeline', domain, 'allocating', () {
      final ah = engine.forward(a);
      final bh = engine.forward(b);
      observeInt(engine.inverse(engine.basemul(ah, bh)).coeffs[0]);
    });
    _row(ring, 'pipeline', domain, 'inPlace', () {
      _reload(left, a);
      _reload(right, b);
      engine.forwardInPlace(left);
      engine.forwardInPlace(right);
      engine.basemulInPlace(dest, left, right);
      engine.inverseInPlace(dest);
      observeInt(dest.coeffs[0]);
    });
  }
}

void _row(
  RingParams ring,
  String operation,
  String domain,
  String layout,
  void Function() body,
) {
  final (ns, _) = measureRounds(
    body,
    iterations: kDefaultIterations,
    rounds: kDefaultRounds,
    warmup: kDefaultWarmup,
    observe: observeInt,
  );
  final result = BenchmarkResult(
    suite: 'inplace_mont',
    operation: operation,
    profile: ring.name,
    q: ring.q,
    n: ring.n,
    kernelMode: domain,
    reduceStrategy: domain == 'montgomery' ? 'montgomery' : 'barrett',
    layout: layout,
    domain: domain == 'montgomery' ? 'montgomery' : 'plain',
    buildMode: 'aot',
    iterationsPerRound: kDefaultIterations,
    rounds: kDefaultRounds,
    warmupIterations: kDefaultWarmup,
    roundNs: ns,
    sink: drainBenchmarkSink(),
    sdkVersion: Platform.version,
    os: Platform.operatingSystem,
    cpuCount: Platform.numberOfProcessors,
  );
  stdout.writeln(
    [
      ring.name,
      operation,
      domain,
      layout,
      result.medianNs.toStringAsFixed(0),
      result.rstdPct.toStringAsFixed(1),
    ].join('\t'),
  );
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

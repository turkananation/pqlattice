# SDK Constraints & Feature Adoption

Last updated: 2026-11-13

How `pqlattice` relates to **Dart SDK versions** and optional SIMD surface
without breaking older consumers or inventing APIs.

Related: [SDK_SIMD_TRACKING.md](SDK_SIMD_TRACKING.md), [SIMD.md](SIMD.md),
[pubspec.yaml](../pubspec.yaml).

---

## 1. Current constraint

```yaml
environment:
  sdk: ^3.15.0-0
```

The lower bound is the first 3.15 dev SDK: the package references
`Int32x4 operator *` (`@Since("3.15")`) in the forced-SIMD basemul kernel.
This constraint resolves on 3.15 dev/beta/stable SDKs; it does **not**
resolve on 3.14 or earlier. CI runs the `dev` channel. Drop the prerelease
suffix (`^3.15.0`) once Dart 3.15.0 is stable.

Adjust only with CI proof on the new lower/upper bound. Prefer **raising**
minimum when adopting APIs that do not exist on older SDKs—not silent
runtime crashes.

The shipped SIMD NTT kernel deliberately uses only the long-standing
`Int32x4` surface (`+`, `-`, `>>`, `&`, four-argument constructor). The new
`Int32x4 *` surface is confined to the forced-SIMD basemul kernel, which is
not on the default path (see the feature matrix).

---

## 2. Feature matrix (Dart `typed_data` / VM)

| Feature | Availability | `pqlattice` use |
|---------|--------------|-----------------|
| `Int32x4` `+` `-` `&` `\|` `^` `~` unary `-` | Long-standing | **Used** — combine pass |
| `Int32x4` `<<` `>>` | Long-standing; `>>` is arithmetic (sign-propagating) | **Used** — `>> 31` builds the branchless negate mask |
| `Int32x4.min/max/andNot/equal/allTrue/anyTrue` | Long-standing | Available; not needed |
| `Int32x4 >>>` (logical shift) | **3.14.0** | Not used — no measured gain |
| `Int32x4.splat` | **3.14.0** | **Not used** — `Int32x4(q, q, q, q)` gives identical codegen |
| **`Int32x4 operator *`** | 3.15.0 dev SDKs (verified `3.15.0-210.0.dev`); not in a stable release; no VM graph intrinsic yet (#59816, #64170) | Used only in the forced-SIMD ML-KEM pair kernel; measured **0.40×** vs scalar AOT, so it is not on the default path |
| Relaxed SIMD / Wasm extras | #64216, open | No native default dependency |

Exact version numbers for `>>>` and `splat` were confirmed against the
3.14.0 / 3.15.0 stable and dev CHANGELOGs; re-check before changing the
`Int32x4` surface used by `lib/src/simd/`.

---

## 3. Adoption patterns

### A. Raise `environment.sdk`

Use when the new op is required on all builds.

```yaml
environment:
  sdk: ^3.XX.0   # first stable with Int32x4.*
```

### B. Conditional code

Prefer a **single capability helper** (`SimdCapability`) over scattered
checks. Do **not** write a runtime `supportsInt32x4Mul` probe: `operator *`
is a compile-time API, so a probe cannot both compile on older SDKs and
select it at runtime. Either raise the constraint or keep the scalar form.

```dart
// Shipped pattern: one gate, one kernel, no per-op probes.
final simd = LatticeKernels.preferSimdNtt(mode, ring, inverse: false);
```

### C. Document-only

If an op is rare (e.g. Wasm-only), document under SDK_SIMD_TRACKING and do
not complicate the native default path.

---

## 4. CI expectation

| Job | Purpose |
|-----|---------|
| Analyze + test on **dev SDK** | The constraint is `^3.15.0-0` until 3.15 is stable |
| Test on **dart2js / Node** | Web integer model parity (`kWebBitOps` recipes) |
| Optional AOT bench on dev | Perf signals |

---

## 5. Agent rule

```text
[ ] Int32x4 * only behind an explicit KernelMode.simd + backend gate until
    it has a stable release and a VM graph intrinsic (measured 0.40×)
[ ] Any sdk: constraint bump → update this file + CHANGELOG
[ ] Prefer parity tests over assuming intrinsification quality
[ ] Do not add a runtime probe for a compile-time API
```
/// Compile-time integer backend facts.
///
/// The Dart web target (`dart2js`) performs bit operations on **32-bit**
/// integers, while the VM, AOT and `dart2wasm` use 64-bit operations. Recipes
/// that shift values wider than 32 bits must branch on [kWebBitOps]; the flag
/// is a compile-time constant, so the unused branch is removed from the
/// generated code on each backend.
library;

/// True when bit operations are limited to 32 bits (`dart2js`).
///
/// `dart.library.js_util` is available exactly on the JavaScript compilers:
/// false on the VM/AOT and on `dart2wasm`, true on `dart2js`. This is a
/// compile-time environment declaration, not a runtime probe.
const bool kWebBitOps = bool.fromEnvironment('dart.library.js_util');

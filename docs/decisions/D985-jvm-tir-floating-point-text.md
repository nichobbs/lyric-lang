# D985: `toString` of `Double` and `Float` is lowered from TIR on the JVM (docs/70 phase 4b, slice 22)

Status: accepted; shipped. Slice 22 of the plan of D930.

## Decision

The text of a `Double` or `Float` is .NET's, not Java's (D-progress, #4688: a whole value has no ".0", a large one is `1E+20`). The AST lowering emits the `String.valueOf` call and a 300-instruction normalisation inline at each use, over its own function context (`emitNormalizeFloatingString`), which `Jvm.TirLower` cannot reach (it must not import `Jvm.Codegen`, D930).

The code generator therefore emits the same sequence once per package as two static helpers, `__lyricDStr(double)String` and `__lyricFStr(float)String` (`makeFloatingStringHelperFunc`, beside `__lyricCharAt` and `__lyricToChar`, each only when the package calls it), and the TIR lowering calls them: it marks the helper through `TirLowerEnv.emitted.helpers` (D983), which the code generator drains into `usedRuntimeHelpers`. The same channel carries the other helpers (`toChar`, `toNat`, `await`) when their slices come.

## Verification

`scripts/ci/jvm-via-tir/floats.l` (`1500`, `0.5`, `0.30000000000000004`, `-2.5`, `300`, `1E+20`) lowers 3 of 3 functions with the AST path's output.

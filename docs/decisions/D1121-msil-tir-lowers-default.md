# D1121: `default()` is lowered from TIR on dotnet for scalars and reference types (docs/70 phase 4c, part 6, slice 8)

**Status:** accepted; implemented.

## Decision

`default()` is the zero value of the node's type, as the AST lowering emits it for the expected type: the number zero for `Int`, `Long`, `Double`, `Float`, `Bool`, `Char` and `Byte`, `null` for a `String`, a class, an array or `object`. A struct (an `extern type` of a value type) needs `initobj` on a local and a closed generic type needs its own zero, so those fall back with the reason.

## Verification

`scripts/ci/msil-via-tir/builtins2.l` reads the zero of an `Int`, a `Double` and a `Bool`.

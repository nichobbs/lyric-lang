# D1343: the MSIL TIR lowering gives the `ValueTask<T>` result of an extern stub its closed type (docs/70 phase 4c part 17)

**Status:** accepted; implemented. Extends D1163 and D1341.

## Problem

`Std.HttpHost`'s `socketsSetConnectCallback` and the stub whose result is `ValueTaskOfStream` stayed on the AST path with "an extern stub: a result type with no MSIL type" and "a function-typed parameter with a result that has no MSIL type". The checker keeps a bracket-suffixed alias such as `ValueTask<Stream>` as a host type with its argument; `externRetTyOfTirMsil` looked for a `ValueTask` only in a host type with no arguments (the unsplit name), so a result of it had no type.

## Decision

`externRetTyOfTirMsil` also reads a host type with arguments: its bracket-suffixed CLR name (`hostBracketFqn`, D1341) goes to `valueTaskTypeOfFqnMsil`, the function the AST front half uses, so the stub's result and the result of a function-typed parameter get the closed `ValueTask<T>` value type. The stub is still compared with the AST's (`externStubsAgree`). A `ValueTask` as a local or a parameter of a Lyric function is a separate gap (the host struct has no type in `msilTyOf`) and stays on the AST path.

## Verification

`scripts/ci/msil-via-tir/valuetask_stub.l` (2 of 2 from TIR; before, the stub fell back). The census of the standard library bundle loses the two `Std.HttpHost` stub fallbacks.

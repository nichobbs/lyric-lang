# D1375: a per-package build registers the `internal` functions of a standard-library package for its siblings (docs/70 phase 4c part 20)

**Status:** accepted; implemented. Extends D432 and D1205; removes a tolerated reason of D1317.

## Context

`Std.Tls` declares `internal` raw-handle accessors (`Identity.rawHandle`, `Certificate.rawHandles`) that the TLS kernels (`Std.TcpHost`, `Std.HttpHost`, `Std.HttpServer`) call. The checker shows them to the other standard-library packages (D432) and every function is emitted `Public | Static` (D1205). In the bundle build the call resolves in-assembly, but in a per-package build `registerStdlibFunc` registered `pub` functions only, so the sibling's assembly had no entry for the callee and the TIR lowering reported "a call of a function the code generator does not know: Std.Tls::...". Strict mode tolerated that reason (`strictTolerated`).

## Decision

`registerStdlibFunc` also registers a function with `internal` visibility. Importers other than standard-library packages never see such a function (the checker filter of D432), so no user program gains a callee; the hidden-export rule of D1205/D1345 is unchanged (an `internal` function is not marked `[LyricHidden]`). `strictTolerated` no longer names `Std.Tls::`.

## Verification

The per-package census of `Std.TcpHost`, `Std.HttpHost` and `Std.Tls` has no `Std.Tls::` fallback (five functions lowered that were on the AST path); `tcp_host_tls_tests.l` passes (28 of 28).

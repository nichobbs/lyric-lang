# D902 - The zero value of a record whose field defaults are expressions is built from those defaults

**Status:** accepted, implemented in `Lyric.Tir.Build` and `Lyric.Tir.Mono` (docs/70 phase 3c, §7.2; found by the native web census, phase 4a: `lyric-ws`'s `Ws.Kernel.Net` records, 21 functions); extends D887

## Decision

1. **The builder carries the built defaults.** `PackageBuild.fieldDefaults` maps a non-generic record's symbol id to the built default of each of its fields that declares one (`lock: WsLock = newWsLock()`, `limits: ServerLimits = defaultLimits()`), each converted to the field's type, with the declarations they reach added to the package's symbols. A record has an entry only when every default it declares built and converted: a partial set would let a zero value give a field its own zero where the declaration says otherwise. The propagate, unsigned, loops and contracts passes keep the field.
2. **Mono writes the zero from them.** `zeroExpr` (D887) builds the construction `R(f1 = ..., ...)` taking a field's built default, cloned with fresh node ids and rewritten like any body, ahead of its literal default (D887) and its own zero, so `T.default()` at such a record is `XConstruct` and no longer the built-in `default`. A record with no entry whose field has a non-literal default is still not marked a record and keeps the built-in (a record read from a package interface until phase 5).
3. D887's test that pinned the built-in for a non-literal default now pins the construction; `tir_mono_self_test.l` adds a record mixing a literal default, an expression default and no default.

## Not covered

A generic record's defaults (they mention its parameters) and the passes' work on a default expression itself: a default containing `?` or a contract-bearing call is cloned as built, before those passes, so a bundle that needs them in a default has to be checked once such a case exists.

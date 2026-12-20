# D1234: the MSIL census says whether a `no TIR body` AST specialisation copy has a `Tir.Mono` instance (docs/70 phase 3c part 12)

**Status:** accepted; implemented. Asked for by 4c part 11, as the proof strict mode needs.

## Decision

The `no TIR body` functions of the MSIL census are the copies the AST monomorphiser makes of a generic function (`twice__Int`, `isSome__String`); the TIR lowering looks a function up by package, name and arity, and the TIR holds the generic's instances under their own keys (`twice[Int]`), emitted from `Tir.Mono.instancesByPackage` into `<home>.__TirInstances` for same-package generics too. The copies are redundant once every caller is lowered from TIR. `TirCensus.instArgs` records, for each generic function `Tir.Mono` made an instance of, its name and the most type arguments of any instance; `tirCensusLines` then prints `no TIR body, AST specialisation copies: C of N have a Tir.Mono instance of the same generic` and one `uncovered copy:` line for each of the others. A copy is covered when its base name (before the first `__`) is a generic with an instance and it has at least as many `__`-separated parts as that instance has type arguments. The match only decides whether a copy may be dropped, never which instance a call reaches.

## Verification

`msil-via-tir-e2e.sh` requires the `generics` fixture's census to report every copy covered.

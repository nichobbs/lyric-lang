# D1383 - strict MSIL packages skip the AST monomorphiser by default and the opt-in switch is removed (docs/70 phase 4c part 19)

**Status:** shipped (completes D1382's removal condition, #10000)

`LYRIC_MSIL_SKIP_AST_MONO` is gone. A package skips the AST monomorphiser when it is strict (`TirLower.strictFor`: the toolchain's own packages by default, any package with `LYRIC_MSIL_TIR_STRICT=1`; `=0` turns strict mode and the skip off) and `astOnlyShapesMsil` finds nothing in its file that the typed IR does not lower. Strict mode is the one switch.

The three prerequisites D1382 named:
- Members of an `impl` of an interface with contracts (`lyric-testing`): the builder carries the clauses an `impl` inherits (D1032 from an interface of the file, D1170 from another package's interface) and marks a member whose clauses it could not read (`inheritsKnown`), as the JVM lowering already reads it. `tryMethodWith` refuses such a member, and the AST-side gate `ifaceMemberMayHaveContractsMsil`, which sent every member of an interface of another package to the AST lowering, is deleted.
- A generic call in a lambda of an AST-lowered owner (`lyric-ui`): lifted lambdas now carry their owner (`name/arity`) for every function, not only an `async` one, so the lambdas lifted out of a function the typed IR took are stubs (D1382's `tirTakenOwners`). What remains AST-lowered in `lyric-ui` is the members of its `protected` types.
- A lambda with an un-annotated parameter (`lyric-conformance`): the #1939 refusal is recorded as a diagnostic, not a panic, while an AST body is dead (`deadBodyOrPanicMsil`), so it is dropped with the rest when the typed IR took the owner and still fails the build when it did not.

Documented exceptions (`astOnlyShapesMsil`, removed as each lowering lands): a file that declares a `protected` type (its entries and functions are AST-lowered, and they call generics), and a file that declares an `async` generic function (`Tir.Mono` drops its instance until 4c part 21 builds its state machine from the `TFnDecl`; that session deletes the check). Such a package keeps the AST monomorphiser, as before.

`scripts/ci/msil-skip-ast-mono-e2e.sh` no longer sets a switch: it builds every `lyric-*` manifest in strict mode (30 build; the others do not build on dotnet at all) and runs the project and restored e2e scripts in strict mode. The `M0003|M0010` reject expectation is not yet tightened: it stays until the AST monomorphiser has no caller, which is the deletion of the MSIL AST lowering (a strict package skips the pass, so its `M0003` is `M0010`, but a non-strict package still runs it).

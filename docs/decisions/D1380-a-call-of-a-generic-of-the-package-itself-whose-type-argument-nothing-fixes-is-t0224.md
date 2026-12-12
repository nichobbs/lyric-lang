# A call of a generic of the package itself whose type argument nothing fixes is T0224 (docs/70 phase 5b part 4, D1380)

## Context

`noteUnsolvedCallNamed` records a call whose type argument neither its arguments, its expected type nor a written type argument fix, and `reportUnsolvedTypeArgs` turns each such site into T0224 (D339, D381, D383). It skipped a generic declared in the package being checked on the ground that the monomorphiser "reports what it cannot". With the typed IR that ground is gone: the checker leaves the argument (`None` for `Option[T]`) untyped, and the TIR builder is the first stage to meet it and reports `I0002 ... the checker gave no usable type for an expression the checker could not type: <error>`, an internal compiler error on user code. The same call of an imported generic was T0224 (corpus case `unpinned_type_argument`).

## Decision

A call of a generic of the package itself is recorded when a type parameter the arguments leave open is not mentioned by the generic's result type (`func noneOf[T](a: in Option[T]): Bool`, `func only[T](f: in (T) -> Bool): Bool`): nothing in the call's context can ever fix it, so it is the same T0224, with the same message and the same fixes (a written type argument or an argument that carries the type), as for an imported generic. A parameter the result does mention stays with the existing machinery: `emptyBox().orDefault(5)`, `val b = newList()` and the hoisted-receiver T0154 (#7844) are fixed or reported by what the later use says, and the same-package forms are accepted as before. An extern generic with no origin package stays unrecorded (D356).

## Consequences

`noneOf(None)` for `func noneOf[T](a: in Option[T]): Bool` is T0224 in the checker on every target. Pinned by the reject corpus case `unpinned_type_argument_same_package` (T0224, dotnet and JVM) and by the same-package cases beside the imported ones in `typechecker_self_test.l`.

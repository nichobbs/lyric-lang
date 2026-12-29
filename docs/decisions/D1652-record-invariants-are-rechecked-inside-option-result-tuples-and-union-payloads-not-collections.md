# D1652 - Record invariants are re-checked inside Option, Result, tuples and union payloads, not collections (#7222)

**Status:** shipped

## Context

D284/D507 re-check invariants at a public boundary for a value named directly in a
signature. A broken record held in `Option[T]`, `Result[T, E]`, a tuple or a union
case crossed unchecked. Checking every element of a `List` or `Map` costs time
proportional to its size at every public crossing.

## Decision

Owner ruling on #7222 (2026-12-29): "bounded containers".

1. A public boundary re-checks invariants of values held in `Option`, `Result`,
   tuples and union payloads (any union, nested in any combination). The work of a
   crossing is bounded by the declared types, not by the size of a value.
2. `List`, `Map`, arrays, `slice` and other collections are not checked. This is the
   rule, not a gap.
3. A union that holds its own type (`Chain.More(next: Chain)`, or mutually) has its
   payloads checked once: the recursive payload is not entered again. The walk also
   stops after 8 nested unions, which bounds polymorphic recursion.
4. Record fields are not walked: a record that holds an invariant record is checked
   for its own invariant only.
5. Entry checks cover only types of other packages (the declaring package may hold a
   broken value internally); exit checks (result, `inout`, `out`) cover every type, as
   for a direct value.

## Implementation

`Lyric.Tir.Contracts.boundaryChecks` builds a `match` over the value that calls the
construction checkers (`nestedChecks`), so MSIL, JVM and native share it. Union case
payloads come from `TirBuild.unionShapes` over the built packages; a generic carried
from a built library (D1237) gets the same checks through
`TirBuild.planCarriedChecks`, which now plans the checkers of the types inside
containers.

## Verification

`examples/invariant-boundary` (dotnet and JVM) and
`llvm_invariant_boundary_self_test.l` (native): broken values in `Option`, `Ok`,
`Err`, a tuple and a union payload are caught on entry, result and `inout`; a `List`
and a recursive payload are shown unchecked.

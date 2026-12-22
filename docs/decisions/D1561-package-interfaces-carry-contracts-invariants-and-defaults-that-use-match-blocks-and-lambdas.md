# D1561: package interfaces carry contracts, invariants and `pub` defaults that use `match`, value blocks and lambdas (docs/70 phase 5b, #10299)

**Status:** accepted; implemented. Narrows the gap D1548 marks with `I0008`.

## Context

`contractCarriable` and `defaultCarriable` rejected `match`, blocks, lambdas and interface method calls, so a restored generic with such a contract or invariant could not be specialised, and such a `pub` default was recorded without its expression (the consumer fell back to the contract metadata). lyric 0.7.16 accepted all of them.

## Decision

1. `contractCarriable` accepts `match`, value blocks of bindings and expressions, lambdas, interface and indirect calls, interpolation and ranges; `defaultCarriable` is the same set. The body codec already wrote these, so format 14 is unchanged.
2. A clause or default placed in a consumer takes fresh ids for every node, pattern, statement and declared local (`Walker.localId`, `Walker.nodeId`; `placeClause`). The producer builds defaults with its dependencies' defaults in scope, and settles a record field's lambda default at the field's type.
3. A protected type adds no boundary check (D507: it checks its invariants at each entry return), so a generic protected type no longer holds a generic back.
4. A `pub` parameter or field default that still cannot be carried (a loop, `return`, `var` or another statement, or one that mentions a generic record's parameters) is `I0015` in the library. A protected type's field defaults are excluded: its constructor applies them. A dot-named function's defaults (`func Owner.name`) are also excluded: the interface does not record them yet, and a consumer takes them from the contract metadata (#10319).
5. A contract with a statement that is not carried stays `I0008` in the consumer (D1548).

## Verification

`scripts/ci/carriable-interface-e2e.sh`, run from `private-helper-carry-e2e.sh` (dotnet), and the jar-restored case in `jvm_stdlib_compiled_bundle_self_test.l` (JVM).

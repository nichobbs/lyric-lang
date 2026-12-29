# D1595: native reachability reads contract clauses; the bundled stdlib is not elaborated on the AST (docs/70 phase 3c)

**Status:** accepted; implemented (#8613).

## Context

The native bridge prunes the bundled standard library to the functions a program reaches, walking AST bodies. It elaborated each bundled package on the AST (`elaborateFileWithInterfaces`) only so that walk would see what contract clauses call; the clauses themselves are lowered into the typed IR by `Lyric.Tir.Contracts`.

## Decision

- `collectFnBodyKeys` walks a function's `requires:`, `ensures:` and `when:` clauses along with its default arguments and body.
- The native bridge no longer elaborates bundled stdlib packages on the AST.
- Calls that only the elaboration of a package's own file adds (interface-inherited clauses and invariant boundary checkers) are still covered for user files by their elaboration, which goes away in the next step together with a walk over the typed IR for them. The bundled stdlib elaborated no inherited clauses and has no invariants.
- `scripts/ci/native-reachability-e2e.sh` checks that `Std.Char.isAscii`, which only an `ensures:` clause calls, is lowered.

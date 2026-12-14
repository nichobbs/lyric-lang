# D1408: an `impl` member of a protected type is built with the type's invariants and lowered as its locked entry on the JVM (docs/70 phase 4b part 22)

**Status:** accepted; implemented. Extends D1397/D1398 (members of a protected type from the typed IR on the JVM) and D1392 (the MSIL model); first step of D1125's families.

## Problem

`mergeProtectedImpls` moves each method of an `impl Iface for P` block, where `P` is a non-generic protected type of the file, into `P` as an `entry`. The AST lowering then gives it the instance lock, the invariant re-check and the barrier wake-up. The typed IR keeps the member as an `impl` member of `P` without the type's `invariant:` clauses, so `tirFirstProtectedMember` (which asks for a member declared in the type's body) found no body: about 30 of the 36 `no TIR body` fallbacks of the JVM census (`InProcessCacheStore`, `InProcessSessionStore`, `InProcessDeadLetterStore`, and the `Tally`, `Meter`, `Ledger`, `Bucket` and `Acc` test types). Lowering them as plain `impl` members dropped the invariant check (`protected_iface_impl_contracts_self_test` case 2 failed).

## Decision

`Tir.Build.memberSites` gives an `impl` member whose target is a non-generic protected type of the file (and whose block is non-generic) that type's `invariant:` clauses and its visibility (`typePublic`), and no public-boundary flag: the AST path treats the moved method as an entry, not as an `impl` boundary member. `Contracts` then elaborates the invariants as it does for an entry. `Jvm.TirLower.tirTryProtectedMember` asks for the member declared in the type's body and, when the type has none of that name, for the `impl` member, lowered with the same `synchronized` body and the same wake-up of the type's barriers (`notify` is decided from the type's own barrier members). The member's clauses inherited from the interface (D1032, D1170) are the builder's, and a member whose clauses are not known stays on the AST path.

## Verification

`scripts/ci/jvm-via-tir/protectedimpl.l` (7 of 7 functions from TIR, identical output on both lowerings): an `impl` member with the interface's `requires:` rejected before any change, the type's invariant failing on the way out, and a spawned `entry` with a `when:` barrier woken by an `impl` member. `protected_iface_impl_contracts_self_test` and `protected_iface_impl_self_test` run on both targets.

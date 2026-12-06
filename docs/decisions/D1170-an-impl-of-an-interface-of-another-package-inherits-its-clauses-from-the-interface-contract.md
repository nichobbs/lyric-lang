# D1170: an `impl` of an interface of another package inherits its `requires:`/`ensures:` clauses from the package interface's contract (docs/70 phase 5b, slice 1)

**Status:** accepted; implemented. Extends D1032 (same-file inheritance) and D1180 (contracts in the interface); the cross-package half of #9737.

## Context

An `impl` member asserts the clauses of the interface method it implements (docs/01 §6.1.1). D1032 builds them for an interface declared in the same file, from the AST. For an interface of another package the TIR builder had no source to read, so the member was built without them, and the JVM TIR lowering kept every such member on the AST path (the `an impl method of an interface method with contracts` fallback, #9737).

## Decision

1. The package interface records the contract of **every** method of a non-generic interface (not only the ones with clauses), so a consumer can tell "no clause" from "not recorded". `IfContracts` gains `postComplete`: a caller may ignore an `ensures:` the interface could not record, an `impl` that inherits it may not (format 9, in place: no format-9 artifact has shipped).
2. `readCarriedMethodContracts` reads an interface method's contract from the interface of its package (`FcUnknown`, `FcNone` or `FcKnown`). A generic method, a generic interface, an interface with no registered interface (the standard library, loaded as source; a seed-built artifact), a contract with an unrecorded clause and a version-8 interface are `FcUnknown`.
3. `memberSites` resolves the interface of an `impl` that is not declared in the file and records the known contract on the `MemberSite`. The builder places each carried clause in the member: the interface method's parameter slots become the member's parameters by position, quantifier variables take locals of the member's own, every node takes an id of its own, and the clause text is the interface's with parameter names replaced by the member's (all at once; names after `.` and inside string literals are left alone), as D1032 does for same-file interfaces.
4. A member whose clauses are `FcUnknown` still builds, as it did before, and its `TFnDecl.inheritsKnown` is false. The JVM TIR lowering keeps such a member on the AST path (`an impl method of an interface whose contracts are not known`); a known interface lowers from TIR. `ifaceMayHaveContracts` now decides only for an interface of the file itself (3c's same-file split).
5. MSIL and native, which lowered these members without the inherited clauses, now assert them whenever the interface is known.

## Verification

`scripts/ci/tir-impl-inherits-e2e.sh` (a two-package JVM project: a satisfied call, a violated `requires:` and a violated `ensures:` through an interface, with the member's parameter named differently from the interface's, identical on `--no-via-tir` and `--via-tir`, and no fallback for the impl members); `iface_build_self_test.l` (interface method contracts, `postComplete`).

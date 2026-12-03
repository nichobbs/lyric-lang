# D1071: native finds a protected type's impl members under the bare name

Status: accepted (docs/70 phase 4a, #8613; follows D1013).

## Context

A protected type's members, an `impl` method's included, are registered by the AST path under `<package>.<owner>.<name>/<arity>` (D1013), not under `<package>.<owner>.<interface>.<name>`. The TIR lowering looked an impl member up by the interface-qualified key only, so a call to `Acc::$impl(Merger)::value()` had no IR name and the functions calling it stayed on the AST path.

## Decision

The lookup falls back to the bare-name key when the owner is a protected type, in both places the signature table is read (the member's own entry and the by-reference table). A non-protected impl keeps the interface-qualified key.

## Consequences

`llvm_self_test_self_iface.l` has no fallback for `Acc.merge.__inner`.

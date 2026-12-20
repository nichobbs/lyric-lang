# D1048: native protected impl members and async generic instances get an IR name from TIR

Status: accepted (docs/70 phase 4a, #8613; follows D1047).

## Decision

Two lookups from a TIR callee symbol to the AST path's IR name came up empty:

- **An `impl` member of a protected type** (`Acc::$impl(Merger)::value()`, called from another member of `Acc`): the lookup keyed the signature `Pkg.Acc.Merger.value/N`, but a protected type's members, impl members included, are registered under the bare name `Pkg.Acc.value/N` (D1013). Both lookups (the unit's own declarations and another package's) now fall back to the bare key for a protected owner.
- **An async generic instance** (`firstGenericAwait[Int]`): `registerTirInstanceFns` skipped every async instance, so a call from TIR had no name and its caller stayed on the AST path. An async instance now registers its AST copy's IR name in `asyncFns`, which `lowerAsyncCall` already reads; the copy stays the body (the instance has no lowered TIR body to replace it with, and the AST copy is the one the AST path's own callers use).

## Consequences

`llvm_self_test_self_iface.l` loses its three `Acc.merge.__inner` fallbacks; `hoisted_literal_shape_self_test.l` loses the `firstGenericAwait` call fallback. The same-named `pub func run()` of two packages (`llvm_self_test_impl_direct.l`) reports `no TIR body` from the builder and is 3c's.

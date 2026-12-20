# D1172: the package interface records the `impl` declarations of its public types (docs/70 phase 5b, slice 3)

**Status:** accepted; implemented. Extends D1171.

## Context

The checker reads which interfaces a dependency's type implements from `impl` items (`registerImplsFromItems`); the contract metadata carries each as an `impl Iface for Target {}` head. The interface of format 10 recorded no impl except the defaults of an impl method (D460), so interface-built items could not stand in for the contract's.

## Decision

1. A new declaration kind `IfKImpl` with detail `IfDImpl(typeParams, iface, target)` at the impl's DefPath (`Pkg::Target::$impl(Iface)`): the interface as a `TNamed` of the interface or marker with its type arguments, the target, and the impl's own generic parameters with their bounds. The impl's methods that declare a default keep nesting under that path.
2. A package records the impls whose target type it declares `pub` (or an extern type): the contract metadata's rule, so no impl visible to a consumer is lost and none is added. An impl of a type the package does not declare is not recorded, as before.
3. `Lyric.IfaceItems` rebuilds the `impl` item, and the census compares `impl <Iface> for <Target>` lines.
4. This extends format 10 in place: no artifact of format 10 existed before it, as D1170 did for format 9. A reader of an older artifact finds no impl declarations and so reads none.

# D1348: the MSIL TIR lowering calls the members of restored generic records and interfaces (docs/70 phase 5b part 4)

**Status:** accepted; implemented. Extends D1299 (the methods of generic types of the unit) to the generic types of other packages; part of #9923 ("Restored generics").

## Problem

A method of a generic record or interface that another package declares (`Box[Int].get()` with `Box` from a restored DLL, `Holder[Int].twice(5)`) stayed on the AST path:

- `a call of a generic function: RestoredGenericLib::Box::get(Box[T])`: `lowerCall` found no `genericMethods` entry for the member, because that table is built from the unit's own functions only (`genericMethodRegisterMsil` over `unit.pkg.funcs`). The AST lowering has the member's open signature (the type's own parameters as `MTypeVar`) from the restored declaration (`registerRestoredRecordMethod`, `registerRestoredIfaceMethod`) under `<class>/<name>/<n>`.
- `a call of a generic interface method the code generator does not know: HLib::Holder::twice(Self,T)` and `a local of type HLib::Holder[Int]`: the same for a restored generic interface, whose closed type `genericIfaceTy` took from the unit's own interfaces only.

## Decision

- `TirExtern` gains `ExGenericMethod(TirGenericMethod)` and `ExGenericIface(TirGenericIface)`. `externMethodMsil` answers the first for a method whose owner is in `genericTypeArity` (a restored generic record or interface; an in-bundle generic type of another package is in the table of the build's own packages' registrations, not here), through the same `genericMethodRegisterMsil` the unit's own methods use, so a method that is declared twice, takes an `out` or `inout` parameter, or returns `Self` stays on the AST path as before. `externOf` answers the second for a restored generic interface (`CodegenCtx.restoredGenericIfaces`, filled by `registerRestoredInterface`).
- `lowerCall` consults `externOf` for a call with type arguments when `genericMethods` has no entry, and for a call through an interface applied to arguments; `genericIfaceTy` consults it for a closed use of an interface.
- A generic record's `.copy` is lowered for a record of the build and a restored one (`lowerGenericRecordCopy`): the closed instance's fields are read through TypeSpec-parented MemberRefs (as `lowerGenericRecordField` does), the updated fields come from the new values and `newobj` builds the closed instance. A record with a list-typed field (an `array[N, T]` or `buffer[T]` has value semantics a plain read does not give) stays on the AST path.

## Verification

`scripts/ci/msil-via-tir-restored-e2e.sh` (in `compiler-self-tests-batch.sh`): a library built to its own DLL with a generic record, a generic interface with a default method and a generic invariant type; the application's functions are lowered from TIR (census: only `no TIR body`), the output equals the AST lowering's and the specified one.

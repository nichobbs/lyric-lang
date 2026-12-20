# D1046: the native collection intrinsics share one table, and alias type arguments are pinned by an e2e

Status: accepted (docs/70 phase 4a, #8613; #9370 items 4 and 5; follows D1044).

## Decision

The functions the TIR lowering replaces by name (`newList`, `newListWithCapacity`, `newMap`, `dictGetKeys`, `dictGetValues` of `Std.CollectionsHost`; `mapKeys`, `mapValues`, `mapGet`, `mapSize` of `Std.Collections`) were listed at two places in `llvm_codegen.l` (the per-unit and the instance registration), which D1044 had to edit twice. They are now one function, `tirCollectionIntrinsic(pkg, name)`, read by both. The per-unit registration used to list only `mapKeys` and `mapValues`; it now also registers `mapGet`, `mapSize`, `dictGetKeys` and `dictGetValues` of a generic original, which a monomorphised call never names (calls go through the instances), so the change is behaviour-neutral. The exclusion of those functions from on-demand instantiation (`instantiateTirFnInst`) is unchanged: it is a statement about the AST path's `lowerCall`, which goes with the AST path.

`scripts/ci/native-via-tir/aliasinst.l`, run by `native-via-tir-e2e.sh`, pins item 5's open question for aliases: `Box[Meters]`, `List[Label]` and `Option[Meters]` (where `alias Meters = Int`) name the same instances as their underlying types, every function lowers from TIR, and the output equals the AST path's. A refined type argument (`Box[Int range 0 ..= 9]`) still has no TIR body for the instance (3c) and a range-check conversion (4a part 20); the program leaves it out until those land, and the AST-copy name guess (`tirAstTypeKey`) goes with the AST path.

## Consequences

One place to add a collection intrinsic; a regression in alias-named instances fails the e2e instead of silently falling back.

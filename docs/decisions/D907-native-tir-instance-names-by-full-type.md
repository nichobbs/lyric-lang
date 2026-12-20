# D907: a generic instance whose AST name is shared is instantiated under its full type names

Status: accepted (docs/70 phase 4a, part 13; D520 slice 62).

## Decision

`Lyric.Mono.specFuncName` names a specialisation after how the source spelled its type arguments (`typeExprKey`, the bare name), so two instances over same-named types of different packages (`heading[Customers.List.Logic.Msg]`, `heading[Customers.Edit.Logic.Msg]`) both become `heading__Msg` and share one AST copy. That is a latent miscompile on the AST path whenever the two types differ in layout (it was silent in the UI app because both `Msg` are pointers); it is not a TIR problem, since TIR builds a distinct instance per type.

The native TIR lowering borrowed the AST copy's name for an instance (`registerTirInstanceFns`), so it could neither use the shared copy for both (the signature check in `tirTry` rightly refused it) nor name them apart. It now counts the AST-style names of all instances first (`tirAstInstName`); an instance whose name is used by more than one instance borrows nothing. A call to it takes the on-demand path (`instantiateTirFnInst`, `ensureFnInst`), whose name is built from the argument types' full IR names (`instIrName`) and so is injective.

Injectivity of instance names therefore does not rest on the AST spelling for any instance that can collide. The AST-name borrowing itself, and `tirAstTypeKey`/`instFns`, are deleted with the AST path in the flip (docs/70 §13 phase 4a), when TIR owns every instance name.

## Validation

`scripts/ci/native-via-tir/instnames/` (two packages with a `Msg` union and a `Msg` record, one generic `hold[T]`) prints the same through both paths and reports no fallback.

# The native TIR lowering names an instance at an extern generic type (docs/70 phase 4a, D897)

## What shipped

- `tirAstTypeKey` keys a `TExtern` argument as the AST monomorphiser spells it (`List_Int`, `Map_String_Int`).
- `scripts/ci/native-via-tir/externinst.l` and its `native-via-tir-e2e.sh` section.
- `==` and `!=` on lists and slices of scalars or strings through the synthesised `ensureListEq` (a `listEq` scan).

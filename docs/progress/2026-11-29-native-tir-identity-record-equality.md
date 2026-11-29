# The native TIR lowering takes `==` on a record with identity (docs/70 phase 4a, D895)

## What shipped

- `TirRecLayout.identityEq` (set in `llvm_codegen.l` for a non-generic heap record outside `heapValueRecords`) and the pointer-compare lowering of `IoEq`/`IoNeq` at such a record in `llvm_tir.l`; closes #9501.
- `scripts/ci/native-via-tir/identityeq.l` and its `native-via-tir-e2e.sh` section.

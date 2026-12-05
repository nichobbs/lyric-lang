# MSIL lowers slice `append`, `concat` and `slice` from TIR (D1103)

Docs/70 phase 4c, part 4, slice 7. The three slice builtins make a fresh array with an index copy loop (operands evaluated into locals first, refused while operands of an enclosing expression are on the stack), and `slice(start, end)` keeps the AST lowering's bounds panic. `slices.l` is now lowered 10 of 10; `slicebounds.l` compares the panic of both builds in `msil-via-tir-e2e.sh`. See D1103.

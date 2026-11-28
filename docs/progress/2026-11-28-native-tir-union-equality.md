# native: the TIR lowering takes == and != on unions (D892)

docs/70 phase 4a part 10. `==`/`!=` on a union call the code generator's synthesised `<union>.eq` (`lowerUnionEq` in `llvm_tir.l`, `ensureUnionEqOfType` in `llvm_codegen.l`), the same function the AST path uses. `inline_union_self_test.l` no longer falls back; a union with a by-value record payload, a record holding a list and identity `==` on a `var` record stay on the AST path.

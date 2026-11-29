# native: the TIR lowering takes == and != on unions (D892)

docs/70 phase 4a part 10. `==`/`!=` on a union call the code generator's synthesised `<union>.eq` (`lowerUnionEq` in `llvm_tir.l`, `ensureUnionEqOfType` in `llvm_codegen.l`), the same function the AST path uses. `inline_union_self_test.l` no longer falls back; a record holding a list, `==` on an instance of a generic record and identity `==` on a `var` record stay on the AST path (the last two need the equality kind in TIR, handed to 3c).

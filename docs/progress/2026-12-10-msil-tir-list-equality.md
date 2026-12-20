# MSIL on TIR: `==` and `!=` on lists of scalars, strings and unions (docs/70 phase 4c part 17, D1319)

Two lists compare by count and element (`Object.Equals` of the boxed elements) from TIR; a list of floating point, records, nested lists, sets or maps stays on the AST path. `Msil.Codegen.externStubsAgree`, the compiler closure's last function outside `no TIR body` and the tolerated host-kernel shapes, lowers. Pinned by `scripts/ci/msil-via-tir/list_eq.l`.

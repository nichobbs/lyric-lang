# A plain assignment to a range-typed local lowers from the typed IR on dotnet (docs/70 phase 4c part 16, D1309)

`c = c + 1` and `c = n` on a `var c: Int range 0 ..= 3` lower from TIR with the AST path's `RangeViolated` text: the variable's name is read off its `var` declaration (`LamState.names`), so the builder records nothing new. `rangearith.l` is now a `check_fixture` (5 of 5 functions). A compound assignment to a refined local, an assignment to a refined field or element and a refined parameter or result stay on the AST path.

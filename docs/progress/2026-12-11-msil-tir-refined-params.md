# MSIL on TIR: inline range parameters and results (docs/70 phase 4c part 18, D1356)

A function with an `in` parameter or a result of an inline range type lowers from TIR: the parameter is checked on entry and the result at its positions, with the AST path's panic text. Pinned by `refined_params.l` and `refined_param_bad.l`. Remaining on the AST path: `out`/`inout` range parameters, compound assignment to a range-typed place.
A compound assignment to a field of a generic record lowers from TIR (D1357, `scripts/ci/msil-via-tir/generic_compound.l`).

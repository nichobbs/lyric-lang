# MSIL on TIR: strict mode is on for every package (docs/70 phase 4c part 32, D1404)

`TirLower.strictFor` is true for every package unless `LYRIC_MSIL_TIR_STRICT=0`: a function the typed IR refuses is `I0004` in a program of any package, not only in the toolchain's. Two refusals the single-file sweep found are lowered (`==` on arrays of identity records; a scalar slice through an erased function value with operands pending); the one left in the fixtures, `==` on arrays of host `Map`s (#10149), is the program `strict_refused.l` pins `I0004` with. `strictTolerated` is unchanged (step 2).

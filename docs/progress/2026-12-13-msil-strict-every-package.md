# MSIL: strict mode is on for every package (docs/70 phase 4c part 19, D1403)

`TirLower.strictFor` is true for every package unless `LYRIC_MSIL_TIR_STRICT=0`: a function the typed-IR lowering refuses fails the build with I0004, and no package runs the AST monomorphiser. The book's CLI reference and the docs/70 status paragraph say so; `msil-via-tir-e2e.sh` now requires the refusal for a program of an ordinary package. A compound assignment to a `Map` element lowers from the typed IR (`map_compound.l`).

# JVM on TIR: a boxed host primitive, a `Unit` field, an `inout` parameter captured by value (docs/70 phase 4b part 16, D1324-D1326)

Three long-tail constructs of #9921 and #9918 lower from TIR. Fixtures `hostprimbox.l`, `unitfield.l`, `captureinout.l`; census before: one `a host call whose result is not the Lyric type's representation` (`extern_upcast_jvm_self_test`), one `a Unit field` (`unit_value_self_test`), one `a captured out or inout parameter` (`inout_aliasing_self_test`).

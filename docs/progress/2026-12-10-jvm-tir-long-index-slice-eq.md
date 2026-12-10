# JVM on TIR: an `inout` array element with a `Long` index, `==` on slices (docs/70 phase 4b part 16, D1323)

Two single constructs of #9919 lower from TIR: an indexed `out`/`inout` place takes every array index type, and `==`/`!=` of slices compares the references. Fixture `longindexslice.l` (4 of 4); census before: `inout_array_element_self_test` and `fixed_array_self_test` each listed one of these.

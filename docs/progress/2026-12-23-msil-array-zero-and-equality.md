# MSIL typed-IR lowering: arrays of distinct scalars and of generic unions (docs/70 phase 4c part 24, D1430)

The zero value of `array[N, Cents]` (a distinct scalar) and `==` of arrays of `Option[...]` lower from TIR. Fixture `scripts/ci/msil-via-tir/array_distinct_option.l`. `==` of arrays of records and the copy of a generic record whose list field may be an array remain on the AST path (#10045).

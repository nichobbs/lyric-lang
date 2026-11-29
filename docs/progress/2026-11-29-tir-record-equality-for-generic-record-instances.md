# TIR record equality for generic record instances (docs/70 phase 3c, D889)

## What shipped

- `Lyric.Tir.Build`: a generic `__lyric_eq_R` template per generic record, and `recordEqStep` reads the fields of a generic record at the arguments of the value's type.
- `Lyric.Tir.Mono`: `==`/`!=` at an instance of a generic record, through a type parameter, calls the template instantiated at the instance's arguments when they compare plainly.
- `tir_mono_self_test.l` and `scripts/ci/native-via-tir/recordeqgeneric.l` cover it; `Float`/`Double` and shape-compared arguments keep `IoEq`.

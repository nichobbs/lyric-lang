# 2026-12-11: MSIL on TIR lowers `assert` without a message (D1365)

`assert(cond)` lowers from the typed IR on `--target dotnet`, panicking with "assertion failed". A local census of the 37 libraries, the examples and the self-tests lists, outside test packages and the work in flight (refined parameters, `Option.value`, host `toString`, restored generics), only a slice passed through an erased function value besides. Fixture `scripts/ci/msil-via-tir/assert_plain.l`. See D1365.

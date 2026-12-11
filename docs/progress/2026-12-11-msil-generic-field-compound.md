# 2026-12-11: MSIL on TIR lowers a compound assignment to a field of a generic record (D1364)

`c.v += 1`, `c.v *= 3` and `c.v += "!"` on a field of a generic record lower from the typed IR on `--target dotnet`. Fixture `scripts/ci/msil-via-tir/generic_field_compound.l`. See D1364.

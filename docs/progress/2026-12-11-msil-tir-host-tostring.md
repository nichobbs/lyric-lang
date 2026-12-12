# 2026-12-11: MSIL on TIR renders `toString` of a host value type (D1363)

`toString` of a `DateTime` (ISO "o" form) and of other host value types (invariant culture through `IFormattable`) lowers from the typed IR on `--target dotnet`. Fixture `scripts/ci/msil-via-tir/host_tostring.l`. See D1363.

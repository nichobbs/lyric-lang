# 2026-12-11: MSIL on TIR renders `toString` of a host value type (D1363)

`toString` of a `DateTime` (ISO "o" form) and of other host value types (invariant culture through `IFormattable`) lowers from the typed IR on `--target dotnet`. Fixture `scripts/ci/msil-via-tir/host_tostring.l`. See D1363.

Part 20 follow-up: a `Decimal` (any host value type with `IFormattable`) is pinned by `host_tostring`; the `IFormattable` token is guarded against an unregistered type reference, the `MClassRef` `DateTime` arm is gone (it fails instead), and the branch target that makes the code live again is commented.

# D1363: the MSIL TIR lowering renders `toString` of a host value type (docs/70 phase 4c part 17)

**Status:** accepted; implemented. Extends D1314 (`toString` of the scalar kinds) and #2184, #2462 and #7902 (the culture-invariant forms the AST lowering pins).

## Problem

`lowerToString` refused every host value type ("toString on extern System.DateTime", #9923 "`toString` of host value types"), so a function that printed a `DateTime` or a `Decimal` stayed on the AST path.

## Decision

`lowerHostValueToString` mirrors `emitStackValueToStringMsil`: a `System.DateTime` is stored in a local and rendered with `ToString("o")` (the ISO round-trip form, `1970-01-01T00:00:00.0000000Z`); any other host value type is boxed and rendered through `IFormattable.ToString(null, CultureInfo.InvariantCulture)` when it has one, `Object.ToString()` otherwise, so a `Decimal` reads the same under every culture.

## Verification

`scripts/ci/msil-via-tir/host_tostring.l` (2 of 2 from TIR) and `datetime_tostring_self_test`, which an earlier attempt at this change broke.

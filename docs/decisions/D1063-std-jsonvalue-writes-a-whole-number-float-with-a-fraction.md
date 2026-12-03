# D1063 - `Std.JsonValue` writes a whole-number `JFloat` with a fraction

**Status:** shipped (#9069 item 3)

## Decision

`writeValue(JFloat(2.0))` wrote `2` on dotnet, because `Double.toString` there drops the fraction of a whole number, and `parseValue("2")` is `JInt` (D145: an integral literal in the i64 range is `JInt`; a fraction, an exponent or an integer beyond i64 is `JFloat`). A whole-number float did not round-trip its case, and the output differed by target (the JVM prints `2.0`).

`writeDouble` (shared by `writeValue` and `writeValueIndented`) now appends `.0` to the text of a double that has no `.`, `e` or `E`: `2.0`, `-3.0`, `0.0`; `1E+20` and `1.0E20` keep their exponent, which `parseValue` reads as `JFloat`. The writer is one source for dotnet, the JVM and native, and the rule depends only on the characters `toString` produced, so the output is the same wherever it differs only in how the target spells an exponent.

## Consequences

`json_value_tests.l` pins the text and the round trip of the case (`JFloat` stays `JFloat`, `JInt` stays `JInt`, in arrays and through the indented writer). `NaN` and `Infinity` are still a panic.

# D1247 - JVM TIR names an instance over a value argument `V<n>`, and refuses an array local with no zero value

**Status:** shipped

An instance of a generic over a value parameter (`first[3, Int]`, `doubledOf[3]`) is named by `Lyric.Mono` with one `__` segment per argument and `V<n>` for a value argument (`first__V3__Int`). `Jvm.TirLower.astTypeKey`, which spells a type argument of a DefPath key as the AST lowering's instance name does, had no form for a bare number, so a call of such an instance was "a call of a function the code generator does not know" and stayed on the AST path (33 functions in the local census before D1231, which made the TIR copy a value-generic array read that is stored: D1199's first version named the instance and `fixed_array_self_test.l` tests 30 and 31 failed because the instance wrote its caller's array). A type argument of only digits is now `"V" + digits`.

Lowering the instances exposed a second gap, which the JVM lowering refuses instead of miscompiling: in a value-generic body, `var r: array[N, Int]` with no initializer has no zero value in the TIR (the checker records the zero only for an array of known length), so the local held `null` (`filledWith__V3` of `fixed_array_self_test.l` threw a `NullPointerException`). A `var` of array type with no initializer is now a fallback ("an array local with no zero value"); the builder gap is reported to the TIR builder's owner.

`scripts/ci/jvm-via-tir/valuegeneric.l` pins both: `first(r)` (instance `first__V3__Int`, a `[N: Int, T]` generic over `Ring[N, T]`) and `doubledOf(a)` (its caller's array stays `1` after the instance writes `d[2] = 6`) lower from TIR, 5 of 5 to 7 of 7 functions; `fixed_array_self_test.l` passes on the JVM with the lowering on.

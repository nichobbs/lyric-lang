# 2026-12-15: JVM via-TIR names value-generic instances `V<n>` (D1247)

docs/70 phase 4b, part 12, slice 3.

- D1247: `astTypeKey` names a value type argument `V<n>`, so `first[3, Int]` and `doubledOf[3]` are known to the code generator and lower from TIR (`valuegeneric.l` 5 of 5 to 7 of 7). The caller's array stays unchanged after `doubledOf` writes its own copy (D1231 put the copy node in the TIR). A `var` array local with no zero value (a value-generic body's `var r: array[N, Int]`, which the TIR builder gives no zero to) is a counted fallback instead of a `null` local.
- `fixed_array_self_test.l` on the JVM with the lowering on: 33 of 33 pass.

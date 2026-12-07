# 2026-12-14: JVM TIR binds a `Never` payload like a `Unit` payload (D1196)

docs/70 phase 4b, part 11, slice 3 (census group "a pattern binding of type Unit where V is wanted").

- `Jvm.TirLower.isUnitBinding` accepts a binding of type `Never`; `lowerTuplePattern` skips a tuple element that binds a `Unit` or `Never` value.
- Fixture `scripts/ci/jvm-via-tir/neverbind.l`: 7 of 7 functions lowered from TIR. `propagate_ctor_operand_self_test.l`: 45 of 55 before, 50 of 55 after; the census group (14 in the corpus run 47751410956) goes to zero for these forms.

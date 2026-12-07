# 2026-12-14: JVM TIR copies a record with an array field (D1197)

docs/70 phase 4b, part 11, slice 4 (census group "a copy of a record with an array field").

- `Jvm.TirLower.lowerCopy` decides copy-or-share of an `ArrayList` field from the declared field type (`declaredFieldTy`) instead of keeping the whole function on the AST path.
- Fixture `scripts/ci/jvm-via-tir/recordcopyarray.l`: 3 of 3 functions lowered from TIR. The corpus census listed the group as 16 functions in the three `jvm-tir-census-*` artifacts of main's run 47751410956 (3 and 4 in the two I read); the after-count comes from this PR's CI.

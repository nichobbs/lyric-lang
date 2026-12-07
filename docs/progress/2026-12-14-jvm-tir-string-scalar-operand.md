# 2026-12-14: JVM TIR lowers a `String` operator with a scalar operand (D1195)

docs/70 phase 4b, part 11, slice 2 (first remaining group).

- `Jvm.TirLower.lowerBinary` lowers `String + <Int|Long|Bool|UInt|ULong|Byte|Double|Float>` through `lowerToStringValue`; other operand types keep their fallback reason.
- Fixture `scripts/ci/jvm-via-tir/strconcat.l`: 8 of 8 functions lowered from TIR (no fallback; the fixture's `String + n` functions were fallbacks before). The corpus census before this change listed the group as 8, 4 and 11 functions in the three `jvm-tir-census-*` artifacts of main's run 47751410956 (plus 3 each for `ULong` and `Byte`); the after-count comes from the next full CI run.
- Slice 1 of this part (a shared release-elision helper) needed no change: the JVM, MSIL and LLVM bridges all call `ContractElaborator.releaseElides`, which has not moved into `Lyric.Pipeline`.

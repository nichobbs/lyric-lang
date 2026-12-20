# 2026-12-14: JVM TIR lowers the covariant and `Never`-function conversions (D1198)

docs/70 phase 4b, part 11, slice 5 (census group "a conversion").

- `Jvm.TirLower.lowerConvert` lowers `CvCovariant` and `CvNeverFn` as their operand's value; an unhandled kind is reported by name ("a conversion of kind CvCallback").
- Fixture `scripts/ci/jvm-via-tir/convs.l`: 8 of 8 functions lowered from TIR. `covariant_conversion_self_test.l`: 28 of 28 after; `func_val_local_rettype_self_test.l`: 14 of 14; `lyric-stdlib/tests/task_tests.l`: 32 of 32. The corpus census listed the group as 32 functions across the three artifacts of main's run 47751410956; the after-count comes from this PR's CI.
- Left: `CvCallback` (10 functions in `extern_callback_self_test.l`), named by the new message.

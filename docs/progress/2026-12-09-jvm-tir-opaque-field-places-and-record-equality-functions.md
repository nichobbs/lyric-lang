# JVM on TIR: opaque field places by reference and the record equality functions (docs/70 phase 4b part 14, D1263, D1264)

Two families of the strict-mode refusals lower from TIR. A `var` field of an opaque type passed as an `inout` argument is read and written through the type's `$name()` accessor and `$name(v)` setter (D1263). The structural-equality functions the TIR builder writes for records (`__lyric_eq_<Record>`), which the AST function list never had, are lowered from the TIR under their own names, and their callers link to them (D1264); this is the first slice of the TIR-driven function list.

Fixtures: `scripts/ci/jvm-via-tir/opaqueinout.l` (5 of 5 from TIR) and `recordeq.l` (3 of 3), both run against the AST path's output by `scripts/ci/jvm-via-tir-e2e.sh`.

Census (programs): `projectable_jvm_self_test.l` 1 fallback before, 0 after. The e2e corpus's own fallbacks (4 of 660 functions) are the next slice. The full 195-step `compiler-self-tests-jvm` census is a multi-hour run on one core and has not been completed this session; the 69-file figure of about 45 fallbacks from part 13 is the working baseline.

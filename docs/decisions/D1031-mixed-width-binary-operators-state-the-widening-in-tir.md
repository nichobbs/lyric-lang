# D1031 - A mixed-width binary operator states the widening on the narrower operand in TIR

**Status:** shipped (regression pin; the behaviour landed with D890)

Issue #9078 reported that `Int + Long` left the `Int` operand without a widening conversion, so the native lowering emitted `add i32` over an `i64`. `unifyPrimOperands` (`tir/build/build_expr.l`) already converts the narrower operand through the checker's own `convertValue` on either side of the operator, so `i + l`, `l + i` and `l < i` build with an explicit `XConvert` and lower from TIR on native.

This entry adds the missing pin: the `mixed_width_binary` fixture in `scripts/ci/tir-builder-shapes-e2e.sh` builds with `--verify-ir` (every body built, verifier clean) and runs, so a regression of the widening fails CI. Native lowers the same program from TIR (1 of 1 functions).

# 2026-12-14: JVM via-TIR lowers named distinct and range types (D1192)

docs/70 phase 4b, part 10, slice 2.

- Named distinct and range types (the wrapper class of `lowerDistinctType`) are a JVM type of the TIR lowering; `T.from`, `T.tryFrom`, the conversion to the underlying type and `toString` of a value lower from TIR. About 50 functions of the first census stayed on the AST path for these (#9736).
- An inline range `in` parameter is checked on entry instead of falling back; arithmetic on an inline range type lowers.
- Fixture `scripts/ci/jvm-via-tir/distinct.l`.

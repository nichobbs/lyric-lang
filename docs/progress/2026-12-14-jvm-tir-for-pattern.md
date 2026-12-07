# 2026-12-14: JVM TIR binds a destructuring pattern of a `for` loop (D1223)

docs/70 phase 4b, part 11, slice 10 (census group "a for loop pattern").

- `Jvm.TirLower.loopDeclSlot` / `loopBindPattern` replace the per-loop "plain name or `_` only" slot logic of the list, array, generator, iterable and map loops.
- Fixture `scripts/ci/jvm-via-tir/forpattern.l`: 5 of 5 functions lowered from TIR; `tuple_pattern_binding_self_test.l` 26 of 26 (10 fallbacks before). The local census of main plus D1222 listed the group as 12 functions; the after-count comes from this PR's CI.
- The local census run (every self-test file that had a fallback in the last full CI census, built with `--via-tir`) also showed what is left for this part: "no TIR body" (45) and "a call of a function the code generator does not know" (33), both Mono-instance joins that are 3c's; `buffer[T]` types (18, three files); a `for` over a host `Iterable` (8); the producers of generators (never counted: they take their own AST branch).

# D897: the native TIR lowering names an instance at an extern generic type and compares lists

Status: accepted (docs/70 phase 4a, part 11; D520 slice 60).

## Decision

`tirAstTypeKey` keys an extern generic type argument (`List[Int]`, `Map[K, V]` and any other `TExtern`) as the AST monomorphiser (`Lyric.Mono.typeExprKey`) spells the source type: the surface name and its arguments joined by `_` (`List_Int`; `System.Collections.Generic.Dictionary`2` is the surface `Map`, any other extern the last segment of its name). A generic function instantiated at such an argument (`same[List[Int]](a, b)`) therefore finds the AST path's copy by name, so the instance and every function that calls it lower from TIR; before, `same[extern List`1[Int]]` had no IR name and its callers fell back ("a call with no IR name", "no TIR body"). The key stays a guess the caller checks against the names that exist (D520), so an extern the source spelled by an alias still falls back.

`==` and `!=` on two lists or slices of scalars or strings (a `Double` element follows D172) call the element-wise `i1 eq(i8*, i8*)` the AST path synthesises (`ensureListEq`): the lowering records a `listEq` scan in `env.needScans`, as it does for a union's equality (D892), and the code generator synthesises the function. Before, `==` at a list was "an operator on extern List", and so was every `same[List[T]]` instance.

Covered by `scripts/ci/native-via-tir/externinst.l` (instances at `List[Int]` and `List[String]`, and `==` on two `List[Double]`: the same output as the AST path, every function from TIR, a clean AddressSanitizer run in `native-via-tir-e2e.sh`). It is the native half of #9500's "List/slice through a type parameter".

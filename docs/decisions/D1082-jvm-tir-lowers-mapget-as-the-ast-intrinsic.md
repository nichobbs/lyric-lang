# D1082: the JVM TIR lowering lowers `Std.Collections.mapGet` as the AST lowering's intrinsic, and `==` of host values as `__lyricKeyEq`

Status: accepted (docs/70 phase 4b, part 6; #8613).

## Decision

`mapGet(map, key)` of `Std.Collections` is `Some(value)` when the map has the key and `None` otherwise. The AST lowering emits that directly (`containsKey`, then `Some(get)` or `None`) because the function's own body, a `tryGetValue` host call with an `out` argument, cannot run on the JVM. The TIR lowering reaches the same function as a generic instance (`mapGet[String,Int]`) that cannot be lowered, so a call of it was a fallback ("a function the code generator does not know"). It now lowers the call as the same intrinsic: the map and the boxed key wait in locals, `containsKey` picks the branch, `Std/Core/Option$Some` takes the value `get` returns. A `Map` that is not the `HashMap` form keeps the fallback.

The fixture `scripts/ci/jvm-via-tir/xgeneric.l` runs through both paths in `jvm-via-tir-e2e.sh`, with an instance of `isNone` of another package next to it.

## Host equality

`==` and `!=` of two host values (`extern type`s, such as the `AtomicBoolean` flags of `Std.Task`) lower as the null-safe `java.util.Objects.equals(Object, Object)`, negated for `!=`, as the AST lowering has it (Lyric `==` is value equality; a host class without its own `equals` is the same object). The fixture `scripts/ci/jvm-via-tir/hosteq.l` runs through both paths.

Correction (part 7): the helper is the package's `__lyricKeyEq`, D172's relation, not `Objects.equals`: a `List[Double]` holding `0.0` equals one holding `-0.0` and a `NaN` equals itself (`list_eq` D172 self-test, #8439).

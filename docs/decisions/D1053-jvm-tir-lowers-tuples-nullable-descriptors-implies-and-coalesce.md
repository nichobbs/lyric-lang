# D1053: the JVM TIR lowering covers tuples, nullable descriptors, `implies` and `??`

Status: accepted (docs/70 phase 4b, part 6; #8613).

## Decision

- **Tuples.** A tuple type is `Object` in a descriptor, as in the AST lowering; the value is an instance of the package's `__LyricTuple` (an `ArrayList` with structural `equals` and `hashCode`, `Jvm.Lowering.tupleClassName`), each element boxed. A tuple pattern, in a `match` or a destructuring `val`, reads each non-wildcard element by `get(i)`, unerases it to the element pattern's type and matches it. `__lyricKeyEq` and `__lyricTuple` are marked as used helpers, as the AST path does.
- **Nullable.** `T?` is `Object` in a descriptor. A reference lifted by `CvLiftNullable` is the same reference (`null` stays `null`); a nullable of a primitive keeps its fallback.
- **`implies` and `??`.** `a implies b` is `not a or b` (short-circuit); `a ?? b` is `a` cast to the result's type when it is not null, `b` otherwise.
- `isStdFn` also recognises an instance name that `astInstanceName` leaves unmangled because a type argument has a bracket or a space (`newList[slice[Byte]]`, `newList[extern java.lang.Thread]`), so `newList` and `newMap` of such a type are the `ArrayList` and `HashMap` constructors.

The fixture `scripts/ci/jvm-via-tir/tuples.l` runs through both paths in `jvm-via-tir-e2e.sh`.

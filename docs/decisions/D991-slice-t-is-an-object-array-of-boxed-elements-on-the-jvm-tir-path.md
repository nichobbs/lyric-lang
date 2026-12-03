# D991 - `slice[T]` is one JVM representation on the TIR path: `Object[]` of boxed elements (docs/70 phase 4b, slice 28)

**Status:** accepted; implemented for the lowering of slice values (items 1, 2 and 4); item 3 (the host-array conversion at a host call) is not implemented yet and a slice at a host call stays a fallback. Supersedes nothing; refines D1001 item 5 (generic bodies) only in that a slice of a generic element is no longer a reason to fall back.

## Context

About 4,500 of the JVM fallbacks that `--via-tir` leaves on the AST path name a slice (locals, parameters, results, fields, literals, `for` over `slice[String]`, `stringToUtfNBytes`). The AST lowering has several runtime shapes for one Lyric type, chosen by syntax and by hand-written narrowing:

- at every signature, record field and global boundary a `slice[T]` is `Object[]` (`typeExprToJvm`: `TSlice(_)` is `JArray(Object)`, D-progress for #5257's uniform boxed-array ABI), whatever `T` is;
- a bracket literal is always an `ArrayList` (`lowerListLiteralJvm`), so a `slice[T]` local initialised from a literal is `ArrayList`-backed at the value level, and `emitArrayToArrayListJvm` converts at the boundary (#5842);
- a host call returns the host's own array (`byte[]`, `File[]`), narrowed back by `applyIndexedElemOverrideNormalizingSlice` and `elemOverride`;
- `slice[Byte]` has a second element representation (docs/59: boxed `Byte` versus masked `int`).

The TIR carries the type of every expression, so the lowering needs no hand-written narrowing, but it needs one representation per `Ty`.

## Decision

1. **`slice[T]` is `Object[]`, and every element is boxed as the erasure pass (D-progress for docs/70 section 7.3) says an erased slot is boxed.** This is the representation the AST lowering already uses at every boundary a call can cross, so a function lowered from TIR and one that fell back to the AST path agree on every parameter, result, field and global; the representation inside a lowered function is the same one, with no `ArrayList` stage. `array[N, T]` is not decided here and stays on the AST path (it is typed, not erased).
2. **Element crossings are `Conv` nodes, as for a `List`.** A read of `xs[i]` is `aaload` yielding `Object`, and the erasure pass's `CvUnerase` casts or unboxes it; a store boxes first. `slice.length` is `arraylength`. `slice.append`, `slice.concat` and `slice.slice` are `java.util.Arrays.copyOf`/`copyOfRange` over `Object[]` (a fresh array, so a slice value is never aliased by an operation). A bracket literal whose TIR type is `slice[T]` builds an `Object[]` directly; one whose type is a `List[T]` stays an `ArrayList`.
3. **A host call's array crosses at the call.** `CvToSlice` (a host result used as a slice) converts the host array to `Object[]` by element boxing (`java.lang.reflect.Array.get` for a primitive array, a plain copy for a reference array); a slice passed to a host member whose parameter is an array converts the other way. This is the one place where the typed arrays of the AST lowering appear, and it is a conversion, not a second representation.
4. **`slice[Byte]` stays on the AST path** until the dual `Byte` representation is settled (docs/59 section 4): its fallback reason is named, so the census keeps counting it.
5. **An erased slot may hold an `ArrayList`: reading one normalises.** The AST path keeps the `ArrayList` a bracket literal builds when the slice goes into an erased slot (the field of a generic record, a type argument), so the premise that every boundary is an `Object[]` holds for typed signatures, fields and globals but not for an erased `Object`. Where the TIR lowering takes a slice out of an erased slot (`CvUnerase`, a loop element, a lambda parameter) it does not cast: a `List` is copied with `toArray()` and an `Object[]` is cast (`emitUneraseSlice`). Found by 3c part 8's structural `toString` helper reading `Box[slice[Box[Int]]]` built by an AST-path caller. The write side needs nothing: the AST path reads an `Object[]` where it expects either.
6. **The AST lowering is not changed.** Its boundaries already are `Object[]`; its local `ArrayList` shape is private to a function and is deleted with the lowering. The unification is therefore complete on the day the AST path is deleted, and until then the two paths are linked by the boundary conversions they already have.

## Tests

`scripts/ci/jvm-via-tir/slices.l`, run both ways by `jvm-via-tir-e2e.sh` with every function lowered from TIR: literal (including an empty one), index read, `length`, `append`, `concat`, `slice`, `for` over `slice[Int]`/`slice[Long]`/`slice[String]`/`slice[Bool]`, `slice[Double]`, a slice of slices, a slice field of a record and a slice passed to and returned from a function. Not covered yet: `stringToUtfNBytes` (a `slice[Byte]`, item 4) and a slice crossing into a function that stayed on the AST path (the boundary representation is the one the AST path already has by construction, but no fixture pins it yet).

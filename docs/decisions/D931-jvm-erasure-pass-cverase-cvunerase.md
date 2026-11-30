# D931: `Lyric.Tir.Erase` marks every crossing of an erased JVM slot with `CvErase` and `CvUnerase` (docs/70 phase 4b)

Status: accepted; shipped with the pass, the verifier rules and `tir_erase_self_test.l`. Part of the plan of D930.

## Decision

1. **Two conversion kinds, appended to `ConvKind`.** `CvErase` marks a value written to an erased slot and `CvUnerase` a value read from one. Both keep the operand's type on the node (`XConvert(CvUnerase, e)` has `e`'s type): the node says *where* a representation changes and the type says *to what*, so the verifier needs one rule each (the operand and the node have the same type) and none of its field, construction and call checks is relaxed. Their interface tags are 19 and 20, after `CvReinterpret` (18); no existing tag and no interface format version changes (D524 did the same for `CvCovariant`).

2. **An erased slot is a slot declared as a bare type parameter** (`value: T` of `Box[T]`, the payload of a generic union case, a parameter or result `T` of a generic function or of a method of a generic type) or a nullable one (`erasesToObject`). A slot that only mentions a type parameter (`items: List[T]`) is the same JVM class at every instantiation and is not marked. A use whose own type is still a type parameter (`b.value` inside a member of `Box[T]`) is not marked either: the value stays an `Object`.

3. **`Lyric.Tir.Erase` (`lyric-compiler/lyric/tir/erase/erase.l`)** rewrites a function bottom-up (`Lyric.Tir.Walk`) and marks: a field read of an erased slot (`CvUnerase`); a call whose callee's declared result is erased (`CvUnerase` on the call) and each argument whose declared parameter is erased (`CvErase`), for `Direct` and `Interface` callees; a construction's field values and a `.copy`'s updates; an assignment to an erased field; an element read of a list or map (`XIndex` of `IkList`/`IkMap`, always `CvUnerase`, since an `ArrayList` and a `HashMap` hold `Object`s at every element type); the elements of a list literal and a value assigned to a list or map element (`CvErase`). The pass reads the declared field and signature types from the symbol entries of the whole bundle. It is idempotent (a marker is its own answer and is not walked again) and is exposed as `Lyric.Pipeline.pipeEraseTir`, to run on the output of `Tir.Mono`.

4. **It does not depend on the mono policy.** A call of a generic function that was not instantiated is marked as an erased call; once the JVM instantiates generic functions (D930 item 5), those calls are `Direct` calls of instances with no type parameter in their signature and the pass marks nothing for them. The policy parameter of `Tir.Mono` is a separate change that lands with the generics slice.

5. **Patterns are the one place a marker cannot go.** A `TpCtor` or `TpRecord` sub-pattern over an erased payload slot binds an `Object`; the lowering unerases it to the sub-pattern's type from the declared field types of the symbol entry, the same table the pass reads. It never infers it from the scrutinee's type arguments.

## Verification

`lyric-compiler/lyric/tir_erase_self_test.l`: a construction, a field read, a field that only mentions a parameter (no marker), a copy, an assignment, a generic call (argument and result), a still-generic use (no marker), a union case, idempotence, and the verifier rejecting a marker that changes the type. Every output is run through `Lyric.Tir.Verify`.

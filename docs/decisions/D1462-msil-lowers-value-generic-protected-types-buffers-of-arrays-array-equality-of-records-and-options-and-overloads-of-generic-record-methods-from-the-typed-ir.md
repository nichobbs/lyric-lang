# D1462 - MSIL lowers value-generic protected types, buffers of arrays, array equality of records and options, and overloads of a generic record's methods from the typed IR (docs/70 phase 4c part 28)

**Status:** accepted; implemented. Extends D1413 (instances of value-generic types), D1403 (the strict census), D1430 (array equality), D226 (the copy-on-write buffer handle), D1299 (methods of generic types).

## Context

The strict census (`LYRIC_MSIL_TIR_STRICT=1`) over the compiler self-tests left four families that the typed IR refused: `Ring[T, N]` value-generic protected types (`value_generic_protected_self_test`), `buffer[array[N, T]]`, an array of buffers and `==` of arrays of records and of options holding arrays (`buffer_self_test`, `fixed_array_self_test`), the copy of a generic record that carries an array, and overloads of a generic record's method (`method_default_args_self_test`).

## Decision

- **Value-generic protected types.** A protected type over a value parameter is one class per length the program uses (`Ring[3]` is `Pkg.Ring__V3`, D169), unlike a record, whose instances share one class (D1413). The code generator registers the layout of each class and its members (`registerValueProtectedClassesMsil`), found from the classes the AST lowering registered. `msilTyOf` maps the type at its lengths to the class, a construction uses its layout, and a call of a member picks the member of the receiver's class (`perLengthCallee`). A type argument beside the length (`Slots[String, 2]`) makes the class generic over it (`Slots__V2` over `T`): it is instantiated by name, constructed as a generic record, and its members are called through the closed instance with the open signature (`valueGenericRecs`, `valueGenericMethods`). The members of each class stay the AST lowering's: the typed IR has one generic member that reads the length as a value parameter, which the MSIL lowering does not bind (the JVM lowering does, D1420).
- **Buffers of arrays.** `bufferElemTy` accepts an array element. Making a shared storage private copies its arrays with it (`emitBufferUnique`, D226), a write to an element array of a buffer (`rows[0][1] = v`) makes the storage private first (`makeBufferElementPrivate`, the JVM lowering's rule), and the copy of an array of buffers shares each buffer in turn (`emitListCopyEach`, which the copy of an array of arrays already was).
- **Array equality.** An array of records compares element by element through the record's `__lyric_eq_` function (D888, D1448); `Tir.Mono` adds the function to the output when an array of such records is compared (`noteArrayEqRecords`). An element that is an `Option` compares both-`None` or both-`Some` with equal payloads, a payload array element by element, where the `Equals` override of the case classes would compare it by reference.
- **Copy of a generic record.** A carried field whose declared type is an `array[N, T]` (also through the instance's own type argument) is copied, and a `buffer[T]` shared, as for a record of the unit.
- **Overloads of a generic record's method.** A method is registered by the parameter count of its typed function, which includes the receiver, so a method of another count is another method and the arity window no longer finds two (`genericMethodRegisterMsil`, `exact`).

## Verification

`scripts/ci/msil-via-tir/long_tail28.l`: output identical to the AST build and as specified, under `LYRIC_MSIL_TIR_STRICT=1`. Under strict mode `value_generic_protected_self_test` (6 tests), `buffer_self_test` (26), `fixed_array_self_test` (33) and `method_default_args_self_test` (17) build and pass; they refused 7, 4, 3 and 1 functions before.

## Remaining

The census still lists refusals of other families: `Map` values of tuples and for generic case fields, host `HashSet`, `ValueTuple`, `JsonDocument.Parse`, a generic host member (part 29), `List[Unit]` (#10092), and the shapes of part 27's open PRs (`ULong` index, zero of a host value type, a `Never` return, an `Int` module value read as `Long`).

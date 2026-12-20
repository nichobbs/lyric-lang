# D1067: native lowers heap-array zero values, deep array copies, aggregate array equality, buffer element writes, binding or-patterns and case-pattern destructuring from TIR

Status: accepted (docs/70 phase 4a, #8613; follows D1015 and D1017).

## Context

The whole-sweep census (`LYRIC_NATIVE_TIR_TRACE=1 scripts/ci/native-backend-self-tests.sh`) left a group of functions on the AST path because the TIR lowering refused one construct each: the zero value of an array held as a list, the copy of an array of arrays, `==` on arrays of anything but scalars, `buffer.toSlice`, a write through an array element of a buffer, an or-pattern that binds, a destructuring `let` of a case pattern, and generic instances at array types. Each was lowered correctly by the AST path, so each is part of the specification the TIR lowering has to meet before the AST path can be deleted.

## Decision

1. **Zero value.** `XZeroValue` of an array held as a list (its elements are heap records) is a list of `N` freshly built zero elements, pushed in a counted loop so no two elements share an instance. A zero element is a scalar, an inline array or by-value record of zero parts, or a heap record none of whose fields has a declared default, built field by field (`TirRecLayout.noDefaults`, set by the code generator). `lowerArrays` gives an array field the source left without a default a synthesised default (a call of the array-fill intrinsic); that default is not a declared one (`isSynthArrayZero`), so a record with such a field still has a zero value. A record with a real field default keeps its zero on the AST path.
2. **Copy.** `XArrayCopy` of an array whose elements are arrays held as lists copies each element array in turn; an array of inline elements keeps the runtime's list copy.
3. **Equality.** `==` and `!=` on an inline array compare structurally and unrolled over scalars, nested inline arrays, by-value records and inline unions (the union's synthesised `eq`); a float element is equal to itself when it is a NaN. An array of more than 64 elements or of any other element type stays refused.
4. **Buffers.** `buffer.toSlice` is a counted loop over the buffer's elements. `xs[i][j] = v` where `xs` is an array of buffers makes the element buffer private when another holder shares it (the list retains the copy and releases the shared buffer) before writing. A write to an array that is an element of a buffer (`rows[0][1] = 5`, also compound and `inout`) addresses the element in place after `uniqueBufferChain` made every buffer on the path private; before, the write went to a stack temporary and was lost.
5. **Patterns.** The alternatives of an or-pattern that binds share one slot per local: the locals are declared once (`declareSlot` reuses a slot while `LCtx.reuseSlots` is non-empty) and each alternative stores into them on its own block, the last needing no test because the arm's test already said some alternative holds. A destructuring `let` of a case pattern (`val Only(n, hue) = t`) binds each field as an owned local through `patBindOwned`.
6. **Generic instances at array types.** `tirInstArg` registers an `array[N, T]` argument at a known length as the inline `[N x T]` when the element is held by value and as the list otherwise.

## Consequences

`fixed_array_self_test.l`, `buffer_self_test.l` and `member_local_shadow_self_test.l` run on native with no fallback for these constructs (the `Long` array index is D1017's, and the leftover AST-mono copies `ident__ArrV4_Int` and `ident__ArrV3_Byte` disappear with the AST path). A heap record with a field default inside a zero-filled array still falls back; it is the zero value of a record with field defaults, which needs the default expressions carried to the lowering.

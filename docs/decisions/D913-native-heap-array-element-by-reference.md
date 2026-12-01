# D913: an element of an array held as a list passed `inout` or `out` lowers from TIR on native

Status: accepted (docs/70 §13 phase 4a, the remaining fallbacks).

## Decision

1. **Copy in, call, write back.** An array whose elements are not held by value (a `String` array is a list) has no element address. `byRefArgCopy` gives the callee a temporary: `inout` copies the element in (retained when it is a reference), `out` starts at the zero value. After the call `emitCopyOut` stores the temporary back through `lyric_list_set`, which retains the new element and releases the old one, and the temporary's own reference is released.
2. **Scope.** Scalar and reference elements. An aggregate element stays refused, so the function keeps its AST lowering.
3. **Not done: generic protected types.** A local of `Store[Int]` still falls back. The AST path instantiates the members of a generic protected type through its own machinery, not through `tirTry`, so lowering them from TIR needs a design of its own (instance symbols to the `Type.member.__inner.<arity><args>` names and their wrappers); tracked separately.

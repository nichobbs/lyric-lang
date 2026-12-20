# D912: a generic interface method's bare `Self` parameters and result lower on native

Status: accepted (docs/70 §13 phase 4a; closes the N0007 refusal of #9551 on the native backend).

## Decision

1. **The facts come from the signature.** A method with type parameters of its own has no row in the interface layout, so `Lyric.LlvmCodegen` reads which parameters (receiver aside) and whether the result are the bare `Self` (`TParam(iface, -1)`) from the method's `TSig` and keeps them by method symbol (`Ctx.ifaceSelfFacts`, `LlvmTir.TirSelfFacts`). `TirIfaceMethodRef.selfFacts` carries them to the call.
2. **Call side.** `lowerIfaceCall` gives such a slot the erased `i8*` for each `Self` parameter and result, as the plain-method path does: the argument's object pointer goes in, the result is reboxed with the receiver's own vtable.
3. **Vtable side.** A heap implementer's instance is already pointer-compatible, so its slot is unchanged. A by-value implementer's slot is a thunk: `genericByValueThunk` unboxes each `Self` parameter from its `__box<R>` and boxes a `Self` result.
4. **Still refused.** An `out`/`inout` `Self` parameter of a method with type parameters of its own stays N0007 (its cell protocol is not laid out per generic slot).

Supersedes the refusal recorded in D911 item 3 for the by-value and heap `Self` cases.

# D1177: a by-value record is a `Self` argument and a `Self` result of a bound interface call on native (#9828)

**Status:** accepted; implemented in the native lowering (`llvm_tir.l`). No language or format change.

## Context

A bound call `x.pk(y, c)` in `viaBound[T](..) where T: Pick`, with `pk(self: in Self, other: in Self, c: in Bool): Self` and `record Acc { n: Int }` (no `var` field, so a value record, D157), failed `--target native` with N0007: "a Self argument of the interface method pk that is not an interface value". `selfSlotArg` accepted an interface box or a plain reference but not a by-value record, which the monomorphised bound call passes as a struct value. The call's result had the matching problem: a `Self` result was always reboxed into an interface value, though the call's type after monomorphisation is the implementing record.

## Decision

1. The erased `Self` slot of a by-value implementer is the `__box<R>` the vtable thunk reads the record out of (#8010). `selfSlotArg` copies a by-value record argument into a fresh box through `byValueHeldBox` (shared with the upcast), passes it as the erased `i8*`, and the call holds the box until it returns, releasing it with the other held references.
2. A `Self` result whose call type is not an interface (a bound call, after monomorphisation) is the record itself, not an interface value: a heap record is the reference the thunk returned, which the caller owns; a by-value record is read back out of the returned box, which is then released (`unboxSelfResult`). A `Self` result whose call type is the interface is reboxed with the receiver's vtable, as before.
3. Pinned by two cases in `llvm_byvalue_record_self_test.l`, a by-value `Acc` and a heap `Acc { var n }`, run under AddressSanitizer: the bound call yields 11 and 5.

# D914: an async interface method with a bare `Self` argument lowers from TIR; an async `Self` result is a hard N0007

Status: accepted (docs/70 §13 phase 4a, the remaining fallbacks).

## Decision

1. **A `Self` argument is not a reason to refuse.** The layout marked every async interface method that mentioned `Self` as not plain, so a call through an interface value stayed on the AST path. The call's argument loop already unboxes a bare `Self` parameter before the async branch awaits the returned task, and the vtable slot is the same on both paths, so only an async method with a `Self` result or an `out`/`inout Self` parameter stays not plain.
2. **An async `Self` result is refused with a diagnostic.** The task's value would have to be reboxed with the receiver's vtable, which the await path does not do; the AST path failed with a slot-read N0007 that named neither the method nor the interface. `lowerIfaceCall` now raises N0007 (`an async method that returns Self is not supported`) through `refuseVia`, only for an interface-value receiver, as D911 item 2 requires.

`llvm_self_test_async.l` pins both, the first with a heap and a by-value implementer under ASan.

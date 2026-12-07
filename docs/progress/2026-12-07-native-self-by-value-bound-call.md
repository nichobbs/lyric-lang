# 2026-12-07: native passes and returns a by-value `Self` through a bound interface call (D1177)

- `selfSlotArg` boxes a by-value record argument for the vtable thunk and the call releases the box; `unboxSelfResult` turns the thunk's erased `Self` result back into the record when the call's type is the implementer.
- Two ASan cases in `llvm_byvalue_record_self_test.l` (by-value and heap `Acc`).
- Issue #9828.

# D1043: native async results and tasks of by-value records and inline unions lower from TIR

Status: accepted (docs/70 phase 4a, #8613; follows D1042).

## Decision

The strict census showed `an async result of this type` and `a task of #N` for an `async func` returning a by-value record or inline union, and for the `Task[...]` of such a result (`llvm_byvalue_record_self_test.l`, `llvm_inline_union_self_test.l`). The task kernel stores a 64-bit slot per result, so a by-value aggregate travels boxed (the same `__box<T>` a list element uses, D185).

- `emitTaskComplete` boxes an aggregate result (`boxAgg`) and moves the box's only reference into the task with the reference flag set, exactly as the AST path's `boxByValue` does; the box is not registered as a statement temporary, because the task owns it.
- `taskType` no longer refuses a struct element, so `Task[R]` and `Task[U]` of by-value types register through the same need/retry protocol as reference results.
- An await reads the result back through `fromBoxSlot`, a copy, so nothing borrows from the task's box.

## Consequences

The by-value async cases of the two self-tests lower from TIR; their reference-count behaviour (task destructor releasing the box) is checked by the existing ASan cases.

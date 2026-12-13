# Native: a protected entry checks `requires:` before waiting on its `when:` barrier (#10009, D1399)

On `--target native` an entry with both `requires:` and `when:` waited on the barrier first, so a false precondition hung the program instead of raising `PreconditionViolated` (docs/08 §8.2: `requires:`, then the barrier, then the body; MSIL and JVM already did this). `Lyric.LlvmTir.assembleFn` now lowers the body through `lowerBodyAfterRequires`, which emits the barrier wait after the leading `requires:` assertions and lowers the `old(..)` snapshots after the wait. `Tir.Contracts` is unchanged.

Tests in `llvm_project_self_test.l`: the issue's repro fails with `PreconditionViolated` without timing out, and an entry whose `requires:` holds still waits for a barrier another entry opens, with an `ensures:` over `old(..)` that pins the snapshot order. See D1399.

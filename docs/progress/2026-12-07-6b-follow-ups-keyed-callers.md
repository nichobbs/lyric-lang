# 2026-12-07: the typed-IR call check is keyed by DefPath, read once per interface and merged per file (D1178)

docs/70 phase 6b follow-ups, slice A.

- `callerLevels` is keyed by DefPath, `crossPackageDiagnostics` indexes an interface's declarations once, and the merge with the mode check's refusals compares file, line and column.
- Tests for the Interface-callee branch, W0043, overload keying, `callerKeyOf` and the multi-file merge in `verifier_iface_self_test.l`; `prove-imported-interface.sh` and `modechecker_self_test` pass.

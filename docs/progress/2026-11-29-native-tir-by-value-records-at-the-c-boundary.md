# The native TIR lowering takes by-value records at the C boundary (docs/70 phase 4a, D896)

## What shipped

- `TirCAbi` and `TirLowerEnv.cabi`/`cExterns`: the TIR lowering calls the code generator's C ABI lowering for a call of an `extern func` with a by-value record and for the trampoline of a callback that takes or returns one.
- `scripts/ci/native-via-tir/cabi` (project, C helper) and its `native-via-tir-e2e.sh` section.

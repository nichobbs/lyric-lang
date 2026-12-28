# D1613: the JVM by-reference callee index and the codegen import overlay are deleted (docs/70 phase 4b, #8895)

**Status:** accepted; implemented. Follows D1611.

## Context

After D1611, two pieces of JVM bookkeeping had no reader. `indexByRefCallees` filled `~byref~<name>` entries that nothing looked up, and `codegenPackageInto` passed the codegen an import-aware copy of the signature registry (`importAwareRegistry`) although every codegen lookup uses a package-prefixed or dotted key, which the overlay never re-points.

## Decision

Delete the index and its helper, and pass the registry itself to `codegenPackageWithSigsSeeded`. `importAwareRegistry` stays for the call-reachability walk in `jvm/bridge.l`, which binds bare names before the middle end runs; replacing it is the next slice of #8895.

## Verification

The JVM self-tests, `emitter_project_self_test.l` on `--target jvm`, and the JVM e2e scripts in CI.

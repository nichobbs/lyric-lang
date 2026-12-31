# D1599: the front-end check no longer lowers arrays (docs/70 phase 3c)

**Status:** accepted; implemented. Follows D1598 and supersedes its statement that array lowering stays, and D301's rule that only a package without record-arithmetic or array lowering sites is cached (#8613).

## Context

`pipeCheckFront` rewrote `array[N, T]` operations (`lowerArraySites`) in the checked file, and the native stdlib check did the same for bundled packages. Function bodies are lowered from the typed IR, which is built from the unrewritten file and reads the checker's copy and zero sites itself. D1598 expected native codegen to need the record field defaults that the rewrite writes. It does not: the only thing codegen did with such a default was treat it as absent.

## Decision

`lowerArraySites` and `stdlibLoweringIsIdentity` are deleted. A native build caches every error-free bundled stdlib check, so the `uncacheable` outcome of `LYRIC_TRACE_STDLIB_CHECK_CACHE` no longer exists.

The self-test "only a package the lowering passes leave unchanged is cacheable" is removed with its helper, because the condition it tested no longer exists.

`lowerArrays` remains for the copies that specialise a value-generic record or union, and `lowerArraysToLists` for the declarations of the targets that hold arrays as lists.

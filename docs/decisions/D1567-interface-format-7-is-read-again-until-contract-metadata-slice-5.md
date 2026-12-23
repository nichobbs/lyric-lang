# D1567: interface format 7, which the stage-0 seed writes, is read again until slice 5 of D1565 (#10332)

**Status:** accepted; implemented. Corrects D1180's statement that the released seed writes format 8.

## Context

The 0.7.16 seed writes interface format 7. D1180 set the reader's minimum to 8 so that seed-written artifacts kept a meaning, taking the seed to write 8; nothing about format 7 made it unsafe to read. With the minimum at 8 the whole interface of a seed-built library was discarded, its carried defaults included, and a call that left out a non-literal default was I0002.

## Decision

1. `ifaceMinFormatVersion` is 7.
2. Formats 7 and 8 differ only in the `isGenerator` byte on a function declaration and on a signature (D1038). It is read and written from format 8.
3. A format-7 file does not say whether an `async` function is a generator, and the seed accepts a default that calls one (`x: Int = gen()`). A format-7 default that names an `async` function is therefore read as not carried. A function that is not `async` is not a generator. Nothing reads a declaration's `isGenerator` from a file older than format 10: bodies and checker items are not taken from it.

## Consequences

Reading format 7 lapses when D1565 slice 5 removes the contract-metadata fallback and makes an interface without the required format I0014. The seed must be re-released before that slice lands.

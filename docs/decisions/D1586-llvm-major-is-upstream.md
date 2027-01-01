# D1586: a build record's `llvm_major` is the upstream LLVM major

**Status:** accepted. Fixes #10505.

## Context

`--lto` refuses bitcode written by a newer LLVM than the one that links (B0078, docs/76 §2.2). Both numbers came from
`clang -dumpversion`, and Apple numbers its clang itself: Apple clang 17 is built on LLVM 19. With libraries
cross-published from Linux (N-P4), a Mac with Xcode 16.3 to 26.3 (Apple clang 17) refused LLVM 18 bitcode that its
linker reads.

## Decision

Both sides read `clang --version`. Output naming Apple clang is mapped to the LLVM it is built on:

| Apple clang | LLVM |
|---|---|
| 12.0.0 / 12.0.5 | 10 / 11 |
| 13.0 / 13.1.6 | 12 / 13 |
| 14.0.0 / 14.0.3 | 14 / 15 |
| 15 | 16 |
| 16 | 17 |
| 17 | 19 |
| 21 and later | the same number |

The table follows the Xcode version tables. No record format change: a record already meant "the LLVM that wrote the
bitcode".

## Consequences

A later Apple clang whose number again differs from its LLVM needs a row. Until then it is taken as written.

# D1564: `--target native` consumes prebuilt Lyric libraries (docs/76, #10262)

**Status:** accepted; not implemented. Owner rulings on Q-NP-001 to Q-NP-009. Design: docs/76. Three details proposed while writing this up, the cap of 8 variants (item 5), the `features` and `define` keys on dependency entries, and the satellite naming `<Id>.lyric-native.<triple>` with its publish order and content-hash lock records (item 2), were accepted by the owner on 2026-12-23.

## Context

A native build compiles every dependency from source (D327, D1551 item 4), and a registry dependency is an error (#7833) because `lyric publish` packs only the .NET assembly. The owner decided that native consumes prebuilt libraries.

## Decision

1. **Artifact.** Per target triple, a static archive of native objects plus the same code as LLVM bitcode for cross-library LTO, with one `.lyri` per package and a build record (`native.toml`). LTO is opt-in per build; each compiler release pins the LLVM major it writes bitcode with, and a consumer with an older LLVM can link the objects but not use LTO.
2. **Distribution.** One satellite NuGet package per triple, `<Id>.lyric-native.<triple>`, listed with content hashes in an index in the main package. The satellites are pushed and verified first and the main package last. Restore refuses a set with any satellite missing or altered, and `lyric.lock` records a content hash for every published triple.
3. **Compatibility.** A code generator ABI integer and a `lyric-rt` ABI integer must be equal; the compiler version need not be. They are recorded per variant.
4. **Drift.** A build fails if a declaration a prebuilt library references differs in the restored dependency (names and layouts are not checked by the linker on native).
5. **Variants.** A publisher declares the feature, define, profile and contract-mode combinations they build, beside the implicit `debug` and `release`, at most 8 in all. The consumer takes the exact match; none is an error naming the setting.
6. **Stdlib.** Every compiler release ships a prebuilt native stdlib for every supported triple.
7. **Limits.** An interface with methods that have their own type parameters cannot be consumed prebuilt (build error) until a case needs it. Path, workspace and git dependencies stay compiled from source. `lyric publish` builds all supported triples unless `[native] publish_triples` narrows them.

## Consequences

- #10262 is covered by phases N-P0 and N-P1 of docs/76 §12.
- New surface: `[native] publish_triples`, `[native] lto`, `[native.variants.<name>]`, `features` and `define` on a dependency entry, `--lto`, and a `lyric.lock` format bump.
- docs/76 §9 lists what the package interface must record for native.

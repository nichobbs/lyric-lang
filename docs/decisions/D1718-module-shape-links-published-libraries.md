# D1718: a `--shape module` build links published libraries

**Status:** accepted. Part of #10640 (docs/76 §12 N-P4).

## Context

A registry package carries no source, so before this a wasm32 `module` build could not use a published library at all
(`B0086`).

## Decision

- A `module` build takes the same prebuilt path as an executable: interfaces and archives from the satellite, and the
  prebuilt `wasm32-wasip1` standard library when there is one. A module that reaches a package with a browser-host
  kernel (`_kernel_wasm_module/`, `Std.HttpHost`) compiles the standard library from source, since the set is compiled
  for executables.
- A library's `@wasmImport` host imports are recorded in its `<Pkg>.native.toml` (`wasm_imports`), not in the interface,
  so the interface format does not change. The consumer declares them on the prebuilt units and gives the glue those
  the linked module actually imports, since the link drops library code nothing calls. An executable whose linked module
  still imports one is `N0015`.
- A library's `[npm]` rows travel with it like its `[native.libs]`: the project's own row of a package wins, and two
  libraries asking for different ranges of one the project does not declare is `B0087`.

- `lyric publish` packs a native-only package (`targets = ["native"]`) with no `lib/` assembly, as docs/76 §8.1 already
  describes; before this it demanded a `.dll`. A library with host imports is native-only, so it could not be published.

## Consequences

- A library that declares host imports publishes only the `wasm32-wasip1` satellite, since other triples refuse them
  (`N0015`), as for source code.
- The build record gains a key older compilers refuse; only libraries with host imports have it.
- A `component` or `plugin` build that depends on a published library stays `B0086`.

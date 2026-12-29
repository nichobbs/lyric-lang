# D1637: signature types are spelled by their package path (docs/70 §4.2, D313, #8894)

**Status:** accepted; implemented.

## Context

A function's `DefPath` carries its parameter types as spelled, an `impl`'s its interface and target (D313). A package interface stores that key, and the consumer parses the spellings back out of it. `Lyric.AliasRewriter` had been spelling types written through `import ... as` or a renamed import by their package path before anything read them. Without it, a library whose `pub` signature writes `SL.Store` for `import P as SL` records `SL.Store`, and no consumer can use that function.

## Decision

- `Lyric.Resolve.canonicalSignatureTypes` is the one place that fixes the canonical spelling of those types: the heads of the declaring file's imports (aliases, a bare import's last segment, renames) are replaced by the path they name. Everything else stays as written, so existing keys do not change.
- It covers parameter types (functions, methods, `extern func`, entries, interface signatures, extern package signatures) and the interface and target of an `impl`.
- The alias rewriter calls it first and no longer rewrites those paths itself. It is not a general AST rewrite: values inside types, return types, fields and bodies are not touched by it.
- It stays until the keys are derived from resolved types (#10497), which changes the key spelling and so needs an interface format bump.

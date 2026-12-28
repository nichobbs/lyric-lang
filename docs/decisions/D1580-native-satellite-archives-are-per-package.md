# D1580: a native satellite holds one archive per package (docs/76 §2)

**Status:** accepted. Refines D1564 and docs/76 §2 and §8.1; follows D1570.

## Context

docs/76 §2 showed one `lib<Name>.a` for a whole library and one `native.toml` beside it. D1570 made the build record
per package, and the consumer that shipped in N-P1 loads `<Pkg>.lyri`, `lib<Pkg>.a` and `<Pkg>.native.toml` for each
package. The two descriptions disagreed.

## Decision

A variant directory of a satellite holds, for every package of the library, `lib<Pkg>.a`, `lib<Pkg>.lto.a`,
`<Pkg>.lyri` and `<Pkg>.native.toml`. The names are the same on every platform (`lld-link` reads an archive whatever
its extension).

## Reason

It is what the consumer already reads, so no consumer change and no second layout for local and published
libraries. A package's record hashes and checks stay independent of its siblings.

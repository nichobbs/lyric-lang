# D1686 - `pub use P.{a, b}` re-exports names (#8715 M9, Q022-1)

**Status:** shipped.

## Context

`pub use P` re-exports a whole package (D309).  `pub use P.{a}` parsed and
imported `a` into the facade, but packages importing the facade could not see
it.  §9.3 showed `pub use Money.Amount`, which §9.2 reads as the package
`Money.Amount`.

## Decision

The names of a selective `pub use` are re-exported: seen bare through a whole
import of the facade, listable by a selective import of it, and reachable
qualified, through any chain of re-exports.  The syntax is the import's own
selector, so a dotted path keeps naming a package.  Renaming in a re-export
(`pub use P.{a as b}`, `pub use P as Q`) is **T0278**.

The package interface records them in the existing `reexports` list as
`Package::name` entries.  The encoding is unchanged, but an entry means
something an older reader does not know, so the interface format becomes 21:
a compiler older than this rejects such a library by its version instead of
silently not re-exporting the name.

# D1572: package interface format 16 records a package's imports (docs/70 phase 5c)

**Status:** accepted; the writer and reader are implemented. Follows D1565 and D1566.

## Context

D1565 allowed the dependency imports of the contract metadata to go if the interface named every type by qualified path. It does (`IfaceItems.declPath`, apart from `Std.Core` and `Std.Collections`), but the imports are read for more than signatures: the emitter walks them to choose the standard-library packages a restored library's carried bodies need, the checker sets the dependency's own scope from them, and the MSIL code generator resolves bare names in copies of its generic functions from them. `IfHeader.builtAgainst` lists only restored non-SDK dependencies.

## Decision

1. Format 16 adds `Iface.imports` (every imported package, `import extern` excluded), `wholeImports` (no selector, no alias) and `selectedImports` (`<package>::<name>`, renamed items left out), written after `reexports`, with the meaning of the contract metadata's keys of the same names.
2. A consumer takes these three from an interface of format 16 or later. For format 15 it keeps reading the contract metadata. Nothing is deleted here.
3. The surface hash leaves them out: a consumer resolves no name of its own through them.

## What follows

A seed release writes format 16. D1565 slices 2/3 then delete the contract reads and refuse formats below 16 with I0014.

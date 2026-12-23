# D1571: the synthesised contract source is deleted, and a library without a format-15 interface is I0014 (D1565 slice 5)

**Status:** accepted; implemented. Implements D1565 slice 5 and ends D1567.

## Decision

1. A restored artifact must carry a package interface of format 15 (`requiredInterfaceFormat`) for every package its contract declares. Otherwise loading fails with I0014, naming the format found (`none` when there is no interface). Formats below 15 are refused because they record no opaque field layout and no written `Self` return (D1566), which only the deleted source supplied.
2. A loaded artifact's source carries the package declaration, its `[layers]` class and, for a package shipped with the compiler, its recorded imports. The items are built from the interface by the bridges (`pipeInterfaceItems`), after every interface is registered, because extern type names are resolved across all of them.
3. Deleted: the synthesised source (`synthesiseArtifact*`, `synthesiseSource*`), the standalone re-check and its whitelists, the fallback (`pipeRestoredCheckerItems`, `pipeInterfaceSource`), `@contract_source` (the parser's block-brace mode, the B0014 unit annotation and the checker's special cases) and the `defaultsCarried` and `keysUnique` gates.
4. The reader decodes interface formats 8 to 15; the format-7 read (D1567) is removed. The stage-0 seed must write format 15, so this lands after v0.7.17.
5. `lyric interface census` keeps working until slice 6: it renders the contract's declaration heads itself.

## Consequences

Libraries built before format 15 (v0.7.16 and earlier) must be rebuilt and republished. A `pub` default the interface cannot carry is I0015 at the producer; a consumer that needs one gets I0017.

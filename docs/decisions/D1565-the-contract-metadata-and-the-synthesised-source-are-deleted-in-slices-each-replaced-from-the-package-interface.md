# D1565: the contract metadata and the synthesised source are deleted in slices, each read replaced from the package interface (docs/70 phase 5c)

**Status:** accepted plan; slices 4 (registries from interface items) and 5 (fallback, synthesis and re-check deleted, I0014; D1571) are implemented, slices 1 to 3 and 6 are open. Follows D1541, D1549, D1551. Corrects D1549 item 2.

## Who reads the contract metadata today, and what replaces it

| Reader | Replacement |
|---|---|
| MSIL and JVM code generator registries (the synthesised source) | the declaration items `Lyric.IfaceItems` builds from the interface (`pipeInterfaceSource`, slice 4) |
| The checker's fallback for a package it cannot read from its interface (`pipeRestoredCheckerItems`) | none: an artifact without a readable interface of the required format is error I0014 (rebuild and republish it) |
| A dependency's imports, whole and selective imports (`Contract.imports` and the rest) | none if the interface items name every type by qualified path (to be verified); otherwise recorded in the one batched format 15 |
| The standalone re-check of a restored dependency (`synthesiseArtifactAmong`, `checkContractSurface`, the diagnostic whitelists, `@contract_source`) | nothing: deleted with the synthesis. The planned same-compiler skip rule (#10279) is withdrawn; the self-hash of D1558 stays |
| `[layers]` purity | `IfHeader.consumerAnnotations` |
| `partitionNugetLyricDeps`, the compiler-bundle completeness check, the stage scripts | the `Lyric.Interface.*` resources |
| `lyric public-api-diff` | a diff of two interfaces; the aspect head (`IfKAspect` records none today) goes in the batched format 15 |
| `lyric interface census`, `scripts/ci/iface-census.sh` | deleted with the metadata |
| `lyric prove`, the language server | already read interfaces |
| Producers: `embedLyricContract` (both backends), `Lyric.ContractMeta*`, the default thunks | deleted last |

Native builds compile their dependencies from source and read none of this. `Lyric.AnnotationMeta` is separate and stays.

## Correction to D1549 item 2

The contract metadata never carried wire or config templates or scope declarations, and no consumer reads the aspect bodies it does carry: `Weaver.collectAspectTemplates` sees only source and path-dependency sources. They do not block the deletion. A library consumed from a registry or a prebuilt JAR cannot instantiate its aspects at all (#10306).

## Format 15

One batched bump, owned by this work: the field layout of a generic (reifiable) opaque type, which a consumer specialising it needs; the aspect head, for `public-api-diff`; whether a record method's type was written as `Self`; and imports, only if they prove necessary. The layout is no new exposure: the contract metadata records those fields today, and the interface is compile-time metadata, not a reflection surface. Until then slice 4 takes opaque declarations, and records and protected types with methods, from the synthesised source.

## What blocks the removal of the fallback

1. A default the interface cannot record (`defaultCarriable`): made carriable, with a producer diagnostic for an uncarriable `pub` default (session 5b8, D1561's codec work).
2. Two declarations with one DefPath key (a record method and a dot-named function, D1492): both are legal, so they get distinct keys.
3. The opaque layout of format 15.

## Order

1. Packing the tool requires the JVM standard library (#10309).
2. and 3. The non-synthesis reads, and `public-api-diff`, move with the removal of the metadata they replace, so no reader is left behind for one release.
4. Registries from interface items on both backends.
5. Remove the fallback, the synthesis and the re-check; add I0014. Closes #10279. This ends the reading of format 7 (D1567): the stage-0 seed must be re-released, writing an interface of the required format, before this slice lands.
6. Stop writing the contract metadata; delete `Lyric.ContractMeta*` and the thunks.

A release and an ecosystem republish follow slice 6: an older compiler cannot read the new libraries, and the new compiler does not read libraries built before interfaces of the required format.

## Consequences

Stale-dependency detection through `IfHeader.builtAgainst` is not part of this (#10307).

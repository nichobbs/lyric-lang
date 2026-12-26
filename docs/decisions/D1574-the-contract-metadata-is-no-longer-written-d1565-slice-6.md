# D1574: the contract metadata is no longer written (D1565 slice 6)

**Status:** accepted; implemented. Completes D1565.

## Decision

1. Neither backend writes `Lyric.Contract` / `Lyric.Contract.<Pkg>` resources. A built library carries its package interfaces and, as before, its annotation metadata.
2. Deleted: `Lyric.ContractMeta`, `Lyric.ContractMetaEmit`, `lyric interface census` and `scripts/ci/iface-census.sh`.
3. Deleted with them: the default thunks (`__lyric_default__...`, D168, D1096). Only the contract metadata ever wrote a call to one; a consumer reads a default from the interface (D482) and a default it cannot carry is I0015 in the library. **T0218** ("the declaring package cannot export the default") came only from the marker the contract wrote and is retired; the code is not reused.
4. The interface resource readers moved into `Lyric.RestoredPackages`.
5. I0014 for a library built before interfaces is kept by looking at resource names only: a file with a `Lyric.Contract` or `Lyric.Contract.<Pkg>` resource (or JAR entry) is a Lyric library, and it is refused when it has no interface of the required format. Nothing reads the resource's content. `partitionNugetLyricDeps` uses the same test (`isLyricLibrary`), so a `[nuget]` dependency of that age is still not handed to auto-FFI.

## Consequences

A library built by this compiler cannot be read by an older one, so a release and an ecosystem republish follow. Compiled libraries no longer contain the thunk functions.

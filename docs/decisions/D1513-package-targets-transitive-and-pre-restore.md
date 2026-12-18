# D1513 - Transitive and pre-download enforcement of `[package] targets` (#9031)

**Status:** shipped. Completes D602 and D603.

## Decision

1. **One walker for every dependency kind.** `depsTargetError` follows path
   and workspace dependencies from their manifests, restored git checkouts
   from theirs, and registry packages from their `.nuspec`, recursively, so a
   dependency of a dependency that excludes the target is F0055 with the whole
   chain (`App -> G -> J`). A registry package's own Lyric dependencies are the
   `<dependency>` elements of its `.nuspec` (a NuGet range counts as its lower
   bound, the version NuGet restores); each is judged by its own `.nuspec`
   tags. The earlier walk covered only the dependencies the root manifest
   declares, and only the path and workspace ones transitively.
2. **`lyric restore --target <t>` checks before it downloads.**
   `preRestoreTargetError` reads each registry package's `.nuspec` (and its
   dependencies') from nuget.org's flat container, a few hundred bytes each,
   and stops with F0055 before `dotnet restore` fetches any package. It is best
   effort: a package nuget.org does not serve (a private feed), an unreachable
   host or an unusual package id is skipped, and the post-restore check (D602)
   remains authoritative. Git dependencies are not checked before the clone.
3. **`lyric search --target` says when it truncated.** The filter is client
   side over the first 100 results; when `totalHits` is larger it prints a
   notice on stderr naming both counts.
4. **A search entry's tags are read from that entry only.** `searchResultTags`
   previously received the rest of the response and could read the tags of a
   later package when its own entry had none.

## Not done

- No cache of restored-dependency checks across commands: a check reads a
  few small files, and the walker already visits each package once per call.
- Git dependencies are still restored but not linked by build and test
  (#9037); the target check is exact where the checkout exists, but a build
  that uses a git dependency fails for that other reason.

## Verification

`manifest_self_test`: `nugetRangeLowerBound`, `nuspecDependencies`.
`cli_workspace_builder_self_test`: `nuspecTargetError`, a git checkout judged
by its `lyric.toml`, a checkout's own jvm-only path dependency refused on
dotnet. `cli_publish_self_test`: bounded `searchResultTags`,
`searchTotalHits`. End to end: `lyric restore --target jvm` of a registry
dependency (Newtonsoft.Json) passes the pre-download check and restores.

# D1656: restore downloads every listed satellite

**Status:** accepted. Implements docs/76 §8.2 step 2.

## Context

A native library's main package indexes one satellite per published triple. NuGet has no multi-package transaction, so a
feed can hold the main package and only some of the satellites (deleted, or a mirror that copied part). Restore on the
publisher's platform would succeed and lock the set, and a build for another triple would then fail.

## Decision

A restore that can lead to a native build (`--target native`, or no `--target` in a project whose `targets` include
`native`) downloads every satellite the index lists, not only those for the triples it builds, and checks each content
hash. Any that cannot be downloaded is `B0085`, naming them; no lock is written.

Existence is established by downloading, through a `dotnet restore` of `PackageDownload` items, rather than by querying
the feed: that applies the sources, credentials and local folder feeds `dotnet` already understands, which a separate
HTTP existence check would have to reimplement.

## Consequences

- The first native restore of a library downloads all its satellites (at most 250 MB each, D1581); the NuGet global
  folder caches them.
- A satellite already in the global folder counts as present, as for any NuGet package.
- A restore for a project that cannot build native downloads no satellite.

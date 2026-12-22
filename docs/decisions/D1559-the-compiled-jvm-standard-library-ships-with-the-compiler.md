# D1559: the compiled JVM standard library ships with the compiler (docs/70 phase 5c)

**Status:** accepted. Completes D1551 for `--target jvm` (#10278).

## Context

D1551 made the installed compiled standard library a restored dependency read through its package interfaces. Only the .NET assembly was built and shipped, so a release install (no `lyric-stdlib/std/` source) could not build for `--target jvm` at all: every `Std.*` name was unknown.

## Decision

1. `Lyric.Stdlib.Jvm.jar` is built from `lyric-stdlib/lyric.full.toml --target jvm` by `scripts/stage-selfhosted-stdlib.sh` and by stage 2 of `scripts/bootstrap.sh`, and sits beside `Lyric.Stdlib.dll` in every layout those feed, including the NuGet global tool.
2. The front end reads it as D1551 already describes: found by `findCompiledStdlibDirJvm` only when no stdlib source is reachable, loaded as this compiler's own artifact (`synthesiseArtifactTrusted`). A dependency from a registry, git or a path, whatever its name, goes through `synthesiseRestoredDependency` and takes the full re-check.
3. A JVM build that uses it copies the JAR beside the output and names it in the manifest `Class-Path:` by file name alone, so the output directory can be moved. This matches the .NET build, which copies `Lyric.Stdlib.dll`. Which artifacts are copied follows provenance (`SynthesisedArtifact.shipped`), not their file name. Other dependency JARs stay referenced where they are.
4. `Class-Path:` entries are URLs, so `%`, space, `#` and `?` in any entry are percent-encoded.

## Consequences

- The JAR in the release archive's `lib/` needs `publish.yml`'s "Stage stdlib into lib/" step to copy it. That edit is not part of this change (#10301); until it lands a release archive does not contain the JAR.
- Staging the standard library builds it twice (.NET and JVM), about a minute more.
- A development tree is unaffected: its stdlib source is reachable and is compiled into the output as before.

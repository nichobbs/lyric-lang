# D1011 - One CI job warms the Maven cache and every other job only restores it

**Status:** shipped

Extends D997 (retry and cache); the cache half of D997 did not remove the Maven Central 429 failures.

## Decision

D997 gave every JVM job `actions/cache` on `~/.m2/repository` under one key (`resolver/pom.xml`, the `[maven]` tables, the lock files). Maven Central still rate-limited the shared runners: `compiler-self-tests-jvm-b` failed restoring `lyric-grpc/interop` on 2026-12-01 (every `io.grpc:*` pom returned 429 after the retries) and `library-tyerr-census` failed twice on the four manifests with `[maven]` tables.

The cause was in the cache, not the retries. Every job saved under the same key, and `actions/cache` stores only when the exact key missed. The first job to finish therefore decided the contents for everyone: `resolver-build` resolves only the resolver's own plugins, so a cache stored by it held no `io.grpc` poms, every later job saw an exact hit, and none of them ever stored what it had downloaded. A job that needed `[maven]` coordinates downloaded them on every run.

1. **One writer.** `.github/actions/maven-cache` only restores by default (`actions/cache/restore`). The new `maven-warm` job in `ci.yml` passes `save: 'true'` (through `lyric-test-setup`'s `maven-cache-save`), and `scripts/ci/warm-maven-cache.sh` resolves everything: it builds and tests the resolver, then runs `lyric restore --target jvm` for each manifest `scripts/ci/maven-manifests.sh` lists (every tracked `lyric.toml` with a `[maven]` table, the set the key digests). The step is skipped when the exact key is stored, and the cache is stored only after the whole script succeeded, so a half-warm cache is never saved.
2. **One key everywhere.** The key is `maven-m2-<digest>` with no OS component and `enableCrossOsArchive`, so the Linux job's cache also serves the macOS, Linux arm64 and Windows jobs of `native-platforms.yml` and `windows-build.yml` (the cache holds jars and poms, nothing OS-specific). The restore key `maven-m2-` falls back to the newest cache of any earlier digest, so a changed table downloads only what is new. A cache saved on `main` is readable from every PR branch and tag; a PR that changes a table warms its own.
3. **Coverage.** Every job that reaches Maven Central restores the cache before its first resolve: the `lyric-test-setup` jobs with `java: 'true'`, the jobs of `ci.yml`, `native-platforms.yml` and `windows-build.yml` that already used the action, and now `publish.yml`'s `build-standalone`, `publish-nuget` and `publish-ecosystem` (the first two replace `setup-java`'s `cache: maven`, keyed on `resolver/pom.xml` alone) and `manual-test.yml`. The `windows`, `graphics` and `native-tests` jobs do not resolve Maven coordinates.

## Consequences

After the first run on a key, no job downloads a coordinate the warm job resolved, so rate limits on Maven Central no longer reach the jobs that read the cache. The jobs that start before the warming job finishes on a cold key still download (with D997's retry); a second run is warm. A new `[maven]` manifest is covered automatically.

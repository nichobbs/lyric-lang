# D1012 - The Maven resolver falls back to a second public mirror of Central and verifies checksums strictly

**Status:** shipped

Extends D997 (retry); builds on D1011 (cache).

## Decision

D997's retries absorb a rate limit of under a minute, but Maven Central rate-limits the shared CI runners for longer: `compiler-self-tests-jvm-b` failed restoring `lyric-grpc/interop` on 2026-12-01 with an HTTP 429 on every `io.grpc:*` pom after all retries.

1. **Fallback mirror.** When Central's failures are all transient (429/500/502/503/504, resets, timeouts) and outlast the retry policy, the resolver resolves again with the repository `central` pointed at the next URL of the request's `fallbackRepositories`, each under the full retry policy. The default is Google's public mirror, `https://maven-central.storage-download.googleapis.com/maven2/`; `"fallbackRepositories": []` disables it and a list replaces it. No coordinate is rewritten and no `[maven]` table changes: the mirror is a second location of the same coordinates. Only the repository `central` falls back (an extra repository named in `[maven] repositories` has no mirror), and a permanent failure (404, 401, 403, a checksum failure, a malformed POM) never falls back. The request's optional `centralUrl` names the URL `central` stands for (default `https://repo1.maven.org/maven2/`), for a private proxy and for the tests.
2. **Same repository id.** The mirror keeps the id `central`. The local repository records the id an artifact was fetched from and answers a request only for ids it knows, so an artifact fetched from the mirror serves a later resolution against Central (the warm cache of D1011 holds artifacts whichever location supplied them).
3. **Strict checksums.** Central and every fallback repository use the repository policy `fail`. The Maven Resolver default is `warn`, which logs a mismatch and keeps the artifact: until now a corrupt download from Central was accepted. Under `fail` a mismatch, or a repository that publishes no checksum, fails the transfer; the failure is not transient, so it is neither retried nor sent to the next mirror, and nothing is copied to the output directory or kept in the local repository. Repositories a user adds through `[maven] repositories` keep the default policy.
4. **Messages.** When the mirrors fail too, the message lists each location's failure (coordinate, repository URL, HTTP status, attempts), one per line.
5. **Tests.** `MavenResolverFallbackTest` runs two stub repositories (Central answering 429 throughout, the mirror 200): resolution succeeds from the mirror; an artifact fetched from the mirror makes no request on the next resolution; a mirror whose checksum is wrong is refused and leaves no jar in the output or the local repository; a wrong checksum on Central fails at once without touching the mirror; a 404 does not fall back; `[]` disables the fallback; two failing locations are both named; the next mirror is tried when the first fails; a request without `central` has no fallback. `StubRepository` (shared with `MavenResolverRetryTest`) now serves `.sha1` files.

## Consequences

A Central rate limit that outlasts the retries now resolves from the mirror instead of failing the job. The mirror is trusted exactly as far as Central's own checksum files are: both come from the host that serves the jar, so they catch corruption and truncation, not a malicious mirror. `lyric.lock` pins no Maven jar digests, so nothing further checks them; a lock-file digest for `[maven]` jars is a separate decision.

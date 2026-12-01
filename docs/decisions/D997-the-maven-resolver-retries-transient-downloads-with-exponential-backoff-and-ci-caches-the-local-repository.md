# D997 - The Maven resolver retries transient downloads with exponential backoff, and CI caches the local repository

**Status:** shipped (#9552)

## Decision

`lyric restore --target jvm` shells out to `resolver/` (`lyric.resolver.MavenResolver`), which downloads from Maven Central. Central answers with HTTP 429 intermittently; five or more JVM jobs failed on it since late November, once the required `library-tyerr-census` check on main. The resolver had no retry of its own, and the retry settings in `resolver/.mvn/maven.config` use the `aether.connector.http.*` keys that the bundled Maven Resolver 2.0.x does not read (its transport reads `aether.transport.http.retryHandler.*`), so even the transport's defaults (3 retries, 5 s linear) were the only protection. Nothing cached the Maven local repository for `[maven]` coordinates: `setup-java`'s `cache: maven` was keyed on `resolver/pom.xml` alone, so after the first save no later download was ever stored.

1. **Retry.** The resolver sets the transport retry explicitly (two attempts, `Retry-After` honoured up to the policy cap, status set 429/500/502/503/504) and wraps the whole resolution in a bounded exponential backoff (`RetryPolicy`: five attempts, 2 s doubling to 60 s). Each attempt uses a fresh session on the same local repository, so only the missing artifacts are fetched again. Only transient failures retry: HTTP 429/500/502/503/504 and connection resets or timeouts. 404, 401, 403, a checksum failure and a malformed POM fail at once.
2. **Messages.** A failure names the coordinate, the repository and the HTTP status, and says how many attempts were made when it retried (`TransferFailure`).
3. **Test.** `MavenResolverRetryTest` serves a stub Maven repository from `com.sun.net.httpserver` that answers 429 (with `Retry-After`) and 503, then the artifact: a rate-limited download resolves after a retry; exhausted retries fail naming `test.stub:demo:jar:1.0` and `HTTP 503`; a 404 is requested once; a warm local repository makes no request. `ci.yml`'s `resolver-build` job runs it.
4. **Cache.** `.github/actions/maven-cache` caches `~/.m2/repository` with the key `scripts/ci/maven-cache-key.sh` computes (`resolver/pom.xml`, every `[maven]` table, every `lyric.lock`), falling back to the newest cache of the same OS so a changed table downloads only what is new. It replaces `cache: maven` and is used by `lyric-test-setup` (`java: 'true'`), and by every job in `ci.yml`, `native-platforms.yml` and `windows-build.yml` that sets up Java.

## Consequences

A rate limit that lasts less than the backoff budget (about 2 + 4 + 8 + 16 s plus the transport's retries) no longer fails a job; a longer outage still does, with a message that says so. A warm-cache job makes no request to Maven Central for a coordinate it already holds.

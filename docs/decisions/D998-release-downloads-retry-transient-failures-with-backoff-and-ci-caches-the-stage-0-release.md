# D998 - Release downloads retry transient failures with backoff, and CI caches the stage-0 release

**Status:** shipped

## Decision

`scripts/bootstrap.sh` failed CI with `ERROR: Failed to download SHASUMS256.txt ... FATAL: Stage 0: release download failed` at least three times on 2026-11-30 and 2026-12-01, including on main. The download used `curl -sSL` for the archive (no `-f`, so an error page would be saved as the archive) and one `curl -fsSL` attempt for `SHASUMS256.txt`, with no retry.

1. `scripts/lib/download-retry.sh` provides `download_with_retry URL DEST`: up to five attempts, exponential backoff (5 s doubling to 60 s), `Retry-After` honoured up to 120 s, for HTTP 429/500/502/503/504 and for connections that fail to resolve, connect, complete or stay up. 404 and every other client error fail at once, naming the URL and the status. It fetches bytes and never judges them: the SHA-256 verification against `SHASUMS256.txt` is the same code as before, strict and fail-closed, and a mismatch is never retried. `bootstrap.sh` uses it for the archive and the manifest; the archive download now also fails on a non-200 status instead of keeping the error body.
2. `install.sh` uses curl's own retry (`--retry 5 --retry-connrefused`, which retries 408/429/5xx with backoff and `Retry-After`) or wget's `--tries`; `install.ps1`'s `Get-Url` retries the same status set with the same backoff (`install.ps1.sha256` refreshed).
3. `scripts/ci/download-retry-test.sh` runs the helper against a local stub server (a 429 then success, `Retry-After`, a 404 requested once, a 503 that outlasts the attempts, a refused connection); the `lint`-style job in `ci.yml` runs it.
4. `.github/actions/stage0-cache` caches `.bootstrap/stage0-publish` per release version (`LYRIC_BOOTSTRAP_VERSION` pinned to the resolved version so a miss downloads what the key names; no restore-keys, so never restored across versions), in `ci.yml`'s `build` and `build-stage2` jobs, `stage2-self-test.yml` and `bench.yml`.

## Consequences

A rate limit or a 5xx lasting less than about a minute no longer fails a build; a longer outage still fails, with a message naming the URL, the status and the number of attempts. A warm job does not download the stage-0 release at all.

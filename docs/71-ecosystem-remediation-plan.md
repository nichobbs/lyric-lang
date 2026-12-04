# Ecosystem library remediation plan

Status: accepted in D552 (2026-11-09). **State as of 2026-12-02:** phases 0 to 3
are done and phase 4 (extraction) has shipped its first wave; what remains
(section 4) needs a real search cluster and the package registry. History lives
in `docs/progress/` and the decision log, not here.
Extends docs/57 and `docs/12-todo-plan.md` item 3.

## 1. Where the libraries stand

The 2026-11-09 audit found seven libraries whose headline backend returned
`NOT_IMPLEMENTED` or did not exist, a handful broken on one target, and a docs
set that disagreed with the code. The groups below are the current state; the
per-library, per-target detail is the library availability matrix in
`book/chapters/29-application-libraries.md`, and each library's `lyric.toml`
`[package] stability` is the source of the Stability column.

| Group | Libraries |
|---|---|
| `stable` | proto, validation, i18n, health, logging, auth, cache, feature-flags, session, mail, ws, testing, conformance, generator-sdk |
| `experimental` (real, surface may change) | web, grpc, mcp, forms, docker, ui, resilience, mq, jobs, storage, db, otel, search |
| Interface plus one in-tree reference backend, SDK-bound backends elsewhere | mq (in-process broker), storage (local filesystem), jobs (`InProcessJobScheduler`), cache, session, feature-flags |
| Moved to `nichobbs/lyric-ecosystem` | lambda, aws-secrets, aws-xray (D620); the Redis session backend (D614); the S3, Azure Blob, GCS, ActiveMQ, RabbitMQ, SQS, Quartz, Quartz.NET, Hangfire, memcached and Flipt backends (new packages there, never in this tree) |
| Out of scope (D548, D552 item 6) | graphics, window, GPU, text, draw, game, access, unicode, native lyric-ui |

What changed since the audit, by library:

- **mq.** The `inmemory` broker is pure Lyric and identical on dotnet, the JVM
  and native. RabbitMQ, Azure Service Bus, SQS and Kafka declarations were
  removed from the package; RabbitMQ, SQS and ActiveMQ exist in
  `lyric-ecosystem`.
- **storage.** The local filesystem is the only backend and is real on every
  target. The S3 and Azure factories were removed; S3, Azure Blob and GCS
  exist in `lyric-ecosystem`.
- **jobs.** `InProcessJobScheduler` is the one backend. Hangfire, Quartz.NET,
  the JVM Quartz binding, `NativeJobScheduler` and `Jobs.connect*` were
  removed; the same three schedulers are packages in `lyric-ecosystem`. The
  in-process store works on the JVM (#5451, #5456 closed).
- **db.** Gained a JVM backend (JDBC with SQLite and PostgreSQL, #8932).
  `targets = ["dotnet", "jvm"]`; there is no native driver.
- **otel.** The JVM OTLP/HTTP transport is real (#8953). Logs export and
  OTLP/gRPC were removed.
- **search.** Elasticsearch and Meilisearch are implemented over `Std.Http`
  and tested on both targets against fake engines, and the `SearchClient`
  conformance suite runs against both over HTTP (stateful fakes that model
  Elasticsearch's refresh and Meilisearch's tasks; it found that Elasticsearch
  writes did not wait for a refresh, now fixed). The `bodyText` defect in the
  audit does not reproduce on `main` (#8940, closed). Neither backend has been
  run against a real cluster in CI.
- **session, cache, auth, aws-xray.** The JVM erased-generics and B-prime
  weaver root causes are fixed; `InProcessCacheStore` is a protected type and
  thread-safe (#7457, closed); `Auth.Aspects.ValidateKey` works on the JVM.
- **lambda, aws-secrets, aws-xray.** Moved out with their CI (D620). The HTTP
  entry point and `Lambda.Stream` were withdrawn before the move (D552 item 2).
- **grpc.** Pure Lyric on dotnet and the JVM with no SDK dependency (D806);
  the audit's "experimental" label stands.
- **Docs.** Logging README, the chapter 29 matrix, `cache_aspects.l` and the
  other drift the audit listed are reconciled; `scripts/ci/check-library-stability.sh`
  keeps each README's `**Stability:**` line equal to its manifest.

## 2. Compiler root causes (phase 1, done)

| Cause | Unblocked | Issues |
|---|---|---|
| JVM erased generics | jobs, session, i18n on the JVM | #5456, #5451, #5439, #5442, #5444 (closed) |
| B-prime weaver on the JVM (`__LyricBModeCallContext`) | auth `ValidateKey`, ws aspects, aws-xray `Tracing` | closed |
| `impl <Interface> for <protected type>` on both backends | cache thread safety and other in-process stores | #7457 (closed) |
| Cross-package free async function and `HttpResponse.bodyText` (lyric-search README defects 1 to 3) | none: the defect does not reproduce on `main` (verified 2026-11-10, #8940); search is tested end to end | closed, no change needed |

## 3. Phases

- **Phase 0, documentation. Done.** README, chapter 29 matrix, docs/12 and
  `lyric.toml` stability reconciled; missing matrix rows added.
- **Phase 1, compiler root causes. Done.** Section 2.
- **Phase 2, stability and API cleanup. Done.**
  1. `[package] stability` in `Lyric.Manifest`; `lyric publish` refuses an
     `incomplete` package (`F0052`); README and matrix are checked against the
     manifest by `scripts/ci/check-library-stability.sh`.
  2. `NOT_IMPLEMENTED` backends removed from public APIs per D552 item 2:
     mq, storage, jobs, otel, lambda, aws-secrets. db gained a real JVM backend
     instead of losing one.
  3. Conformance suites for `MessageQueue` (plus `DeadLetterStore`),
     `StorageBucket`, `JobScheduler`, `CacheStore`, `SessionStore`,
     `SearchClient` and `FlagStore`. They live in the separate
     `lyric-conformance` package (D604), not in `lyric-testing`, so a backend
     can run them on every target its interface package builds for.
  4. Real in-tree reference backends where missing: lyric-db JVM (#8932),
     lyric-mq `inmemory` on JVM, lyric-otel OTLP/HTTP on JVM.
- **Phase 3, CI and tests. Done.**
  - Mocks for Db, Jobs, Search, the queue consumer, i18n and Ws in
    `Lyric.Testing` (the Ws mock is the `Testing.Ws` package, #8968).
  - Conformance suites for `DbConnection`/`DbTransaction`
    (`Testing.Conformance.Db`, in `lyric-testing` because `lyric-db` has no
    native build) and `TranslationStore` (`Testing.Conformance.I18n`, in
    `lyric-conformance`), run against the in-tree backends (SQLite on dotnet and
    the JVM, the in-process store) and the mocks. Running them brought
    `MockDbConnection` and `MockTranslationStore` in line with their interfaces.
  - The search suite runs against the Elasticsearch and Meilisearch backends
    over HTTP (`lyric-search/conformance/`, `scripts/ci/search-conformance.sh`),
    on dotnet and the JVM, with no case skipped.
  - **JVM coverage audit (2026-12-02).** Every non-graphics, non-native library
    has a JVM run in CI: in `scripts/ci/jvm-ecosystem-suites.sh` auth, cache,
    docker, feature-flags, generator-sdk, grpc (and its interop project),
    health, i18n, jobs, logging, mail, mcp, mq, otel, proto, resilience, search
    (and its conformance suite), session, storage, validation, web, ws and db;
    in `scripts/ci/testing-tests.sh` conformance and testing; in
    `scripts/ci/ui-jvm-suites.sh` forms and ui. The audit found one gap,
    `lyric-validation` (stable, pure Lyric, no JVM run); its suites pass on the
    JVM and it joined the runner. No library carries a JVM exemption. The
    out-of-scope libraries (access, draw, game, gpu, gpu-window, text, unicode,
    unicode-dict, window) are native or graphics and are not audited here;
    `lyric-db`, `lyric-mail` and `lyric-testing` have no native build and say so
    in `[package] targets`.
- **Phase 4, extraction. Under way.** `nichobbs/lyric-ecosystem` (D561) holds
  one package per SDK-bound backend, each running the published conformance
  suites. It builds against a pinned `lyric-lang` commit through
  `[workspace.overrides]` until the registry flow (docs/39) carries the suites.
  Shipped there: storage (S3, Azure Blob, GCS), jobs (Quartz, Quartz.NET,
  Hangfire), mq (ActiveMQ, RabbitMQ, SQS), cache (Redis, memcached), session
  (Redis), flags (Flipt), the AWS libraries (Lambda, AwsSecrets, AwsXRay,
  D620) and the shared clients (`Lyric.Redis`, `Lyric.Net`, `Lyric.Aws.SigV4`,
  `Lyric.Aws.Credentials`). Several run on `--target native`. The progress
  entries `docs/progress/2026-11-12-ecosystem-first-backends.md` to
  `2026-11-17-aws-libraries-move-to-ecosystem.md` record each wave.

## 4. What remains

1. **Search against a real cluster** (and a CI run of the `meilisearch` feature
   on the JVM against one) so `lyric-search` can leave `experimental`. The fakes
   hold the backends to the suite's contract, not to the engines' analyzers,
   relevance, typo tolerance or mapping rules (`lyric-conformance/README.md`).
2. **Registry flow for the conformance suites** (docs/39), so
   `lyric-ecosystem` stops resolving `lyric-lang` through a pinned commit.
3. **Q-ECO-002** (section 5): the compatibility policy between an interface
   package and an external backend.

None of these is a code task in this repository: the first needs infrastructure
(an Elasticsearch and a Meilisearch server in CI) and the other two need the
registry and a decision.

## 5. Open questions

- **Q-ECO-001.** Resolved in D561: one `lyric-ecosystem` monorepo with
  independently versioned packages, split later if a backend's release cadence
  demands it.
- **Q-ECO-002.** Open. Compatibility policy between a library's interface
  version and an external backend. The working arrangement is a SemVer range
  on the interface package plus the conformance suite version pinned in the
  backend's CI; it is not yet decided or enforced by `lyric publish`.
- **Q-ECO-003.** Resolved 2026-11-10: search's JVM state is "passes CI". The
  README's "no kernel" text predated docs/59 wave 4 (H5 fixed); `Std.Http`'s
  JVM kernel is real and `search_live_tests.l` passes on `--target jvm` for
  both backends. The JVM conformance run covers both features
  (`scripts/ci/search-conformance.sh --target jvm`); the original `search` JVM
  suite still runs the default `elasticsearch` feature only.

## 6. Tracking

Progress notes go in `docs/progress/`; decisions in `docs/decisions/`.

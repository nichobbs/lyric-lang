# 57 — Standard Library & Ecosystem Library Review (2026-07)

**Current status (2026-12-02):** the ecosystem findings below are resolved or moved; the plan that did it is `docs/71-ecosystem-remediation-plan.md`, which states the present state. In short: the S3, Azure, mq-broker, Hangfire/Quartz and lyric-search "stub backend" findings (§3) were closed by removing the stubs from the public APIs (D552) and, for the SDK-bound backends, by packages in `nichobbs/lyric-ecosystem` (D561); lyric-search's bare-`extern package` kernels are gone and the package runs over `Std.Http`; `MockJobScheduler`, `MockSearchClient`, `MockQueueConsumer`, `MockTranslationStore` and `MockDbConnection` exist (§5.3); the conformance suites are the `lyric-conformance` package (D604). The Ws mock (`Testing.Ws`, #8968), the Db and i18n conformance suites and the JVM coverage audit have since shipped (docs/71 phase 3). Still open: the remaining `..ctor` wrappers. The 2026-10-21 summary follows, kept for history.

**Status as of 2026-10-21:** §1's "adoption is zero" is obsolete: 33 `.l` files use `import extern` and about 159 call sites use `.new(`; lyric-web and lyric-mail migrations, the lyric-resilience JVM kernel, the `file`/`directory`/`http`/`path` test files and `MockDb*`/`MockCacheStore` have shipped, and the #5167 seed blocker on stdlib `.new()` migration was refuted by docs/59 wave 3. Still open: remaining `..ctor` wrappers (`collections_host.l`, `http_host.l`, `process_capture_host.l`, lyric-mq/jobs/ws/resilience kernels), storage S3/Azure, mq brokers, mail SES/SendGrid (#7462), search wiring (#5067), and mocks for Jobs, Search, Queue consumer, i18n and Ws. Tracker: `docs/12-todo-plan.md` Tier 5.

**Update (2026-11-17, D620):** `lyric-lambda`, `lyric-aws-secrets` and `lyric-aws-xray` moved to `nichobbs/lyric-ecosystem`; the findings about them below describe the code as audited and now apply there.

**Update (2026-11-10, D552 item 2):** lyric-lambda's HTTP entry point (`Lambda.withRouter`, `Lambda.ApiGw`, `Lambda.Kernel.WebBridge`, the `web` feature) and `Lambda.Stream` response streaming were withdrawn, so the "four runtime-kernel dispatch loops (aws/jvm/local/web)" in §5.2 are now three. lyric-aws-secrets dropped `SecretsError.NotImplemented`; its annotation path is not declared on `--target native`.

**Status:** Unbacked (audit). No decision-log entry yet — this document
catalogues findings; see §7 for suggested follow-up.

**Builds on:** `docs/14-native-stdlib-plan.md` (kernel boundary),
`docs/41-self-hosted-compiler-gap-analysis.md` and
`docs/44-jvm-production-readiness-plan.md` (audit format precedent),
`docs/47-import-extern-syntax.md`, `docs/48-constructor-shorthand.md`,
`docs/55`/`docs/56` (aspect idiom currency).

**Scope:** `lyric-stdlib/std/`, `lyric-stdlib/tests/`, and all 26 ecosystem
libraries at the repo root (`lyric-auth` … `lyric-ws`), read-only. Six
parallel review passes covered: (1) stdlib core, (2)
web/ws/session/grpc/proto/docker, (3) auth/validation/resilience/
feature-flags/i18n, (4) db/cache/storage/search/mq/jobs, (5)
logging/otel/health/testing/mail, (6) lambda/aws-secrets/aws-xray/
generator-sdk.

**Follow-up status:** review-findings #5033/#5034/#5035 on the originating
PR (#5032) are resolved as follows: §7 item 1 (docs/47, docs/48 status
headers + CI wiring for `import_extern_self_test.l`) is done; §7 item 4
(the `lyric-cache/src/cache_aspects.l` header) is done, and the two
aspect templates it describes now ship too (see §4); the
`lyric-resilience` JVM-kernel gap (§3) was tracked as issue #5037 and has
since been fixed on `main` (see §3).

**A second, more consequential finding fell out of actually wiring
`import_extern_self_test.l` into CI**: doing so immediately failed the
build — not a flake, and not a problem with the self-test itself, but a
real, previously-latent parser bug it was the first file in the repo to
trigger. See §8.

---

## 1. Headline finding: `import extern` + `.new()` shipped yesterday, adoption is zero, and the docs still say otherwise

Commit `a64e649` (2026-07-03, "Address 119 compiler-backend/compiler-frontend
review-finding issues", #4714) landed real type-checker support for `import
extern` (`typechecker_checker.l:1487,1513`, `isExtern` handling) and codegen
support for `.new()` constructor shorthand on reference-type extern types
(`msil/codegen.l:22220,22485-22547`), plus a passing proof: 
`lyric-compiler/lyric/import_extern_self_test.l` resolves
`SystemMath.Max`/`Min`/`Abs` through an `import extern System.{ Math as
SystemMath }` binding.

Two problems fell out of this timing, **both now fixed as a same-day
follow-up** (review-finding #5033/#5035; tracking issue closed by this
edit):

- **Docs were stale.** `docs/47-import-extern-syntax.md` and
  `docs/48-constructor-shorthand.md` both said "Type-checker integration
  is deferred to Phase 2" / "Implementation deferred pending type-checker
  Phase 2 integration." That was no longer true. Every one of the six
  review passes independently concluded the feature "hasn't shipped yet"
  and recommended waiting for it — because the docs told them to.
  **Fixed:** both status headers now say "Shipped" and cite the commit
  (`a64e649`, #4714), the same way `docs/43`/`docs/51` track phase
  completion.
- **The self-test wasn't wired into CI.** `import_extern_self_test.l`
  existed and presumably passed locally, but neither `Makefile` nor
  `.github/workflows/ci.yml` referenced it (unlike
  `ffi_iface_impl_self_test.l`, wired at `ci.yml:997`). A regression here
  would have gone undetected. **Fixed:** added as a `background: true`
  step in `ci.yml` immediately after the `ffi_iface_impl_self_test.l`
  step, following the identical pattern.

Net effect at the time of the original review: **zero files across
stdlib or the 26 ecosystem libraries used `import extern` or `.new()`** —
not because of resistance to the idiom, but because it landed one day
before this review and the docs said not to use it yet. That adoption gap
itself is unchanged by this follow-up (fixing the docs/CI enablement
blockers doesn't migrate any call sites) — there is still a large,
well-defined, low-risk modernization backlog per §2. §7 has the suggested
rollout order for that remaining work.

---

## 2. FFI modernization backlog (constructor-wrapper → `.new()`)

Every kernel boundary in the repo still uses the pre-D117 pattern:
`@externTarget("Namespace.Type..ctor") @externStatic func newFoo(...): Foo
= ()`. These are pure mechanical migrations once §1 is resolved — delete
the wrapper, call `Foo.new(...)` at the (small number of) call sites.
Concrete examples surfaced across the sweep:

| Library | File | Constructors |
|---|---|---|
| stdlib | `std/_kernel/collections_host.l:23-30` | `newList`, `newListWithCapacity`, `newMap` |
| stdlib | `std/_kernel/http_host.l:20-30` | `HttpMethod`, `HttpRequestMessage`, `StringContent`, `HttpClient`, `HttpClientHandler`, `SocketsHttpHandler` |
| stdlib | `std/_kernel/random_host.l`, `std/_kernel/task.l`, `std/_kernel/process_capture_host.l` | `Random`, `CancellationTokenSource`, `ProcessStartInfo`/`MemoryStream`/`StreamReader` |
| stdlib | `std/_kernel_jvm/collections_host.l:24-33` | JVM parity (`ArrayList`, `HashMap`) |
| lyric-web | `src/web.l:65` | **Done** (PR #5270, #5272) — `HttpListener` and 25+ other wrapper functions (`HttpListenerContext`, `HttpListenerResponse`, `Stream`, `Encoding`, …) migrated to `import extern`/`.new()`. |
| lyric-ws, lyric-mq (gone, pure Lyric since D552), lyric-jobs, lyric-resilience | `_kernel/net/*_kernel.l` | `ConcurrentDictionary`/`ConcurrentQueue` wrappers (5+ occurrences each in mq/jobs kernels) — still open |
| lyric-mail | `src/_kernel/net/mail_kernel.l:41-135` | **Done** (PR #5270, #5272) — `SmtpClient`, `NetworkCredential`, `MailMessage`, `MailAddress`, `MailAddressCollection`, `AttachmentCollection` migrated to `import extern` in `mail.l`. `MemoryStream`/`Attachment` constructor wrappers intentionally kept (no `.new()` benefit for these two call sites). |

`import extern` grouping candidates (files with 3+ scattered single-line
`extern type` declarations that would read more clearly grouped by
namespace): `std/_kernel/json_host.l:18-31` (7 `System.Text.Json` types),
`std/_kernel/http_host.l` (`System.Net.Http` types), and
`lyric-session/src/_kernel/net/session_kernel.l:50-76` (10 StackExchange.Redis
types across 27 lines — the densest single offender found).

**Recommendation:** pick one high-traffic module as the reference
migration (stdlib's `http_host.l` or `collections_host.l` are good
candidates — widely imported, moderate size) and use it to establish the
pattern before sweeping the rest. Property-setter wrappers (e.g.
`mail_kernel.l`'s `smtpSetEnableSsl`/`mailSetFrom` family) are a separate,
lower-priority cleanup — `.new()` doesn't help there; leave them as-is
unless auto-FFI gains property-assignment sugar.

**Correction (2026-07-05), important for anyone picking up this backlog:**
this recommendation is wrong for *any* file under `lyric-stdlib/std/` or
`lyric-compiler/lyric/` (not just the two named candidates). `.new(args)`
with a non-empty argument list cannot be used there yet — attempting it
on `http_host.l` broke the real CI bootstrap (`.github/workflows/ci.yml`'s
`build`/`build-and-test` jobs), not just this sandbox's known seed-
substitution artifact (D-progress-543). Root cause: `scripts/bootstrap.sh
--stage 1` compiles **both** the self-hosted compiler packages **and**
the stdlib bundle using a pinned **stage-0** seed binary (a previous
release), and that seed predates metadata-based `.new(args)` resolution
(`a64e649`, 2026-07-03) — it panics with "auto-FFI call
'System.Net.Http.HttpClient.new(...)' takes arguments, which the
self-hosted emitter cannot resolve without the method's real signature."
This is a real bootstrapping chicken-and-egg problem, not a stale-binary
artifact: the feature can't be used by the very code that bootstraps the
compiler that implements the feature, until a stage-0 seed *containing*
the feature is cut and pinned. Filed as issue #5167 (tracks re-attempting
this backlog once a `.new(args)`-capable seed is available, or scoping
future bootstrap-closure kernel work to zero-argument `.new()` calls
only, which the seed *does* support). Ecosystem libraries (`lyric-cache`,
`lyric-mail`, `lyric-web`, etc.) are compiled by the fully-bootstrapped
final compiler in their own separate `lyric build` step and are **not**
affected by this constraint — `.new(args)` is safe to use there today.

---

## 3. Platform parity gaps (.NET / JVM / native / local)

- ~~**lyric-resilience JVM kernel is non-functional stubs**
  (`src/_kernel/jvm/resilience_kernel.l:17-32` return `false`/no-op by
  default) while the .NET kernel is fully wired. This is more than a
  documentation gap — `Retry`/`CircuitBreaker` silently do nothing useful
  on JVM.~~ **Fixed (#5037):** `Resilience.Kernel.Jvm` now implements the
  real circuit-breaker state machine — a process-global
  `java.util.concurrent.ConcurrentHashMap` (used as its raw, erased type
  via ordinary `extern type` auto-FFI, no `@externTarget`-style generic
  member emission needed) plus a per-entry `ReentrantLock` (the JVM has no
  callable `Monitor.Enter`/`Exit` equivalent — object monitors are only
  reachable via the `synchronized` keyword, which Lyric source can't
  express) guarding the same read-modify-write logic as
  `Resilience.Kernel.Net`. `Retry`/`CircuitBreaker` now work identically
  on both targets.
- **lyric-otel JVM kernel** was an always-`Err` stub; it is now a real
  OTLP/HTTP transport over `java.net.http` (D552 item 2, #8953), tested
  against an in-process collector, and the unimplemented OTLP logs exporter
  and OTLP/gRPC transport were removed from the public API.
- **stdlib JVM gaps**: HTTP Unix-domain-socket support is **fixed**
  (#8560): `std/_kernel_jvm/http_host.l` writes the request to a
  `SocketChannel` and frames it with `Std.HttpClientWire`. Regex timeout (`std/_kernel_jvm/regex_host.l`, tracked #1103)
  is **fixed** — no longer a stub: `hostIsMatch`/`hostMatchOne`/
  `hostReplace` now race each match on a daemon `Thread` against the
  compiled-in timeout, verified against a real catastrophic-backtracking
  pattern.
- **lyric-storage**: only the local-filesystem backend was
  production-grade; the S3 and Azure Blob factories returned
  `NOT_IMPLEMENTED`. _Resolved (docs/decisions/D552, progress
  2026-11-10-storage-remove-s3-azure): `connectS3` and `connectAzureBlob`
  were removed from the public API, so every backend the library exposes
  works._
- **lyric-mq** (resolved, D552): the in-process broker is pure Lyric
  (`Mq.InMemory`, protected types) and works on dotnet and the JVM; the
  RabbitMQ/SQS/Azure Service Bus/Kafka declarations and the BCL kernels were
  removed from the package. _Resolved:_ networked brokers are separate packages
  in `lyric-ecosystem` (`Lyric.Mq.ActiveMq`, `Lyric.Mq.RabbitMq`, `Lyric.Mq.Sqs`)
  that run `Testing.Conformance.Mq` from `lyric-conformance`.
- **lyric-jobs**: `InProcessJobScheduler` works on both targets (pure
  Lyric, no kernel dependency). _Update (2026-11, D552, docs/71):_ the
  Hangfire and Quartz.NET stubs on `dotnet` and the Quartz Scheduler binding
  on `jvm` were removed from the public API, together with
  `NativeJobScheduler` and `Jobs.connect*`. The JVM Quartz kernel scheduled
  real Quartz jobs but could only run a fixed no-op command, never an
  application handler, and the CI suite never selected the `quartz` feature.
  The original text of this entry called it genuine FFI; that stands for the
  binding, not for its usefulness as a scheduler.
- **lyric-search** (issue #5067, revisited). _Resolved (#5408, #8940):_ the
  bare-`extern package` kernels this finding describes were deleted;
  Elasticsearch and Meilisearch are implemented over `Std.Http` and `Std.Json`
  and tested on both targets against fake engines (docs/71 section 1). It is
  `experimental` because no real cluster has run it. Original finding: `search.l`'s public functions
  now genuinely import and dispatch into `Search.Kernel.Net` /
  `Search.Kernel.Jvm` (the wiring gap this section originally described is
  fixed — `searchConnectElasticsearch`, `searchIndex`, `searchQuery`, etc.
  are no longer permanently hardcoded to `Err(...)`). But wiring the call
  through surfaced a **deeper, compiler-level defect**: both kernels bind
  their provider clients via bare `extern package <Dotted.Path> { pub func
  ... }` blocks with no `extern type`/`@externTarget` binding behind them,
  and on the current self-hosted compiler that mechanism does not resolve
  to a real FFI call on *either* target — any call through it compiles but
  throws an unhandled runtime exception ("unsupported method ... no
  matching user method, extern binding, or built-in intrinsic" on MSIL; an
  analogous JVM auto-FFI resolution failure), confirmed with both a
  minimal isolated repro and this package's own unmodified kernel. `search.l`
  now catches that failure and surfaces a typed `Err` instead of crashing,
  but no Elasticsearch/Meilisearch connection can currently succeed on
  either target. This same bare-`extern package` pattern (not confirmed
  working end-to-end) also appears in `lyric-mail` (SES/SendGrid JVM),
  `lyric-db`, `lyric-i18n`, `lyric-lambda`, `lyric-jobs` (JVM; the
  Quartz binding has since been rewritten to auto-FFI and then removed, see
  the lyric-jobs entry above), `lyric-ws`
  (JVM), `lyric-feature-flags`, `lyric-grpc`,
  `lyric-otel`, `lyric-aws-secrets`, `lyric-auth` (JVM), `lyric-aws-xray`,
  and `lyric-session` (JVM, `redis` feature) — none independently verified
  as part of this pass. `lyric-web` (JVM) was independently checked and
  does NOT use this pattern — `Web.Kernel.Runtime`'s JVM kernel
  (`src/_kernel/jvm/web_kernel.l`) uses `extern type` + auto-FFI
  throughout, no bare `extern package`; its full manifest test suite
  passes on `--target jvm` (#7578). `Std.Json`'s JVM kernel was already migrated off
  this exact pattern (D-progress-555) after discovering it produced
  `NoClassDefFoundError`/`VerifyError` at runtime; that migration is the
  template for the real fix (either implement `extern package` codegen in
  both self-hosted backends, or port each affected kernel to `extern type`
  + `@externTarget`, as `lyric-mail`'s and `lyric-session`'s `.NET` kernels
  already do). See `lyric-search/README.md` "Platform parity" for the full
  writeup and reproduction steps. The whole module remains `@experimental`,
  which is still the right marker.

  **Update (#8932, 2026-11-10):** `lyric-db`'s JVM kernel is no longer in that
  list. `Db.Kernel.Jvm` is rewritten as pure Lyric over `extern type` +
  auto-FFI against `java.sql` (`Connection`/`PreparedStatement`/`ResultSet`),
  registered in the manifest, and `lyric-db`'s suites run on `--target jvm`
  against sqlite-jdbc (and in the JVM ecosystem CI job).

**Recommendation** _(done: each library README now names its real backends,
and the stubs were removed, docs/71)_: these backend gaps are individually reasonable
(each is honestly stubbed, not silently broken), but CLAUDE.md's
top-level library list describes several of them (storage, mq, jobs,
search) as if all listed backends are equally real. Add one sentence per
library README naming exactly which backend is production-grade today
and which are stubs, so a new consumer doesn't discover the gap at
runtime.

---

## 4. Aspect idiom currency

Good news first: of the aspect-bearing libraries reviewed (auth,
validation, resilience, feature-flags, storage, mq, jobs, db, logging,
lambda), all but one use current D115/D118 idiom correctly — B-mode
`around(call) -> ret` with `call.proceed()`/`call.qualifiedName` for
argument-independent aspects, and B′-mode `where TArgs has { field: Type
}` row constraints for argument-dependent ones (e.g. `Auth.ValidateKey`'s
`apiKey`, `Storage.ValidateKey`'s `key`, `Mq.Idempotent`'s
`message.id`, `Lambda.DeadlineGuard`'s `ctx`).

One real gap, **now shipped**: `lyric-cache/src/cache_aspects.l`'s
header used to say "The full aspect-weaver wiring (B-mode / C-mode,
around(call), config injection) ... is deferred until that system ships"
— but the aspect weaver shipped in D047, B′-mode in D114, row-typed args
in D115/D118. The file used to only define config records
(`FunctionCacheConfig`/`ItemCacheConfig`) and factory functions, no actual
`pub aspect` templates, even though every sibling library (db, storage,
mq, jobs, validation) had shipped equivalent caching-adjacent aspects
using the exact machinery the old comment claimed didn't exist. The
header comment now says so plainly instead of claiming the weaver is
unshipped, and the file ships two real `pub aspect` templates: a
`FunctionCache` B-mode template keyed on `call.qualifiedName` (all calls
to the matched function share one cache slot), and an `ItemCache`
B′-mode template keyed on a row-constrained `cacheKey` field
(`where TArgs has { cacheKey: String }`, effective key
`call.qualifiedName + ":" + keyPrefix + args.cacheKey` — the
`qualifiedName` component was added after review caught a cross-function
collision risk on `itemCacheStore`'s shared, process-wide store, #5146),
both following `lyric-storage`'s `ValidateKey` as a reference for
expressing the "handler must return `Result[String, E]`" constraint the
templates rely on. Both are verified by a new
`lyric-cache/tests/cache_aspect_weaving_tests.l` (6/6 passing, mirroring
`lyric-auth/tests/auth_aspect_weaving_tests.l`'s pattern of weaving the
template against a real handler and asserting cache hits are observable
as "the handler body did not re-run"), not just a config-shape unit test.

One reviewed-and-rejected suggestion, for the record: a sub-review flagged
`Auth.Aspects.ValidateKey` (`lyric-auth/src/auth_aspects.l:53-58`) for
handling an empty `apiKey` via a runtime `if` instead of a `requires:`
contract clause on `args.apiKey`. That's actually correct as written —
`requires:` violations are runtime asserts/panics (per
`docs/08-contract-semantics.md`), which is the wrong failure mode for
untrusted external input (a missing header shouldn't crash the process);
returning `Err("API key is missing")` is the right behavior and matches
what `validation_aspects.l` does for its own untrusted-input checks. No
change needed here.

---

## 5. Testing gaps

### 5.1 stdlib core — real coverage holes (name-matching false positives excluded)

Cross-checking `std/*.l` against `tests/*.l` by content (not just naming
convention — `testing_mocking.l` is in fact covered by
`tests/mocking_tests.l`, a naming mismatch, not a gap) leaves these
**stdlib modules with genuinely no dedicated test file**: `app.l`,
`console.l`, `core_proof.l`, `directory.l`, `file.l`, `http.l`, `log.l`,
`random.l`, `secure_random.l`, `stream.l`, `testing_property.l`,
`testing_snapshot.l`. Of these, **`file.l`, `directory.l`, and `http.l`
are core, widely-imported I/O surface** and should be the priority — every
ecosystem library that touches the filesystem or makes HTTP calls is
currently relying on untested stdlib primitives. `random.l`/
`secure_random.l` can't test exact output but can and should test range
bounds, non-degenerate distribution, and (for `secure_random`) that
successive calls don't repeat a fixed seed.

**Update:** `file_tests.l`, `directory_tests.l`, and `http_tests.l`
(the last covering everything network-free — URL validation, request/
response construction, the `HttpClientBuilder` fluent API, and
`HttpError` message rendering; live `sendAsync`/`getAsync`/`postAsync`
calls remain out of scope per §5.2) now exist and are wired into CI.
Writing them surfaced a much larger, previously-undiscovered gap:
**roughly 33 of the 35 files in `lyric-stdlib/tests/` have no CI wiring
at all** — the directory's legacy `func main(): Unit` convention was
apparently designed for an F#-era test runner
(`StdlibLyricTests.fs`/`bootstrap/tests/Lyric.Emitter.Tests`) that no
longer exists in this repository, and nothing replaced it except one
single-file exception (`parse_tests.l`, wired for `--target jvm` only).
Filed as **issue #5077** rather than addressed here, since fixing it
means either migrating ~33 files to `@test_module` or building a
generic loop-and-run CI step — a materially bigger job than closing this
section's original 3-file gap.

**Update 2:** `http_tests.l` initially shipped with 5/10 tests failing in
CI, which turned out to be three real, previously-undiscovered self-hosted
MSIL codegen bugs (opaque-type field visibility, a qualified user function
shadowed by a same-named compiler intrinsic, and cross-package Option-field
construction hint erasure) plus one unrelated stdlib bug (`StringContent`'s
`Content-Type` argument was pre-composed with `; charset=utf-8`, which the
constructor appends itself, throwing `FormatException` at every text-body
call site) — not a tool artifact as first assumed. All four are fixed;
`http_tests.l` is 10/10. Full root-cause writeup in
`docs/03-decision-log.md` D-progress-596; the corrected
D-progress-543 addendum documents the wrong initial conclusion this
session retracted.

**Update 3 (issue #5435):** `lyric-stdlib/std/_kernel/http_server.l`
(`Std.HttpServer`, the `.NET` kernel underneath the server side of
`http.l`) went through an auto-FFI refactor in PR #5354 with no
dedicated regression test at the time — a gap this section didn't
separately enumerate above because that scan cross-checked `std/*.l`
against `tests/*.l`, and `Std.HttpServer`'s public surface lives
directly in `_kernel/http_server.l`, not a `std/http_server.l` wrapper.
That gap is now closed, incidentally, by
`lyric-compiler/lyric/http_roundtrip_self_test.l` (added for #5560/
#5561, `docs/03-decision-log.md` D-progress-649): it drives real
GET/POST/`sendAsync` round trips against a live `Std.HttpServer`
listener in a child process and asserts server-observed method/path/
headers/body on every call, which exercises exactly the refactored
auto-FFI chain PR #5354 introduced (`startListener`'s
`l.get_Prefixes().Add(prefix)` / `l.Start()`, `nextContext`'s
`l.GetContext()`, `requestMethod`'s `c.get_Request().get_HttpMethod()`,
`requestPath`'s `c.get_Request().get_Url().get_AbsolutePath()`,
`requestBody`'s `req.get_InputStream()`/`get_ContentEncoding()` read,
and `stopListener`'s `l.Stop()`). It is wired into CI
(`.github/workflows/ci.yml`, "Std.Http round-trip self-test" step,
`--target dotnet`) and was re-run as part of #5435's triage
(`lyric test --target dotnet lyric-compiler/lyric/http_roundtrip_self_test.l`
against a freshly built stage-1 + full stdlib): 3/3 passing (GET
round-trip, POST round-trip, `sendAsync` round-trip with a custom
request header). No new test was added for #5435 — one already
existed and covers the named surface; adding a second live-listener
test would be redundant.

### 5.2 Ecosystem libraries — untested public APIs behind "requires live service" comments

A recurring pattern: a public function's only test coverage is
constructing its input/output records, while the function itself is
skipped with a comment like "requires a live server, not exercised here."
This is reasonable when no test-double infrastructure exists yet, but
several of these are core, not edge-case, functionality:

- **lyric-lambda** (`tests/lambda_tests.l:10-11`): `serve()` and the four
  runtime-kernel dispatch loops (aws/jvm/local/web) have zero invocation
  tests. Given `docs/35-lambda-library.md`'s scope (SQS/SNS/S3/
  EventBridge/DynamoDB/Kinesis event handlers, TOKEN/REQUEST/HTTP
  authorizers), the **local** kernel is exactly the one that shouldn't
  need a live AWS account to test — it's the in-process test double.
  Recommend building event-source-specific dispatch tests against the
  local kernel first (one per handler type), since that infrastructure
  already exists and needs no network access. **Update:** the local
  kernel turned out to be a real listening HTTP server (`serve()` blocks
  indefinitely), not an in-process double — actually dispatching a
  synthetic event through it needs server lifecycle test infrastructure
  (spawn/wait-ready/HTTP-call/shutdown) that doesn't exist anywhere in
  this repo yet (checked `lyric-web` for precedent; found none). Still
  open — see §7 item 5.
- **lyric-aws-secrets** (`tests/secrets_tests.l:5-6`): `init()`,
  `getSecret()`, `getParameter()` are untested; so is the `ttlSeconds`
  caching logic and the `AccessDenied`/`DecryptionError`/`ParseError`
  error paths. The library ships a `secrets_kernel_local.l` — same
  opportunity as lambda above. **Update:** `init()`/`getSecret()`/
  `getSecretField()`/`getParameter()`/`getParameterRaw()` now have tests
  against the local kernel's deterministic always-`Ok`/always-`NotFound`
  contract (unlike lambda's, this local kernel genuinely is a pure no-op,
  so no server infrastructure was needed). `ttlSeconds` caching and the
  `AccessDenied`/`DecryptionError`/`ParseError` paths live in the AWS SDK
  backend specifically (the local kernel ignores `ttlSeconds` and never
  constructs those variants) and still need live AWS credentials to
  test — out of scope here, unchanged. See §7 item 5.
- **lyric-aws-xray** (`tests/xray_tests.l`): a single "package can be
  imported" smoke test. No coverage of `currentSubsegment()`,
  `annotate()`, `metadata()`, or the `Tracing` aspect weaving. Also
  inconsistent: `xray.l` marks itself `@experimental`, which is at least
  honest about the test gap, but the aspect weaving specifically (pure
  Lyric, no AWS dependency) is testable today with a mock subsegment
  handle and should be.
- **lyric-grpc** (resolved by D281): the client is now tested end to end on
  both targets against in-process servers (`tests/client_dotnet_tests.l`,
  `tests/client_jvm_tests.l`: unary, streaming, metadata, deadline and
  error-status cases). Server hosting remains untested because it is
  unimplemented (#8642).
- **lyric-docker** (`tests/basic_operations_tests.l`): only stream
  demultiplexing is tested; zero coverage of container/image operations,
  error paths, or auth/config. `docker_api.l:14-23`'s
  `DockerResponsePlaceholder` is an explicitly-labeled Phase 1 placeholder
  per `docs/54` — expected, not a new finding, but worth linking from the
  test file so the gap is traceable to the tracked doc.
- **lyric-mail**: SMTP connectivity itself isn't exercised (only the
  pure-Lyric `EmailMessage`/`Attachment` envelope is); SES/SendGrid are
  placeholder bindings pending Testcontainers infra (`mail_kernel.l:9`,
  tracked #780 follow-up) — already tracked, no new issue needed.
- **lyric-feature-flags**: `FlagGated` aspect weaving is now covered by
  `tests/flags_aspect_weaving_tests.l` (D-progress-627) — it applies
  `FlagGated` to a real handler and drives it through the weaver
  end-to-end. `FlagVariant` remains untested (it's still an unwoven
  stub per `flags_aspects.l`'s own doc comment).
- **lyric-i18n**: no coverage for `fromJson` parse errors or a fully
  exhausted locale-fallback chain (request locale absent, primary
  fallback absent, secondary fallback absent).
- **lyric-web / lyric-ws**: CORS, rate-limiting, and aspect weaving are
  tested; **update (see D124):** `lyric-web` routing/handler dispatch,
  static file serving, and the middleware pipeline are now implemented
  (`Web.dispatch`, built on `Std.HttpServer`) and covered by
  `lyric-web/tests/dispatch_tests.l` — the "pending compiler/runtime
  milestone" framing below no longer applies to `lyric-web`; it was never
  a compiler gap, `Web.serve()` simply never matched requests against
  registered routes (D124's root cause). WebSocket connection lifecycle
  (`lyric-ws`) is untouched by D124 and remains untested.

### 5.3 `lyric-testing` mock coverage vs. the interfaces it should cover

**Update (2026-12-02):** every mock named below exists, the Ws pair
(`Testing.Ws`) included; `MockDbConnection`, `MockJobScheduler`, `MockSearchClient`,
`MockQueueConsumer` and `MockTranslationStore` shipped, and the suites that
hold them to the interface contracts are in `lyric-conformance`. The text
below is the audit as written.

`Lyric.Testing` ships `MockMailSender`, `MockStorageBucket`,
`MockMessageQueue`, `MockSessionStore`, `MockFlagStore`, `TestClock`. Cross-
referencing against every ecosystem interface that plausibly needs a test
double surfaces concrete missing mocks: **`MockDbConnection`** (lyric-db),
**`MockJobScheduler`** (lyric-jobs — `InProcessJobScheduler` exists in
lyric-jobs itself but isn't part of the shared testing library),
**`MockSearchClient`** (lyric-search), **`MockQueueConsumer`**
(lyric-mq — only the publish side is mocked, not `QueueConsumer`/
`DeadLetterStore`), **`MockTranslationStore`** (lyric-i18n), and
**`MockWsHandler`/`MockWsRegistry`** (lyric-ws). Also already tracked and
worth reiterating here since it compounds every mock above: `testing.l:13-14`
documents that all current mocks simulate only the happy path — no
failure-injection hooks (tracked #410). Given how many of the gaps in
§5.2 are literally "no live-service test double," closing #410 and adding
the mocks above would unblock a large fraction of the testing gaps found
in this review at once.

**Update (issue #5133, D-progress-810):** the narrower of the two bugs
bisected here — an interface-typed value extracted from a
`Result`/`Option` returned by another cross-package interface method,
then dispatched through a further interface method call
(`Db.DbConnection.transaction(): Result[Db.DbTransaction, Db.DbError]`,
then `tx.commit()` on the unwrapped value) — is **confirmed fixed**:
`MockDbConnection`/`MockDbTransaction` have been added to `testing.l` for
real and are exercised end-to-end against `lyric-db`'s actual
`DbConnection`/`DbTransaction` interfaces in
`lyric-testing/tests/testing_tests.l`, with the full 44-test suite green.
The broader "several new `impl` blocks in one file causes widespread
`InvalidProgramException`, including on pre-existing untouched code" claim
could **not be reproduced** in this session, despite a same-file,
same-package repro deliberately built to mirror the original five-
interface-pair shape (interface-returning-interface via `Result`/`Option`,
`async` interface methods, and re-checks of early pairs after later pairs
were added — see `lyric-compiler/lyric/multi_impl_iface_result_self_test.l`).
`MockSearchClient`, `MockQueueConsumer`, and `MockWsHandler`/
`MockWsRegistry` remain unadded — not because of any remaining #5133
corruption, but because building `lyric-search` as a restored path
dependency hits the separate, already-identified `lyric-search`
contract-metadata-synthesis blocker (`unknown type name 'JsonElement'`)
noted in the issue's own triage comment; `lyric-mq`/`lyric-ws` mocks were
simply not attempted this round to keep the fix scoped to what could be
verified end-to-end. See D-progress-810 for full detail.

---

## 6. Stale comments to clean up (not functional bugs)

- `lyric-storage/src/storage.l:424-425,467` — leftover bootstrap-era
  comments ("SFor not supported in bootstrap", "once codegen lands") from
  before the self-hosted compiler shipped `SFor`/full codegen. Delete;
  they actively mislead a reader into thinking a feature is still
  missing.
- `lyric-cache/src/cache_aspects.l` header — see §4; **fixed**.
- `docs/47-import-extern-syntax.md`, `docs/48-constructor-shorthand.md`
  status headers — see §1; **fixed**.

---

## 7. Suggested rollout order

1. ~~Update `docs/47`/`docs/48` status headers to "Shipped" (§1) and wire
   `import_extern_self_test.l` into `Makefile`/`ci.yml` self-test
   targets.~~ **Done** (same-day follow-up to #5032).
2. ~~Pick one stdlib kernel file (`http_host.l` or `collections_host.l`) as
   the reference `.new()`/`import extern` migration; use it as the
   pattern for the rest of §2's backlog.~~ **Redirected, not done as
   originally scoped** — attempting `http_host.l` broke the real CI
   bootstrap (see §2's correction and issue #5167): `.new(args)` isn't
   usable in `lyric-stdlib/`/`lyric-compiler/` until a `.new(args)`-
   capable stage-0 seed is cut. **Done instead** on a genuinely safe
   target: `lyric-web/src/web.l`'s `newHttpListener()` — a zero-argument
   constructor wrapper, and `lyric-web` is an ecosystem library compiled
   by the final bootstrapped compiler, not part of the bootstrap closure
   — now uses `HttpListener.new()` directly. All 34 `lyric-web` tests
   pass unchanged. `collections_host.l` and the rest of the stdlib/
   compiler backlog remain blocked on #5167. **Update (PR #5270,
   #5272):** the ecosystem-library half of this backlog is now **done**
   for `lyric-mail` (all `mail_kernel.l` types migrated to `import
   extern` except the intentionally-kept `MemoryStream`/`Attachment`
   constructor wrappers) and `lyric-web` (25+ additional wrapper
   functions removed beyond the original `HttpListener.new()` slice,
   covering `HttpListenerContext`, `HttpListenerResponse`, `Stream`,
   `Encoding`, etc.). `lyric-ws`/`lyric-mq`/`lyric-jobs`/
   `lyric-resilience`'s `_kernel/net/*_kernel.l` remain open for the
   same treatment.
3. ~~Close the stdlib I/O test gap: `file_tests.l`, `directory_tests.l`,
   `http_tests.l` (§5.1) — highest leverage since every ecosystem library
   built on top inherits the coverage.~~ **Done** — see §5.1's update.
   Surfaced a bigger follow-on (issue #5077: ~33 of 35 stdlib test files
   have no CI wiring at all).
4. ~~Fix `lyric-cache/src/cache_aspects.l` (§4) — either ship the two
   templates or correct the comment.~~ **Done** — both `FunctionCache`
   (B-mode, keyed on `call.qualifiedName`) and `ItemCache` (B′-mode,
   row-constrained on `cacheKey`) templates now ship, verified by a new
   `cache_aspect_weaving_tests.l` (6/6 passing) that weaves each
   template against a real handler and asserts cache hits/misses at
   runtime, not just config-record shape.
5. ~~Add local-kernel-backed tests for lyric-lambda event handlers and
   lyric-aws-secrets (§5.2) — no live-service dependency required, so this
   is pure engineering time, not blocked on infra.~~ **Partially done.**
   lyric-aws-secrets: `init()`/`getSecret()`/`getSecretField()`/
   `getParameter()`/`getParameterRaw()` now have real tests against the
   local no-op kernel's always-`Ok`/always-`NotFound` contract, run via a
   new CI step (`--features local`). Along the way, discovered and fixed a
   latent gap: `lyric-aws-secrets/lyric.toml` has no `default` feature (an
   established repo-wide pattern for backend-*choice* features — matches
   `lyric-mail`/`lyric-search`), so the plain `lyric test` invocation
   builds with **zero** features active and `AwsSecrets.Kernel.Net`'s
   three candidate files all erase; any test that actually calls into it
   crashes (`InvalidProgramException`) rather than compiling the local
   backend. Not a compiler bug — the fix is running these specific new
   tests with `--features local` explicitly (a new CI step), not changing
   the package's feature defaults. lyric-lambda: unlike aws-secrets' local
   kernel (a pure no-op), `Lambda.Kernel.Runtime`'s local backend
   (`lambda_kernel_local.l`) is a **real** listening HTTP test server —
   `serve()` blocks indefinitely, and no test infrastructure anywhere in
   this repo (checked `lyric-web`, which has the same "local test server"
   shape) spins up a server and drives it with a live HTTP round-trip in
   a unit test. Added a CI step building lyric-lambda's existing test
   suite with `--features local` (guards the local kernel package itself
   still links cleanly), but did not add new dispatch-loop tests — that
   needs actual async server lifecycle test infrastructure (spawn, wait
   for ready, HTTP client call, shutdown) this pass didn't build. Left
   open, scoped narrower than the original item.
6. ~~Track backend-completeness asymmetry (§3) with one README sentence
   per library naming which backend is real vs. stubbed...~~
   `lyric-resilience`'s JVM kernel (§3, issue #5037) — the one exception
   that got a dedicated issue rather than just a README sentence, since a
   silent no-op is worse than an undocumented stub — **shipped a real fix
   on `main` while this PR was open.** The remaining backend-completeness
   asymmetries (mq/jobs brokers, search backends; storage S3/Azure removed, D552) still
   need the one-README-sentence-per-library treatment.
7. Expand `lyric-testing` mocks per §5.3, prioritized by #410
   (failure-injection) since it multiplies the value of every mock added
   after it. **Partially done:** `MockDbConnection`/`MockDbTransaction`
   landed (issue #5133 resolved for this pair, D-progress-810).
   `MockSearchClient` remains blocked on the separate `lyric-search`
   contract-metadata-synthesis gap; `MockJobScheduler`,
   `MockQueueConsumer`, `MockTranslationStore`, and
   `MockWsHandler`/`MockWsRegistry` are still open, unblocked follow-up
   work.

---

## 8. `import extern` selector groups corrupt `Lyric.TestSynth` reconstruction (found and fixed while closing §7 item 1)

Wiring `import_extern_self_test.l` into CI (§7 item 1, `ci.yml`) turned it
red on the first run: `lyric test --target dotnet
lyric-compiler/lyric/import_extern_self_test.l` aborted with a cascade of
`P0040: expected an item declaration` errors and `B0001: MSIL compilation
failed`.

**Root cause** (`lyric-compiler/lyric/parser/parser_core.l::parseImportDecl`,
around line 757 before the fix): after parsing an import's optional
`.{...}` selector group, the function set `endSp` from `path.span` —
the module-path span only — and left it there unless a top-level `as
Alias` followed the whole declaration. For any import with a selector
group and no top-level alias (`import Foo.{A, B}`, `import extern
System.{ Math as SystemMath }`, …), the recorded `ImportDecl.span` ended
right after the module path, silently **excluding** the entire `.{...}`
group from the span.

This has no effect on normal `lyric build` (the type checker consumes the
already-correctly-parsed `selector`/`asAlias` fields directly, not the
span), which is why it was invisible until now. It matters only to
`Lyric.TestSynth` (`lyric-compiler/lyric/test_synth/test_synth.l:291,296`),
which reconstructs a `@test_module` file's prelude by literally slicing
the original source text at each `ImportDecl.span` and then resuming
"the rest of the file" from the **last** import's span end offset. With
the span truncated:
- if the truncated import is not the last one, its `.{...}` group is
  silently dropped from the reconstructed source (an undetected import
  loss, not a parse error);
- if it **is** the last import (as in `import_extern_self_test.l`, whose
  third and final import is the `import extern` line), the "rest of
  file" slice starts mid-declaration — right after the module path,
  before the `.{...}` group — so the dangling `.{ Math as SystemMath }`
  text gets re-emitted as if it were a new top-level item, which is
  exactly the `P0040` cascade observed.

Searching the whole repository for `@test_module` files using the
`.{...}` selector-group import form (`import Foo.{A, B}` or the `pub
use`/`import extern` variants) turned up **zero** matches other than the
new self-test — this is why a bug affecting any selector-group import
combined with `Lyric.TestSynth` has never surfaced before: no existing
test file happened to combine the two.

**Fix, attempt 1 (reverted):** the first fix recorded the selector group's
closing `}` span in an `Option[Span]` `var` declared just above the
`if`-expression that parses the selector, mutated from inside a `match`
arm nested *inside* that `if`-expression's true branch, then read back
out after the `if`-expression completed. This compiled cleanly (stage 1
built without error), but crashed **at runtime** the moment the freshly
built self-hosted parser actually executed `parseImportDecl` against
`import_extern_self_test.l`: `System.NullReferenceException` in
`Lyric.Parser.Program.joinSpans`, called from `parseImportDecl`. Pushing
a fix that compiles but has never actually been run is exactly the trap
this section exists to call out — CI caught it (see §7 item 1's
follow-up push history), but it's worth naming as a mistake made and
corrected within this same PR, not glossed over.

The likely cause: mutating an outer `var` of an `Option`-of-`record` type
from within a `match` arm that is itself nested inside an `if`-expression
branch is a capture/closure pattern this exact shape does not appear to
be exercised anywhere else in the self-hosted compiler's own source — a
plausible, still-immature corner of the self-hosted compiler's own
codegen for mutable-variable capture (the kind of gap `docs/41`/`docs/44`
catalogue elsewhere), rather than a logic error in the fix itself.

**Fix, attempt 2 (as landed):** sidesteps the question entirely rather
than chasing the capture bug: the selector-group parsing was pulled out
into its own function, `tryParseImportSelectorGroup`, returning a single
`Option[SelectorGroupParse]` value — a small helper record pairing the
parsed `ImportSelector` with its end span — computed and returned in one
expression, with no outer `var` mutated from a nested scope. `parseImportDecl`
then derives both `selector` and `endSp` from that one value via two
independent top-level `match` expressions, mirroring the file's own
existing `NameAndSpan` convention ("avoids tuple returns") one function
up. This is the same semantic fix as attempt 1, restructured to avoid
whatever attempt 1's capture pattern tripped over.

**Verification note:** this sandbox cannot build stage 0 (`scripts/mint-stage0-fsharp.sh`
fails — no GitHub API access for the release download, the same
constraint `docs/03-decision-log.md` D-progress-543 documents for a
different symptom) [historical: `scripts/mint-stage0-fsharp.sh` and
`LYRIC_BOOTSTRAP_MINT` were decommissioned by D125/D126 — stage 0 is now a
downloaded self-hosted seed release; the "no GitHub API access" constraint
now applies to that download instead], so neither fix attempt could be locally compiled and
run before pushing. CI — which *can* build stage 0 — is the actual
verification for this fix, and attempt 1's runtime crash is direct proof
that "it compiles" is not sufficient evidence of correctness in this
environment. **Update:** CI's `compiler-self-tests-dotnet-a` job (which
builds stage 0/1 from source and then runs `import_extern_self_test.l`
against it) passed clean on attempt 2 — the fix is confirmed, not just
reasoned through.

**Follow-up (issue #5049 / D-progress-595):** attempt 1's runtime crash was
tracked as issue #5049 to investigate whether it indicates a genuine
self-hosted MSIL codegen gap for this control-flow shape. A follow-up
session, working from a sandbox that *could* build stage 0 from source
(via `git fetch --unshallow` + `scripts/mint-stage0-fsharp.sh`, unlike this
sandbox) [historical: this script no longer exists — D125/D126 replaced it
with a downloaded self-hosted seed release for stage 0], restored attempt 1's code verbatim into `parseImportDecl`,
rebuilt the self-hosted toolchain from it, and ran the rebuilt compiler
against both a synthetic selector-group import and this exact file
(`import_extern_self_test.l`) — across six escalating-fidelity attempts,
none reproduced the crash. See D-progress-595 for the full account. The
shape is now permanently covered by
`lyric-compiler/msil/msil_self_test_m89.l` regardless; issue #5049 remains
open pending someone testing whether the crash was specific to CI's
non-mint stage-0 bootstrap path.

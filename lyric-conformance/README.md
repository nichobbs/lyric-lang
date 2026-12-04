# lyric-conformance

**Stability:** `stable`

The conformance suites of the library interfaces: one function per interface
that takes a factory for an implementation and checks the contract the
interface documents (D552). An in-tree backend, a mock and an out-of-tree
backend all run the same suite.

## Targets

`dotnet`, `jvm` and `native`. The package depends only on the interface
packages (`lyric-cache`, `lyric-feature-flags`, `lyric-session`, `lyric-mq`,
`lyric-storage`, `lyric-jobs`, `lyric-search`, `lyric-i18n`), so a backend can
run its suite on every target it supports. The mocks are in `lyric-testing`, which also
needs `lyric-db` and `lyric-mail` and is `dotnet` only; the suites were part of
that package until D604.

On native a panic cannot be caught (D-N-003): a backend that panics inside a
case ends the run with the panic's message, where `dotnet` and the JVM record
it against the case and go on. Failed expectations are collected and reported
together on every target.

`Testing.Conformance.Search` has not been run on native: there is no in-tree
`SearchClient` that works there yet. `Testing.Conformance.I18n` passes on all
three targets.

`lyric-db` builds for `dotnet` and the JVM only (D603), so the `DbConnection`
and `DbTransaction` suites cannot live in this package without costing it its
native build (the problem D604 solved for the mocks). They are
`Testing.Conformance.Db` in `lyric-testing`, which depends on `lyric-db`
already; see "Db" below.

## Packages

| Package | Purpose |
|---|---|
| `Testing.Conformance` | Harness shared by the suites (`Checks`, `runCase`, `requireConformance`) |
| `Testing.Conformance.Cache` / `.Flags` / `.Session` / `.Mq` / `.Storage` / `.Jobs` / `.Search` / `.I18n` | One conformance suite per library interface |
| `Testing.Conformance.Db` (in `lyric-testing`, not this package) | `DbConnection` and `DbTransaction`, in two suites |

## Using a suite

Declare the package and the interface it tests, then call the suite from a
test:

```toml
[dependencies]
"Lyric.Conformance" = { workspace = true }
"Lyric.Cache"       = { workspace = true }
```

```lyric
import Testing.Conformance
import Testing.Conformance.Cache as CacheConformance

test "MyRedisCacheStore conforms to CacheStore" {
  requireConformance(CacheConformance.run({ -> connectMyStore() }, { n -> sleepSeconds(n) }))
}
```

A suite never stops at the first failed expectation: every case runs, and
`requireConformance` then fails the calling test once, naming each failed
expectation.

| Suite | Interface | Factory |
|---|---|---|
| `Cache.run(factory, advanceSeconds)` | `Cache.CacheStore` | fresh store; a hook that moves the store's clock (or sleeps) |
| `Flags.run(factory)` | `Flags.FlagStore` | `(entries) -> store` seeded with the entries |
| `Session.run(factory)` | `Session.SessionStore` | fresh store |
| `Mq.runQueue(factory)` | `Mq.MessageQueue` + `Mq.QueueConsumer` | fresh queue as `QueueEnds` |
| `Mq.runDeadLetterStore(factory)` | `Mq.DeadLetterStore` | `(maxEntries) -> store` |
| `Storage.run(factory)` | `Storage.StorageBucket` | fresh, empty bucket |
| `Jobs.run(factory)` | `Jobs.JobScheduler` | fresh scheduler (submission, status, cancel, cron; handler execution is backend-specific) |
| `Search.run(factory)` (async) | `Search.SearchClient` | client over a fresh backend; `index` must make the document visible to `search` |
| `I18n.run(factory)` | `I18n.TranslationStore` | `(entries) -> store` seeded with the entries (`I18n.entry(locale, key, text)`) |
| `Db.runTransactions(factory)` (`lyric-testing`) | `Db.DbConnection` + `Db.DbTransaction` | connection to a fresh, empty database: transaction state machine and `PARAM_COUNT_MISMATCH` |
| `Db.runSql(factory)` (`lyric-testing`) | `Db.DbConnection` + `Db.DbTransaction` | connection to a fresh, empty database: DDL, parameterised writes, typed reads, NULL, commit and rollback visibility |

Where backends legitimately differ the suite accepts exactly the documented
alternatives: `presignedUrl` succeeds or answers `NOT_SUPPORTED`, and `put`
with user metadata stores it or answers `USER_META_UNSUPPORTED`. The session
suite pins the secure behaviour: `set` on an unknown session is
`SESSION_NOT_FOUND` and never creates the session.

### Db

`Testing.Conformance.Db` is in `lyric-testing` (import `Testing.Conformance.Db`,
depend on `"Lyric.Testing"`; `dotnet` and the JVM). It is two suites because the
contract has two halves. `runTransactions` needs no SQL engine's behaviour: a
finished transaction answers `query`, `execute` and `commit` with
`TX_FINISHED`, `rollback` is idempotent, a statement whose placeholders do not
match its parameters is `PARAM_COUNT_MISMATCH` before any driver is reached.
`MockDbConnection` and every real backend run it. `runSql` pins what only a
database answers (DDL, affected-row counts, typed reads, NULL, that parameters
are values, that a committed transaction is visible and a rolled-back one is
not); `MockDbConnection` keeps no data and does not run it, and a rejected
statement is checked to be an `Err`, not for a code, because each backend
names its own.

### I18n

The interface has no mutating operation, so the factory takes the entries to
seed. The suite pins an exact locale match, the language fallback of a regional
locale, a missing key coming back as the key, placeholder substitution (once,
unknown placeholders left as written, the `maxSubstitutionOutputLength` bound)
and `availableLocales`; `hasKey` only for exact matches, because the interface
does not say whether it follows the fallback. `MockTranslationStore` marks a
missing key as `[locale:key]` by default so a test can see it; run it through
`Testing.markMissingKeys(store, false)` for this suite.

### Search against the Elasticsearch and Meilisearch backends

`lyric-search/conformance/` (a separate project, since `lyric-conformance`
depends on `lyric-search`) runs `Search.run` over HTTP against both of
`lyric-search`'s backends, one feature at a time, against stateful in-memory
fakes (`lyric-search/conformance/src`): `scripts/ci/search-conformance.sh`, on
dotnet and the JVM. **No case is skipped.** What the fakes model, because the
contract depends on it: Elasticsearch makes a write visible to `_search` only
after a refresh (reading a document by id is real time), and Meilisearch
applies each write as an asynchronous task and refuses a filter or sort on an
attribute the index did not declare in `filterableAttributes` or
`sortableAttributes`. Both fakes return a 400 for a request they do not
understand, so a backend cannot pass by sending something they ignored.

What a fake cannot prove, and the suite therefore does not claim for a real
engine: analyzers beyond lowercase word splitting, relevance order (hits with
no sort come back in insertion order), Meilisearch's typo tolerance, mapping
validation (an Elasticsearch `text` field cannot be sorted on without
`fielddata`), highlighting, and the real engines' error texts. The suite sorts
on `color`, a single-word field, because an analysing engine has no order to
give for a multi-word `name`. It creates its index with an empty mapping, and
the factory wraps `createIndex` to supply the declarations each engine needs
(`keyword` fields for Elasticsearch, `filterableAttributes` and
`sortableAttributes` for Meilisearch) through the `mappingJson` argument. The
run found one defect in the backend: Elasticsearch writes did not ask for a
refresh, so a document was not searchable after `index` returned; `index`,
`indexBatch` and `delete` now send `refresh=wait_for`. Neither backend has been
run against a real cluster in CI (docs/71).

## Tests

`tests/conformance_tests.l` runs each suite against the in-tree backend of its
interface (in-process cache, flag, session and job stores, the in-memory
broker and dead-letter store, the local filesystem bucket), and the cache
suite against a store that forgets what it is given, so a suite that cannot
fail is caught. None of these cases needs a caught panic, so the file runs on
every target (it also runs the i18n suite against the in-process store):

```sh
lyric test --manifest lyric-conformance/lyric.toml                 # dotnet
lyric test --manifest lyric-conformance/lyric.toml --target jvm
```

The cases that do need one (a backend that panics, `requireConformance`
failing its caller) and the mocks' own conformance are in
`lyric-testing/tests/conformance_tests.l`.

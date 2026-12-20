# Ecosystem phase 3 leftovers: Ws mock, Db and i18n suites, search against both backends, JVM audit (docs/71)

Closes docs/71 phase 3. Each item was checked against `main` first.

- **Ws mock (#8968), was missing.** `Testing.Ws` in `lyric-testing`
  (`src/ws_mock.l`): `MockWsRegistry` (a `Ws.WsRegistry` that records frames and
  closes and answers `SEND_FAILED`, `CLOSE_FAILED` and `INVALID_CLOSE_CODE` as the
  real registry does), `MockWsHandler`, and the drivers `connect`, `receive`,
  `disconnect` and `transportError` that play the client against any
  `Ws.WsHandler`. A handler that answers `Err` has the error passed to its own
  `onError` and the connection stays open, which is what `Ws.createEndpoint` does
  (the `Ws.WsHandler` doc says the kernel closes it; the code does not). It is a
  separate package, and not a `TestContext` field, so `import Testing` does not pull
  `lyric-ws` and the `@stable` record keeps its shape. 14 tests on dotnet and the JVM.
- **Db and i18n suites, were missing.** `Testing.Conformance.I18n` is in
  `lyric-conformance` and builds and passes on dotnet, the JVM and native.
  `Testing.Conformance.Db` (`runTransactions`, `runSql`) is in `lyric-testing`,
  not `lyric-conformance`: `lyric-db` has no native build, so depending on it
  would cost `lyric-conformance` its native build (D603, D604). Both run against
  the in-tree backends (SQLite `:memory:` on dotnet and the JVM, the in-process
  translation store) and the mocks, and each is shown to fail a deliberately broken
  implementation. Running them found two mocks off their interfaces:
  `MockDbConnection` and its transactions never answered `TX_FINISHED` or
  `PARAM_COUNT_MISMATCH`, and `MockTranslationStore` had no language fallback and a
  naive substitution; both now follow the contract (the latter delegates to the
  in-process store, and keeps its `[locale:key]` marker for a missing key behind
  `markMissingKeys`, on by default). The JVM run also showed that `execute` is for
  DML (sqlite-jdbc refuses a SELECT), which the suite now respects.
  `lyric-testing` declares `[nuget]` for the SQLite run and
  `scripts/ci/testing-tests.sh` restores it and sets `LD_LIBRARY_PATH`; the matrix
  and `detect-code-changes.sh` dependency lists gain db, i18n, ws, auth and
  resilience.
- **Search against both backends, was mock-only.** `lyric-search/conformance/` is
  a test project (not published) that runs `Testing.Conformance.Search` over HTTP
  against stateful fakes of Elasticsearch and Meilisearch, one backend feature at a
  time (`scripts/ci/search-conformance.sh`, in the `search` CI entry and, serially,
  in `jvm-ecosystem-suites.sh`). No case is skipped. The fakes model
  Elasticsearch's refresh visibility and Meilisearch's task queue and
  `filterableAttributes`/`sortableAttributes`, and are shown to refuse what the
  engines refuse. What they cannot prove is in `lyric-conformance/README.md`.
  Two corrections came out of it: the Elasticsearch backend did not wait for a
  refresh, so a document was not searchable after `index` returned, and now sends
  `refresh=wait_for` on `index`, `indexBatch` and `delete`; and the suite sorted on
  the multi-word `name`, which no analysing engine can order, so it sorts on the
  single-word `color` (same expected orders), with the index declarations supplied
  by the factory through `createIndex`'s `mappingJson`.
- **JVM coverage audit.** Every non-graphics, non-native library has a JVM run in
  CI except `lyric-validation` (stable, pure Lyric). Its suites pass on the JVM
  (77 and 9 tests) and it joined `jvm-ecosystem-suites.sh`. No exemption is needed;
  the table is in docs/71 section 3.

Docs: docs/71 (phase 3 done, what remains), CLAUDE.md, chapter 29 matrix rows,
docs/12 item 3, docs/57, and the lyric-conformance, lyric-testing, lyric-search,
lyric-db and lyric-i18n READMEs. Verified with a from-source `./bin/lyric`.

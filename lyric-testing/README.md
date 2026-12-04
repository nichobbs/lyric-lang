# lyric-testing

**Stability:** `stable`

Mock implementations and assertion helpers for unit testing Lyric applications
without real infrastructure.

## Targets

`dotnet` and `jvm`. The mocks cover every library interface, including
`lyric-db` and `lyric-mail`, which have no native backend. `[package] targets`
says so, so a build for native stops with `F0054`/`F0055` rather than in the
middle of a dependency. The JVM build once failed with J002 in
`MockMessageQueue` (D609). On the JVM the Maven dependencies of `lyric-db` and
`lyric-mail` are restored first (`lyric restore --manifest
lyric-testing/lyric.toml --target jvm`); `scripts/ci/testing-tests.sh` runs
both targets.

## Packages

| Package | Purpose |
|---|---|
| `Testing` | Core mock types, `TestContext` factory, and assertion helpers |

## Conformance suites

The conformance suites (`Testing.Conformance` and `Testing.Conformance.Cache`
/ `.Flags` / `.Session` / `.Mq` / `.Storage` / `.Jobs` / `.Search`) are the
`lyric-conformance` package since D604. It depends only on the interface
packages and builds for `dotnet`, the JVM and native; see its README for the
suites and how to run one. A package that imported them through `Lyric.Testing`
declares `"Lyric.Conformance"` as a dependency instead; the imports do not
change.

This package's `tests/conformance_tests.l` runs those suites against the mocks
that implement the same contracts (`MockJobScheduler`, `MockSearchClient`),
and holds the negative tests that need a panic to be caught: a store that
panics fails its case and not the run, and `requireConformance` fails its
caller.

## Mocks added alongside the suites

`MockJobScheduler` (records submissions; `completeJob`/`failJob` drive the
outcome), `MockQueueConsumer` (scripted deliveries, records ack/nack),
`MockSearchClient` (in-memory engine with the real clients' validation) and
`MockTranslationStore`. The Db mock (`MockDbConnection`) already existed.

`MockTranslationStore` looks keys up, falls back from a regional locale to its
language, and substitutes placeholders as `I18n.InProcessTranslationStore` does
(it delegates to it). One deliberate difference, on by default: a missing key
comes back as `[locale:key]` so a test can see it, where the interface returns
the key. `Testing.markMissingKeys(store, false)` turns the marker off. Every
requested key is recorded (`requestedKeys`).

`MockDbConnection` and its transactions keep no data (`query` returns no rows,
`execute` reports 0), but follow the `DbTransaction` contract: a finished
transaction answers `TX_FINISHED`, `rollback` is idempotent, and a statement
whose placeholders do not match its parameters is `PARAM_COUNT_MISMATCH`.

## Ws mocks

`Testing.Ws` (`import Testing.Ws as TWs`, `src/ws_mock.l`) mocks the
`lyric-ws` interfaces. It is a separate package from `Testing`, so `import
Testing` does not pull `lyric-ws` into code that does not use it, and it is not
a field of `TestContext`: adding one to that `@stable` record would break every
program that builds a `TestContext` by hand.

- `MockWsRegistry` is the `Ws.WsRegistry` a component that pushes frames is
  given. It starts with no connections (`addConnection`, or `connect` below).
  `send` and `close` to an unknown connection answer `SEND_FAILED` and
  `CLOSE_FAILED`, `close` refuses a code that may not be sent
  (`INVALID_CLOSE_CODE`), and `broadcast` delivers to every connection. Assert
  with `sentFrames`, `framesTo`, `textTo`, `broadcastFrames` and `closeRequests`.
- `MockWsHandler` is a `Ws.WsHandler` that records `onOpen`, `onMessage`,
  `onClose` and `onError` (`openedIds`, `receivedMessages`, `receivedText`,
  `closedIds`, `closeCodesSeen`, `errorsSeen`) and can be told to answer `Err`
  (`failOpens`, `failMessages`).
- The drivers play the client: `connect` (or `connectSimple`) registers a
  connection and calls `onOpen`, `receive` (or `receiveText`) calls `onMessage`,
  `disconnect` removes the connection and calls `onClose`, `transportError`
  calls `onError`. They take any `Ws.WsHandler`, so the handler under test
  can be passed in with the registry it pushes through. A handler that answers
  `Err` has the error passed to its own `onError` and the connection stays
  open, as `Ws.createEndpoint` does.

```lyric
import Testing.Ws as TWs

val registry = TWs.newMockWsRegistry()
val handler = ChatHandler(registry = registry)        // your Ws.WsHandler
val _ = TWs.connectSimple(registry, handler, "alice")
val _ = TWs.connectSimple(registry, handler, "bob")
val _ = TWs.receiveText(registry, handler, "alice", "hello")
// bob received the broadcast of alice's message
val seen = TWs.textTo(registry, "bob")
```

## Conformance suites hosted here

`Testing.Conformance.Db` (`runTransactions`, `runSql`) is in this package and not
in `lyric-conformance`, because `lyric-db` has no native build. Its tests run the
transaction suite against `MockDbConnection` and both suites against SQLite
(`sqlite::memory:`), on dotnet and the JVM. The dotnet run needs the NuGet
drivers (`lyric restore --manifest lyric-testing/lyric.toml`, declared in this
manifest's `[nuget]`) and the SQLite native asset on `LD_LIBRARY_PATH`;
`scripts/ci/testing-tests.sh` does both. See `lyric-conformance/README.md`.

## Quick start

```lyric
import Testing
import Mail
import Storage

val testCtx = Testing.newTestContext()

// All mocks are pre-wired in testCtx
match Mail.sendSimple(testCtx.mailSender, "noreply@example.com", "user@example.com", "Test", "Body") {
  case Ok(_) ->
    val count = Testing.sentCount(testCtx.mailSender)
    Testing.assertTrue(count == 1)
  case Err(_) ->
    Testing.assertFalse(true)
}
```

## Mock types

The `TestContext` includes pre-wired mock implementations:

```lyric
pub record TestContext {
  mailSender: Mail.MailSender
  storageBucket: Storage.StorageBucket
  messageQueue: Mq.MessageQueue
  sessionStore: Session.SessionStore
  flagStore: Flags.FlagStore
  testClock: Time.Clock
}
```

### Creating a test context

```lyric
val testCtx = Testing.newTestContext()

// Use the mocks in your test code
val result = myService.process(testCtx.flagStore)
```

All mocks start empty and isolated. No state leaks between tests.

## Assertion helpers

```lyric
Testing.assertOk(result: Result[T, E])          // Fails if result is Err
Testing.assertErr(result: Result[T, E])         // Fails if result is Ok
Testing.assertSome(value: Option[T])            // Fails if value is None
Testing.assertNone(value: Option[T])            // Fails if value is Some
Testing.assertEq(actual: T, expected: T)        // Fails if not equal
Testing.assertTrue(cond: Bool)                  // Fails if false
Testing.assertFalse(cond: Bool)                 // Fails if true
```

## Mail mock helpers

```lyric
Testing.lastSent(mailSender: in MockMailSender)
  -> Option[Mail.EmailMessage]

Testing.sentCount(mailSender: in MockMailSender)
  -> Int

Testing.clearSent(mailSender: in MockMailSender)
  -> Unit
```

Example:

```lyric
Mail.sendSimple(testCtx.mailSender, "from@test.com", "to@test.com", "Subject", "Body")?

val last = Testing.lastSent(testCtx.mailSender)
match last {
  case Some(msg) ->
    Testing.assertEq(msg.subject, "Subject")
  case None ->
    Testing.assertFalse(true)
}

Testing.clearSent(testCtx.mailSender)
Testing.assertEq(Testing.sentCount(testCtx.mailSender), 0)
```

## Flag mock helpers

Enable or disable feature flags at runtime:

```lyric
Testing.enable(flagStore: in MockFlagStore, key: in String)
  -> Unit

Testing.disable(flagStore: in MockFlagStore, key: in String)
  -> Unit
```

Note: these take the mock `in`: they change its fields, which an `in` parameter allows, and never replace the mock itself. (An `inout` parameter would refer to the caller's place, so the argument would have to be a `var` or `var` field, D183.)

Example:

```lyric
val testCtx = Testing.newTestContext()

Testing.disable(testCtx.flagStore, "newFeature")
Testing.assertFalse(Flags.isEnabled(testCtx.flagStore, "newFeature"))

Testing.enable(testCtx.flagStore, "newFeature")
Testing.assertTrue(Flags.isEnabled(testCtx.flagStore, "newFeature"))
```

## Clock mock helpers

Advance the test clock for time-dependent code:

```lyric
Testing.advance(clock: in TestClock, ms: in Long)
  -> Unit
  requires: ms >= 0i64
  requires: ms <= 9223372036854775807i64 - now(clock)
  ensures: now(clock) == old(now(clock)) + ms

Testing.now(clock: in TestClock)
  -> Long
```

`TestClock` is opaque: `currentEpochMs` can only move forward through
`advance`, which requires `ms >= 0` (time cannot move backwards) and rejects
an `ms` that would overflow `Long`. Earlier, `currentEpochMs` was a public
mutable field, so a test could set the clock to an arbitrary (including
negative) value directly, bypassing `advance`'s precondition entirely.

Example:

```lyric
val testCtx = Testing.newTestContext()
val before = Testing.now(testCtx.clock)

Testing.advance(testCtx.clock, 10000)

val after = Testing.now(testCtx.clock)
Testing.assertTrue(after > before, "clock moved forward")
```

## Storage mock helpers

`MockStorageBucket` implements `Storage.StorageBucket` directly (`put`,
`get`, `delete`, `list`, `presignedUrl`, `exists`), mirroring the real
`StorageBucket` interface's own preconditions on every method call —
including calls made directly on the interface (`bucket.list(...)`,
`bucket.presignedUrl(...)`), not only through the `Storage.list`/
`Storage.presignedUrl` convenience wrappers:

- every key (or, for `list`, a non-empty prefix) is validated with
  `Storage.isSafeKey`/`isSafePrefix`, same as every real backend;
- `list(prefix, continuationToken, maxKeys)` requires `1 <= maxKeys <= 1000`
  and pages by `maxKeys`, returning a continuation token on a truncated page;
- `presignedUrl(key, expiresInSeconds)` requires
  `1 <= expiresInSeconds <= 604800` (7 days).

A violation panics rather than silently succeeding — previously the mock
dropped both preconditions and paging entirely (see `docs/57` and #7242).

## Cache mock helpers

`MockCacheStore` implements `Cache.CacheStore`. `set(key, value, ttlSeconds)`
requires `ttlSeconds >= 0` (a negative TTL panics), matching the real
`CacheStore` interface's own precondition — TTL values are otherwise
accepted but not enforced; the mock never expires entries.

```lyric
Testing.cacheSize(store: in MockCacheStore)
  -> Int
```

## Message queue mock helpers

```lyric
Testing.queuedCount(queue: in MockMessageQueue)
  -> Int

Testing.peekMessage(queue: in MockMessageQueue)
  -> Option[Mq.Message]

Testing.clearQueue(queue: inout MockMessageQueue)
  -> Unit
```

## Decision log

See `docs/03-decision-log.md` D-progress-261.

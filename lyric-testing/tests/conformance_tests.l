//! tests/conformance_tests.l — runs the conformance suites of
//! `Lyric.Conformance` (lyric-conformance/) against the mocks that implement
//! the same contracts, so a mock cannot drift from what the interface says.
//! The in-tree backends run their suites in `lyric-conformance/tests/`.
//!
//! The negative tests run a suite against a deliberately broken
//! implementation, including one that panics: these need a panic to be
//! caught, so they run on `dotnet` and the JVM, where this package runs.
@test_module
package Testing.ConformanceTests

import Std.Core
import Std.Collections
import Testing
import Testing.Conformance
import Testing.Conformance.Cache as CacheConformance
import Testing.Conformance.Jobs as JobsConformance
import Testing.Conformance.Search as SearchConformance
import Testing.Conformance.I18n as I18nConformance
import Testing.Conformance.Db as DbConformance
import Cache
import Mq
import Jobs
import Search
import Db
import I18n
import Std.Testing

// ─── Cache ───────────────────────────────────────────────────────────────────
val cacheClock: Cache.ManualClock = Cache.manualClock(0i64)

func advanceCacheClock(seconds: in Int): Unit {
  cacheClock.millis = cacheClock.millis + seconds.toLong() * 1000i64
}

// ─── Jobs ────────────────────────────────────────────────────────────────────
func makeMockJobs(): Jobs.JobScheduler {
  val s: Jobs.JobScheduler = Testing.MockJobScheduler(specs = newList(), results = newMap(), counter = 0)
  return s
}

test "MockJobScheduler conforms to JobScheduler" {
  requireConformance(JobsConformance.run({ -> makeMockJobs() }))
}

// ─── Search ──────────────────────────────────────────────────────────────────
func makeMockSearch(): Search.SearchClient {
  val s: Search.SearchClient = Testing.newMockSearchClient()
  return s
}

test "MockSearchClient conforms to SearchClient" {
  requireConformance(await SearchConformance.run({ -> makeMockSearch() }))
}

// ─── Db ──────────────────────────────────────────────────────────────────────
// The mock keeps no data, so it runs the transaction contract only; SQLite
// (`:memory:`, a fresh database per connection) runs both halves.
func makeMockDb(): Db.DbConnection {
  val c: Db.DbConnection = Testing.MockDbConnection(queryCount = 0, executeCount = 0, txCount = 0, closed = false)
  return c
}

func openSqlite(): Db.DbConnection {
  return unwrapResult(Db.connectSqlite("sqlite::memory:", 5000))
}

test "MockDbConnection conforms to the DbTransaction contract" {
  requireConformance(DbConformance.runTransactions({ -> makeMockDb() }))
}

test "SQLite conforms to the DbTransaction contract" {
  requireConformance(DbConformance.runTransactions({ -> openSqlite() }))
}

test "SQLite conforms to DbConnection" {
  requireConformance(DbConformance.runSql({ -> openSqlite() }))
}

// ─── I18n ────────────────────────────────────────────────────────────────────
// The mock marks a missing key as `[locale:key]` by default so a test can see
// it; the interface returns the key itself, which is what the suite asks of
// it, so the mock is run with the marker off.
func makeMockI18n(entries: in slice[I18nConformance.Entry]): I18n.TranslationStore {
  val store = Testing.newMockTranslationStore()
  Testing.markMissingKeys(store, false)
  for e in entries {
    Testing.addTranslation(store, I18n.makeLocale(e.locale), e.key, e.text)
  }
  val s: I18n.TranslationStore = store
  return s
}

test "MockTranslationStore conforms to TranslationStore" {
  requireConformance(I18nConformance.run({ entries -> makeMockI18n(entries) }))
}

test "MockTranslationStore marks a missing key unless told not to" {
  val store = Testing.newMockTranslationStore()
  val en = I18n.makeLocale("en")
  val marked: I18n.TranslationStore = store
  assertEqual(marked.translate("nope", en), "[en:nope]", "the default marker")
  Testing.markMissingKeys(store, false)
  assertEqual(marked.translate("nope", en), "nope", "the key itself when the marker is off")
  assertEqualInt(Testing.requestedKeys(store).length, 2, "both lookups were recorded")
}

// ─── The suites can fail ─────────────────────────────────────────────────────
ref record ForgetfulCache {
  var calls: Int
}

impl Cache.CacheStore for ForgetfulCache {
  func get(key: in String): Option[String] {
    return None
  }
  func set(key: in String, value: in String, ttlSeconds: in Int): Unit {
    self.calls = self.calls + 1
  }
  func delete(key: in String): Unit {
    self.calls = self.calls + 1
  }
  func clear(): Unit {
    self.calls = self.calls + 1
  }
}

ref record PanickingCache {
  var calls: Int
}

impl Cache.CacheStore for PanickingCache {
  func get(key: in String): Option[String] {
    panic("backend exploded")
    return None
  }
  func set(key: in String, value: in String, ttlSeconds: in Int): Unit {
    self.calls = self.calls + 1
  }
  func delete(key: in String): Unit {
    self.calls = self.calls + 1
  }
  func clear(): Unit {
    self.calls = self.calls + 1
  }
}

func makeForgetful(): Cache.CacheStore {
  val s: Cache.CacheStore = ForgetfulCache(calls = 0)
  return s
}

func makePanicking(): Cache.CacheStore {
  val s: Cache.CacheStore = PanickingCache(calls = 0)
  return s
}

test "the cache suite reports a store that forgets what it was given" {
  val checks = CacheConformance.run({ -> makeForgetful() }, { s -> advanceCacheClock(s) })
  Std.Testing.assertTrue(failures(checks).length > 0, "a forgetful store must fail the suite")
  Std.Testing.assertPanics("requireConformance fails the calling test", { -> requireConformance(checks) })
}

test "a panic inside a backend fails its case, not the whole run" {
  val checks = CacheConformance.run({ -> makePanicking() }, { s -> advanceCacheClock(s) })
  Std.Testing.assertTrue(failures(checks).length > 0, "a panicking store must fail the suite")
  Std.Testing.assertTrue(caseCount(checks) > 5, "the cases after the panic still ran")
}

test "an empty suite is not a pass" {
  val checks = newChecks("Empty")
  Std.Testing.assertPanics("no cases run", { -> requireConformance(checks) })
}

// ─── Mocks that carry behaviour ──────────────────────────────────────────────
test "MockJobScheduler lets a test drive a job to Succeeded and Failed" {
  val m = Testing.MockJobScheduler(specs = newList(), results = newMap(), counter = 0)
  val a = unwrapResult(Jobs.enqueue(m, "a", "{}"))
  val b = unwrapResult(Jobs.enqueue(m, "b", "{}"))
  Testing.completeJob(m, a, "done")
  Testing.failJob(m, b, "boom")
  Std.Testing.assertEqualInt(Testing.submittedCount(m), 2, "two submissions recorded")
  match Jobs.status(m, a) {
    case Ok(Jobs.JobStatus.Succeeded) -> ()
    case _ -> Std.Testing.assertTrue(false, "a should have succeeded")
  }
  match Jobs.status(m, b) {
    case Ok(Jobs.JobStatus.Failed) -> ()
    case _ -> Std.Testing.assertTrue(false, "b should have failed")
  }
}

test "MockQueueConsumer delivers its script and records settlements" {
  val c = Testing.newMockQueueConsumer()
  Testing.deliver(c, Mq.Message(id = "m1", body = "x", headers = [], deliveryCount = 0))
  val consumer: Mq.QueueConsumer = c
  val r = consumer.consume(0, { m -> remember(m) })
  Std.Testing.assertTrue(isOk(r), "the scripted message is delivered")
  val _ = consumer.ack("m1")
  val _ = consumer.nack("m2", true)
  Std.Testing.assertEqualInt(Testing.ackedIds(c).length, 1, "one ack recorded")
  Std.Testing.assertEqualInt(Testing.nackedIds(c).length, 1, "one nack recorded")
  match consumer.consume(0, { m -> remember(m) }) {
    case Err(e) -> Std.Testing.assertEqual(e, "timeout", "an exhausted script times out")
    case Ok(_) -> Std.Testing.assertTrue(false, "nothing left to deliver")
  }
}

func remember(m: in Mq.Message): Result[Unit, String] {
  return Ok(())
}

// A translation store that returns the same text for every key and has no
// locales, and a connection whose transactions never finish: the suites must
// reject both.
ref record StubbornTranslations {
  var calls: Int
}

impl I18n.TranslationStore for StubbornTranslations {
  func translate(key: in String, locale: in I18n.Locale): String
    requires: key.length > 0
  {
    return "same"
  }
  func translateWith(key: in String, locale: in I18n.Locale, vars: in Map[String, String]): String
    requires: key.length > 0
  {
    return "same"
  }
  func availableLocales(): slice[I18n.Locale] {
    return []
  }
  func hasKey(key: in String, locale: in I18n.Locale): Bool
    requires: key.length > 0
  {
    return true
  }
}

test "the i18n suite reports a store that ignores what it was given" {
  val checks = I18nConformance.run({ entries -> val s: I18n.TranslationStore = StubbornTranslations(calls = 0); s })
  Std.Testing.assertTrue(failures(checks).length > 5, "a store that always answers the same text fails many cases")
}

ref record EndlessTransaction {
  var calls: Int
}

impl Db.DbTransaction for EndlessTransaction {
  func query(sql: in Db.SqlText, params: in slice[String]): Result[slice[Db.DbRow], Db.DbError] {
    return Ok([])
  }
  func execute(sql: in Db.SqlText, params: in slice[String]): Result[Int, Db.DbError] {
    return Ok(0)
  }
  func isActive(): Bool {
    return true
  }
  func commit(): Result[Unit, Db.DbError] {
    return Ok(())
  }
  func rollback(): Result[Unit, Db.DbError] {
    return Ok(())
  }
}

ref record EndlessConnection {
  var calls: Int
}

impl Db.DbConnection for EndlessConnection {
  func query(sql: in Db.SqlText, params: in slice[String]): Result[slice[Db.DbRow], Db.DbError] {
    return Ok([])
  }
  func execute(sql: in Db.SqlText, params: in slice[String]): Result[Int, Db.DbError] {
    return Ok(0)
  }
  func transaction(): Result[Db.DbTransaction, Db.DbError] {
    val tx: Db.DbTransaction = EndlessTransaction(calls = 0)
    return Ok(tx)
  }
  func close(): Unit {
    self.calls = self.calls + 1
  }
}

test "the Db suites report a connection whose transactions never finish and that keeps no data" {
  val transactions = DbConformance.runTransactions({ -> val c: Db.DbConnection = EndlessConnection(calls = 0); c })
  Std.Testing.assertTrue(
    failures(transactions).length > 3,
    "a transaction that never finishes fails the state-machine cases"
  )
  val sql = DbConformance.runSql({ -> val c: Db.DbConnection = EndlessConnection(calls = 0); c })
  Std.Testing.assertTrue(failures(sql).length > 3, "a connection that stores nothing fails the SQL cases")
}

//! Testing.Conformance.Db — conformance suites for `Db.DbConnection` and
//! `Db.DbTransaction`.
//!
//! Two suites, because the contract has two halves:
//!
//! - `runTransactions(factory)` pins the transaction state machine and the
//!   parameter-count rule.  It needs no SQL engine's behaviour: a finished
//!   transaction answers `query`, `execute` and `commit` with `TX_FINISHED`,
//!   `rollback` is idempotent, and a statement whose placeholders do not match
//!   its parameters is `PARAM_COUNT_MISMATCH` before any driver is reached.
//!   The statements are portable DDL, DML and one SELECT that a driver runs and
//!   a test double may ignore, so `MockDbConnection` and every real backend run
//!   it.
//! - `runSql(factory)` pins what only a database can answer: DDL, parameterised
//!   writes with affected-row counts, typed reads, NULL, and that a committed
//!   transaction is visible while a rolled-back one is not.  `MockDbConnection`
//!   keeps no data and does not run it.
//!
//! `factory` returns a connection to a fresh, empty database every call (an
//! SQLite `:memory:` database, a throwaway PostgreSQL schema).  A statement
//! rejected by the engine is an `Err`; the suite pins that it is one, not its
//! code, because each backend names its own.
//!
//! This package is in `lyric-testing` and not `lyric-conformance` because
//! `lyric-db` builds for `dotnet` and the JVM only (D603, D604): a dependency
//! on it would stop `lyric-conformance` building for native.
@runtime_checked
@io
package Testing.Conformance.Db

import Std.Core
import Std.Collections
import Testing.Conformance
import Db as DbLib

/// Run the transaction and parameter-count contract against connections from
/// `factory`.
@stable(since = "0.1")
pub func runTransactions(factory: () -> DbLib.DbConnection): Checks {
  val c = newChecks("DbTransaction")
  runCase(c, "a new transaction is active", { -> startsActive(c, factory()) })
  runCase(c, "an active transaction accepts a query and a statement", { -> activeAccepts(c, factory()) })
  runCase(c, "commit finishes the transaction", { -> commitFinishes(c, factory()) })
  runCase(c, "rollback finishes the transaction", { -> rollbackFinishes(c, factory()) })
  runCase(c, "a committed transaction answers TX_FINISHED", { -> finishedAfterCommit(c, factory()) })
  runCase(c, "a rolled-back transaction answers TX_FINISHED", { -> finishedAfterRollback(c, factory()) })
  runCase(c, "rollback of a finished transaction is Ok", { -> rollbackIdempotent(c, factory()) })
  runCase(c, "the connection runs transactions one after another", { -> sequential(c, factory()) })
  runCase(c, "a statement with the wrong number of parameters is PARAM_COUNT_MISMATCH", { -> paramCount(c, factory()) })
  runCase(c, "close can be called after a transaction", { -> closeAfter(c, factory()) })
  return c
}

/// Run the SQL contract against connections from `factory`.  Needs a real
/// database; see the module header.
@stable(since = "0.1")
pub func runSql(factory: () -> DbLib.DbConnection): Checks {
  val c = newChecks("DbConnection")
  runCase(c, "DDL and a parameterised insert report one affected row", { -> insertCount(c, factory()) })
  runCase(c, "a query returns the inserted rows with typed columns", { -> typedRead(c, factory()) })
  runCase(c, "NULL reads back as DbNull", { -> nullRead(c, factory()) })
  runCase(c, "a query with no match returns no rows", { -> noRows(c, factory()) })
  runCase(c, "update and delete report the rows they touched", { -> updateDelete(c, factory()) })
  runCase(c, "parameters are values and never SQL", { -> parametersAreValues(c, factory()) })
  runCase(c, "a statement the engine rejects is an Err", { -> rejectedSql(c, factory()) })
  runCase(c, "a committed transaction is visible", { -> commitVisible(c, factory()) })
  runCase(c, "a rolled-back transaction leaves nothing behind", { -> rollbackInvisible(c, factory()) })
  runCase(c, "a transaction reads its own writes", { -> readsOwnWrites(c, factory()) })
  runCase(c, "queryOne returns the first row or None", { -> queryOneFirst(c, factory()) })
  return c
}

// A statement every engine runs and a test double may ignore.
func probe(): DbLib.SqlText {
  return DbLib.sql("SELECT 1")
}

func codeOf(r: in Result[slice[DbLib.DbRow], DbLib.DbError]): String {
  match r {
    case Err(e) -> return e.code
    case Ok(_) -> return "(Ok)"
  }
}

func execCodeOf(r: in Result[Int, DbLib.DbError]): String {
  match r {
    case Err(e) -> return e.code
    case Ok(_) -> return "(Ok)"
  }
}

func commitCodeOf(r: in Result[Unit, DbLib.DbError]): String {
  match r {
    case Err(e) -> return e.code
    case Ok(_) -> return "(Ok)"
  }
}

// A transaction from `conn`; None (after recording a failure) when it cannot
// be begun.
func begin(c: in Checks, conn: in DbLib.DbConnection): Option[DbLib.DbTransaction] {
  match conn.transaction() {
    case Ok(tx) -> return Some(value = tx)
    case Err(e) -> {
      failCase(c, "transaction failed: " + e.code + " " + e.message)
      return None
    }
  }
}

func startsActive(c: in Checks, conn: in DbLib.DbConnection): Unit {
  match begin(c, conn) {
    case Some(tx) -> expectTrue(c, tx.isActive(), "a new transaction is active")
    case None -> ()
  }
  conn.close()
}

func activeAccepts(c: in Checks, conn: in DbLib.DbConnection): Unit {
  // `execute` is for DML, which some drivers refuse a SELECT for, so the
  // statement is an INSERT into a table the connection made.
  match conn.execute(DbLib.sql("CREATE TABLE probe (x INTEGER)"), []) {
    case Ok(_) -> ()
    case Err(e) -> failCase(c, "create table failed: " + e.code + " " + e.message)
  }
  match begin(c, conn) {
    case Some(tx) -> {
      match tx.execute(DbLib.sql("INSERT INTO probe (x) VALUES (@p0)"), ["1"]) {
        case Ok(_) -> expectTrue(c, true, "execute in a transaction")
        case Err(e) -> failCase(c, "execute in a transaction failed: " + e.code + " " + e.message)
      }
      match tx.query(DbLib.sql("SELECT x FROM probe"), []) {
        case Ok(_) -> expectTrue(c, true, "query in a transaction")
        case Err(e) -> failCase(c, "query in a transaction failed: " + e.code + " " + e.message)
      }
      expectTrue(c, tx.isActive(), "queries and statements do not finish the transaction")
      val _ = tx.rollback()
    }
    case None -> ()
  }
  conn.close()
}

func commitFinishes(c: in Checks, conn: in DbLib.DbConnection): Unit {
  match begin(c, conn) {
    case Some(tx) -> {
      match tx.commit() {
        case Ok(_) -> expectTrue(c, true, "commit")
        case Err(e) -> failCase(c, "commit failed: " + e.code + " " + e.message)
      }
      expectTrue(c, not tx.isActive(), "a committed transaction is not active")
    }
    case None -> ()
  }
  conn.close()
}

func rollbackFinishes(c: in Checks, conn: in DbLib.DbConnection): Unit {
  match begin(c, conn) {
    case Some(tx) -> {
      match tx.rollback() {
        case Ok(_) -> expectTrue(c, true, "rollback")
        case Err(e) -> failCase(c, "rollback failed: " + e.code + " " + e.message)
      }
      expectTrue(c, not tx.isActive(), "a rolled-back transaction is not active")
    }
    case None -> ()
  }
  conn.close()
}

func expectFinished(c: in Checks, tx: in DbLib.DbTransaction, how: in String): Unit {
  expectEqual(c, codeOf(tx.query(probe(), [])), "TX_FINISHED", "query after " + how)
  expectEqual(c, execCodeOf(tx.execute(DbLib.sql("DELETE FROM probe"), [])), "TX_FINISHED", "execute after " + how)
  expectEqual(c, commitCodeOf(tx.commit()), "TX_FINISHED", "commit after " + how)
}

func finishedAfterCommit(c: in Checks, conn: in DbLib.DbConnection): Unit {
  match begin(c, conn) {
    case Some(tx) -> {
      val _ = tx.commit()
      expectFinished(c, tx, "commit")
    }
    case None -> ()
  }
  conn.close()
}

func finishedAfterRollback(c: in Checks, conn: in DbLib.DbConnection): Unit {
  match begin(c, conn) {
    case Some(tx) -> {
      val _ = tx.rollback()
      expectFinished(c, tx, "rollback")
    }
    case None -> ()
  }
  conn.close()
}

func rollbackIdempotent(c: in Checks, conn: in DbLib.DbConnection): Unit {
  match begin(c, conn) {
    case Some(tx) -> {
      val _ = tx.commit()
      expectEqual(c, commitCodeOf(tx.rollback()), "(Ok)", "rollback after commit")
    }
    case None -> ()
  }
  match begin(c, conn) {
    case Some(tx) -> {
      val _ = tx.rollback()
      expectEqual(c, commitCodeOf(tx.rollback()), "(Ok)", "rollback after rollback")
    }
    case None -> ()
  }
  conn.close()
}

func sequential(c: in Checks, conn: in DbLib.DbConnection): Unit {
  var i = 0
  while i < 3 {
    match begin(c, conn) {
      case Some(tx) -> {
        expectTrue(c, tx.isActive(), "transaction " + i.toString() + " is active")
        if i == 1 {
          val _ = tx.rollback()
        } else {
          val _ = tx.commit()
        }
      }
      case None -> ()
    }
    i = i + 1
  }
  conn.close()
}

func paramCount(c: in Checks, conn: in DbLib.DbConnection): Unit {
  val needsOne = DbLib.sql("SELECT @p0")
  expectEqual(c, codeOf(conn.query(needsOne, [])), "PARAM_COUNT_MISMATCH", "query with a missing parameter")
  expectEqual(c, codeOf(conn.query(probe(), ["extra"])), "PARAM_COUNT_MISMATCH", "query with an extra parameter")
  expectEqual(c, execCodeOf(conn.execute(needsOne, [])), "PARAM_COUNT_MISMATCH", "execute with a missing parameter")
  match begin(c, conn) {
    case Some(tx) -> {
      expectEqual(c, codeOf(tx.query(needsOne, [])), "PARAM_COUNT_MISMATCH", "transaction query with a missing parameter")
      expectEqual(
        c,
        execCodeOf(tx.execute(probe(), ["extra"])),
        "PARAM_COUNT_MISMATCH",
        "transaction execute with an extra parameter"
      )
      val _ = tx.rollback()
    }
    case None -> ()
  }
  conn.close()
}

func closeAfter(c: in Checks, conn: in DbLib.DbConnection): Unit {
  match begin(c, conn) {
    case Some(tx) -> {
      val _ = tx.commit()
    }
    case None -> ()
  }
  conn.close()
  expectTrue(c, true, "close returned")
}

// ─── SQL contract ────────────────────────────────────────────────────────────
func exec(c: in Checks, conn: in DbLib.DbConnection, text: in String, params: in slice[String]): Int {
  match conn.execute(DbLib.sql(text), params) {
    case Ok(n) -> return n
    case Err(e) -> {
      failCase(c, "execute \"" + text + "\" failed: " + e.code + " " + e.message)
      return -1
    }
  }
}

func rows(c: in Checks, conn: in DbLib.DbConnection, text: in String, params: in slice[String]): slice[DbLib.DbRow] {
  match conn.query(DbLib.sql(text), params) {
    case Ok(r) -> return r
    case Err(e) -> {
      failCase(c, "query \"" + text + "\" failed: " + e.code + " " + e.message)
      return []
    }
  }
}

func makeItems(c: in Checks, conn: in DbLib.DbConnection): Unit {
  val _ = exec(c, conn, "CREATE TABLE items (id INTEGER, name TEXT, qty INTEGER)", [])
}

func addItem(c: in Checks, conn: in DbLib.DbConnection, id: in Int, name: in String, qty: in Int): Unit {
  val n = exec(
    c,
    conn,
    "INSERT INTO items (id, name, qty) VALUES (@p0, @p1, @p2)",
    [id.toString(), name, qty.toString()]
  )
  expectEqualInt(c, n, 1, "insert " + name + " affects one row")
}

func countItems(c: in Checks, conn: in DbLib.DbConnection): Int {
  val r = rows(c, conn, "SELECT COUNT(*) AS n FROM items", [])
  if r.length != 1 {
    failCase(c, "COUNT(*) returned " + r.length.toString() + " rows")
    return -1
  }
  return DbLib.getInt(r[0], "n")
}

func insertCount(c: in Checks, conn: in DbLib.DbConnection): Unit {
  makeItems(c, conn)
  addItem(c, conn, 1, "bolt", 10)
  conn.close()
}

func typedRead(c: in Checks, conn: in DbLib.DbConnection): Unit {
  makeItems(c, conn)
  addItem(c, conn, 1, "bolt", 10)
  addItem(c, conn, 2, "nut", 20)
  val r = rows(c, conn, "SELECT id, name, qty FROM items WHERE id = @p0", ["2"])
  expectEqualInt(c, r.length, 1, "one row for id 2")
  if r.length == 1 {
    expectEqualInt(c, DbLib.getInt(r[0], "id"), 2, "the id column")
    expectEqual(c, DbLib.dbGetString(r[0], "name"), "nut", "the name column")
    expectEqualLong(c, DbLib.getLong(r[0], "qty"), 20i64, "the qty column")
  }
  expectEqualInt(c, countItems(c, conn), 2, "COUNT(*) sees both rows")
  conn.close()
}

func nullRead(c: in Checks, conn: in DbLib.DbConnection): Unit {
  makeItems(c, conn)
  val n = exec(c, conn, "INSERT INTO items (id, name, qty) VALUES (@p0, NULL, NULL)", ["7"])
  expectEqualInt(c, n, 1, "insert with NULL columns")
  val r = rows(c, conn, "SELECT id, name, qty FROM items", [])
  expectEqualInt(c, r.length, 1, "one row")
  if r.length == 1 {
    match DbLib.col(r[0], "name") {
      case DbLib.DbValue.DbNull -> expectTrue(c, true, "name is DbNull")
      case _ -> failCase(c, "a NULL text column must read as DbNull")
    }
    match DbLib.dbGetStringOpt(r[0], "name") {
      case None -> expectTrue(c, true, "dbGetStringOpt is None for NULL")
      case Some(_) -> failCase(c, "dbGetStringOpt must be None for NULL")
    }
    match DbLib.getIntOpt(r[0], "qty") {
      case None -> expectTrue(c, true, "getIntOpt is None for NULL")
      case Some(_) -> failCase(c, "getIntOpt must be None for NULL")
    }
  }
  conn.close()
}

func noRows(c: in Checks, conn: in DbLib.DbConnection): Unit {
  makeItems(c, conn)
  addItem(c, conn, 1, "bolt", 10)
  val r = rows(c, conn, "SELECT id FROM items WHERE id = @p0", ["99"])
  expectEqualInt(c, r.length, 0, "no row matches id 99")
  conn.close()
}

func updateDelete(c: in Checks, conn: in DbLib.DbConnection): Unit {
  makeItems(c, conn)
  addItem(c, conn, 1, "bolt", 10)
  addItem(c, conn, 2, "nut", 10)
  addItem(c, conn, 3, "washer", 5)
  expectEqualInt(
    c,
    exec(c, conn, "UPDATE items SET qty = @p0 WHERE qty = @p1", ["11", "10"]),
    2,
    "update touches two rows"
  )
  expectEqualInt(
    c,
    exec(c, conn, "UPDATE items SET qty = @p0 WHERE id = @p1", ["1", "99"]),
    0,
    "update of nothing touches none"
  )
  expectEqualInt(c, exec(c, conn, "DELETE FROM items WHERE qty = @p0", ["11"]), 2, "delete removes two rows")
  expectEqualInt(c, countItems(c, conn), 1, "one row is left")
  conn.close()
}

func parametersAreValues(c: in Checks, conn: in DbLib.DbConnection): Unit {
  makeItems(c, conn)
  val hostile = "x'); DROP TABLE items; --"
  addItem(c, conn, 1, hostile, 1)
  val r = rows(c, conn, "SELECT name FROM items WHERE name = @p0", [hostile])
  expectEqualInt(c, r.length, 1, "the hostile text is stored and found as a value")
  if r.length == 1 {
    expectEqual(c, DbLib.dbGetString(r[0], "name"), hostile, "the text round-trips unchanged")
  }
  expectEqualInt(c, countItems(c, conn), 1, "the table still exists")
  conn.close()
}

func rejectedSql(c: in Checks, conn: in DbLib.DbConnection): Unit {
  match conn.query(DbLib.sql("SELECT * FROM no_such_table"), []) {
    case Err(e) -> expectTrue(
      c,
      e.code.length > 0 and e.message.length > 0,
      "a rejected query carries a code and a message"
    )
    case Ok(_) -> failCase(c, "a query on a missing table must be an Err")
  }
  match conn.execute(DbLib.sql("INSERT INTO no_such_table (x) VALUES (@p0)"), ["1"]) {
    case Err(e) -> expectTrue(c, e.code.length > 0, "a rejected statement carries a code")
    case Ok(_) -> failCase(c, "a statement on a missing table must be an Err")
  }
  match conn.query(probe(), []) {
    case Ok(_) -> expectTrue(c, true, "the connection is usable after a rejected statement")
    case Err(e) -> failCase(c, "the connection broke after a rejected statement: " + e.code)
  }
  conn.close()
}

func commitVisible(c: in Checks, conn: in DbLib.DbConnection): Unit {
  makeItems(c, conn)
  match begin(c, conn) {
    case Some(tx) -> {
      match tx.execute(DbLib.sql("INSERT INTO items (id, name, qty) VALUES (@p0, @p1, @p2)"), ["1", "bolt", "1"]) {
        case Ok(n) -> expectEqualInt(c, n, 1, "insert in a transaction")
        case Err(e) -> failCase(c, "insert in a transaction failed: " + e.code + " " + e.message)
      }
      match tx.commit() {
        case Ok(_) -> expectTrue(c, true, "commit")
        case Err(e) -> failCase(c, "commit failed: " + e.code + " " + e.message)
      }
    }
    case None -> ()
  }
  expectEqualInt(c, countItems(c, conn), 1, "the committed row is visible")
  conn.close()
}

func rollbackInvisible(c: in Checks, conn: in DbLib.DbConnection): Unit {
  makeItems(c, conn)
  addItem(c, conn, 1, "bolt", 1)
  match begin(c, conn) {
    case Some(tx) -> {
      val _ = tx.execute(DbLib.sql("INSERT INTO items (id, name, qty) VALUES (@p0, @p1, @p2)"), ["2", "nut", "2"])
      val _ = tx.execute(DbLib.sql("DELETE FROM items WHERE id = @p0"), ["1"])
      match tx.rollback() {
        case Ok(_) -> expectTrue(c, true, "rollback")
        case Err(e) -> failCase(c, "rollback failed: " + e.code + " " + e.message)
      }
    }
    case None -> ()
  }
  expectEqualInt(c, countItems(c, conn), 1, "only the row from before the transaction remains")
  val r = rows(c, conn, "SELECT name FROM items", [])
  if r.length == 1 {
    expectEqual(c, DbLib.dbGetString(r[0], "name"), "bolt", "the deleted row came back")
  }
  conn.close()
}

func readsOwnWrites(c: in Checks, conn: in DbLib.DbConnection): Unit {
  makeItems(c, conn)
  match begin(c, conn) {
    case Some(tx) -> {
      val _ = tx.execute(DbLib.sql("INSERT INTO items (id, name, qty) VALUES (@p0, @p1, @p2)"), ["1", "bolt", "1"])
      match tx.query(DbLib.sql("SELECT name FROM items WHERE id = @p0"), ["1"]) {
        case Ok(r) -> expectEqualInt(c, r.length, 1, "the transaction sees its own insert")
        case Err(e) -> failCase(c, "query in a transaction failed: " + e.code + " " + e.message)
      }
      val _ = tx.rollback()
    }
    case None -> ()
  }
  conn.close()
}

func queryOneFirst(c: in Checks, conn: in DbLib.DbConnection): Unit {
  makeItems(c, conn)
  addItem(c, conn, 1, "bolt", 1)
  match DbLib.queryOne(conn, DbLib.sql("SELECT name FROM items WHERE id = @p0"), ["1"]) {
    case Ok(Some(row)) -> expectEqual(c, DbLib.dbGetString(row, "name"), "bolt", "queryOne returns the row")
    case Ok(None) -> failCase(c, "queryOne found no row")
    case Err(e) -> failCase(c, "queryOne failed: " + e.code + " " + e.message)
  }
  match DbLib.queryOne(conn, DbLib.sql("SELECT name FROM items WHERE id = @p0"), ["2"]) {
    case Ok(None) -> expectTrue(c, true, "queryOne is None when nothing matches")
    case Ok(Some(_)) -> failCase(c, "queryOne found a row that is not there")
    case Err(e) -> failCase(c, "queryOne failed: " + e.code + " " + e.message)
  }
  conn.close()
}

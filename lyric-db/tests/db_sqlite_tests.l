//! tests/db_sqlite_tests.l — end-to-end tests for the real ADO.NET-backed
//! `Db.Kernel.Net` rewrite (#5407), exercised against SQLite (`:memory:`),
//! which needs no external service and is fully verifiable in CI/sandboxes.
//!
//! Covers: connect, DDL, parameterised insert, typed value extraction
//! (Long / Double / String / Bool / NULL), affected-row counts,
//! transaction commit visibility / rollback invisibility, and SQL-error
//! mapping to a structured `DbError` rather than an unhandled panic.
@test_module
package Db.SqliteTests

import Std.Core
import Std.Testing
import Std.String as Str
import Db

test "connectSqlite: opens an in-memory database" {
  match Db.connectSqlite("sqlite::memory:", 5000) {
    case Err(e) -> assertTrue(false, "connect failed: " + e.message)
    case Ok(conn) -> conn.close()
  }
}

test "SQLite: create table, parameterised insert, and typed value extraction" {
  match Db.connectSqlite("sqlite::memory:", 5000) {
    case Err(e) -> assertTrue(false, "connect failed: " + e.message)
    case Ok(conn) -> {
      match conn.execute(Db.sql("CREATE TABLE items (id INTEGER, name TEXT, price REAL, active BOOLEAN, note TEXT)"), []) {
        case Err(e) -> assertTrue(false, "create table failed: " + e.message)
        case Ok(_) -> ()
      }

      match conn.execute(Db.sql("INSERT INTO items (id, name, price, active, note) VALUES (@p0, @p1, @p2, @p3, NULL)"), ["1", "widget", "9.99", "1"]) {
        case Err(e) -> assertTrue(false, "insert failed: " + e.message)
        case Ok(affected) -> assertEqualInt(affected, 1, "one row inserted")
      }

      match conn.query(Db.sql("SELECT id, name, price, active, note FROM items WHERE id = @p0"), ["1"]) {
        case Err(e) -> assertTrue(false, "query failed: " + e.message)
        case Ok(rows) -> {
          assertEqualInt(rows.length, 1, "one row returned")
          if rows.length == 1 {
            val row = rows[0]
            assertEqualLong(Db.getLong(row, "id"), 1i64, "id column (Long)")
            assertEqualInt(Db.getInt(row, "id"), 1, "id column (Int)")
            assertEqual(Db.dbGetString(row, "name"), "widget", "name column (String)")
            match Db.col(row, "price") {
              case DbValue.DbDouble(v) -> assertTrue(v > 9.98 and v < 10.0, "price column (Double)")
              case _ -> assertTrue(false, "expected DbDouble for price")
            }
            assertTrue(Db.getBool(row, "active"), "active column (Bool)")
            match Db.col(row, "note") {
              case DbValue.DbNull -> ()
              case _ -> assertTrue(false, "expected DbNull for note")
            }
          }
        }
      }
      conn.close()
    }
  }
}

test "SQLite: text holding control characters reads back unchanged (#10374)" {
  match Db.connectSqlite("sqlite::memory:", 5000) {
    case Err(e) -> assertTrue(false, "connect failed: " + e.message)
    case Ok(conn) -> {
      var code = 1
      while code < 32 {
        val sql = "SELECT 'a' || char(" + toString(code) + ") || 'b' AS v"
        match conn.query(Db.sql(sql), []) {
          case Err(e) -> assertTrue(false, "query failed for code " + toString(code) + ": " + e.message)
          case Ok(rows) -> {
            val got = Db.dbGetString(rows[0], "v")
            assertEqualInt(got.length, 3, "length for code " + toString(code))
            if got.length == 3 {
              assertEqualInt(Str.codeUnitAt(got, 1), code, "character " + toString(code))
            }
          }
        }
        code = code + 1
      }
      conn.close()
    }
  }
}

test "SQLite: getInt never wraps an INTEGER value that overflows Int32 (#5597, #7241)" {
  // Microsoft.Data.Sqlite picks the reader's CLR type per stored value, not
  // per declared column type: an INTEGER value that overflows Int32 range
  // reports as `System.Int64` (this library's `DbValue.DbLong`), not
  // `System.Int32` (`DbValue.DbInt`). Before #5597, `Db.getInt` only
  // matched `DbInt`, so it silently returned 0 for any INTEGER column
  // holding a value that big.
  match Db.connectSqlite("sqlite::memory:", 5000) {
    case Err(e) -> assertTrue(false, "connect failed: " + e.message)
    case Ok(conn) -> {
      val _ = conn.execute(Db.sql("CREATE TABLE big_ints (n INTEGER)"), [])
      // 5,000,000,000 overflows Int32.MaxValue (~2.1 billion).
      val _ = conn.execute(Db.sql("INSERT INTO big_ints (n) VALUES (5000000000)"), [])
      match conn.query(Db.sql("SELECT n FROM big_ints"), []) {
        case Err(e) -> assertTrue(false, "query failed: " + e.message)
        case Ok(rows) -> {
          assertEqualInt(rows.length, 1, "one row returned")
          if rows.length == 1 {
            val row = rows[0]
            match Db.col(row, "n") {
              case DbValue.DbLong(v) -> assertEqualLong(v, 5000000000i64, "n column surfaces as DbLong")
              case _ -> assertTrue(false, "expected DbLong for an INTEGER value beyond Int32 range")
            }
            // Narrowing would wrap 5,000,000,000 to 705,032,704, a plausible
            // but wrong value; an out-of-range value is 0 / None instead,
            // and `getLong` reads it in full.
            assertEqualInt(Db.getInt(row, "n"), 0, "getInt does not wrap an out-of-range DbLong")
            match Db.getIntOpt(row, "n") {
              case Some(_) -> assertTrue(false, "getIntOpt reports an out-of-range value as None")
              case None -> ()
            }
            assertEqualLong(Db.getLong(row, "n"), 5000000000i64, "getLong reads the full value")
          }
        }
      }
      conn.close()
    }
  }
}

test "SQLite: execute reports affected-row count on UPDATE" {
  match Db.connectSqlite("sqlite::memory:", 5000) {
    case Err(e) -> assertTrue(false, "connect failed: " + e.message)
    case Ok(conn) -> {
      val _ = conn.execute(Db.sql("CREATE TABLE counters (id INTEGER, n INTEGER)"), [])
      val _ = conn.execute(Db.sql("INSERT INTO counters (id, n) VALUES (1, 0)"), [])
      val _ = conn.execute(Db.sql("INSERT INTO counters (id, n) VALUES (2, 0)"), [])
      match conn.execute(Db.sql("UPDATE counters SET n = @p0"), ["5"]) {
        case Err(e) -> assertTrue(false, "update failed: " + e.message)
        case Ok(affected) -> assertEqualInt(affected, 2, "two rows updated")
      }
      conn.close()
    }
  }
}

test "SQLite: transaction commit makes writes visible" {
  match Db.connectSqlite("sqlite::memory:", 5000) {
    case Err(e) -> assertTrue(false, "connect failed: " + e.message)
    case Ok(conn) -> {
      val _ = conn.execute(Db.sql("CREATE TABLE tx_commit (id INTEGER)"), [])
      match conn.transaction() {
        case Err(e) -> assertTrue(false, "begin tx failed: " + e.message)
        case Ok(tx) -> {
          match tx.execute(Db.sql("INSERT INTO tx_commit (id) VALUES (@p0)"), ["42"]) {
            case Err(e) -> assertTrue(false, "tx insert failed: " + e.message)
            case Ok(_) -> ()
          }
          match tx.commit() {
            case Err(e) -> assertTrue(false, "commit failed: " + e.message)
            case Ok(_) -> ()
          }
        }
      }
      match conn.query(Db.sql("SELECT id FROM tx_commit"), []) {
        case Err(e) -> assertTrue(false, "post-commit query failed: " + e.message)
        case Ok(rows) -> assertEqualInt(rows.length, 1, "committed row is visible")
      }
      conn.close()
    }
  }
}

test "SQLite: transaction rollback discards writes" {
  match Db.connectSqlite("sqlite::memory:", 5000) {
    case Err(e) -> assertTrue(false, "connect failed: " + e.message)
    case Ok(conn) -> {
      val _ = conn.execute(Db.sql("CREATE TABLE tx_rollback (id INTEGER)"), [])
      match conn.transaction() {
        case Err(e) -> assertTrue(false, "begin tx failed: " + e.message)
        case Ok(tx) -> {
          match tx.execute(Db.sql("INSERT INTO tx_rollback (id) VALUES (@p0)"), ["7"]) {
            case Err(e) -> assertTrue(false, "tx insert failed: " + e.message)
            case Ok(_) -> ()
          }
          match tx.rollback() {
            case Err(e) -> assertTrue(false, "rollback failed: " + e.message)
            case Ok(_) -> ()
          }
        }
      }
      match conn.query(Db.sql("SELECT id FROM tx_rollback"), []) {
        case Err(e) -> assertTrue(false, "post-rollback query failed: " + e.message)
        case Ok(rows) -> assertEqualInt(rows.length, 0, "rolled-back row is not visible")
      }
      conn.close()
    }
  }
}

test "SQLite: a finished transaction refuses further work and rollback stays idempotent (#7241)" {
  match Db.connectSqlite("sqlite::memory:", 5000) {
    case Err(e) -> assertTrue(false, "connect failed: " + e.message)
    case Ok(conn) -> {
      val _ = conn.execute(Db.sql("CREATE TABLE tx_done (id INTEGER)"), [])
      match conn.transaction() {
        case Err(e) -> assertTrue(false, "begin tx failed: " + e.message)
        case Ok(tx) -> {
          assertTrue(tx.isActive(), "a new transaction is active")
          match tx.commit() {
            case Err(e) -> assertTrue(false, "commit failed: " + e.message)
            case Ok(_) -> ()
          }
          assertFalse(tx.isActive(), "a committed transaction is not active")
          match tx.execute(Db.sql("INSERT INTO tx_done (id) VALUES (@p0)"), ["1"]) {
            case Ok(_) -> assertTrue(false, "execute after commit must fail")
            case Err(e) -> assertEqual(e.code, "TX_FINISHED", "execute after commit")
          }
          match tx.query(Db.sql("SELECT id FROM tx_done"), []) {
            case Ok(_) -> assertTrue(false, "query after commit must fail")
            case Err(e) -> assertEqual(e.code, "TX_FINISHED", "query after commit")
          }
          match tx.commit() {
            case Ok(_) -> assertTrue(false, "a second commit must fail")
            case Err(e) -> assertEqual(e.code, "TX_FINISHED", "second commit")
          }
          match tx.rollback() {
            case Err(e) -> assertTrue(false, "rollback after commit must be a no-op, got " + e.message)
            case Ok(_) -> ()
          }
        }
      }
      conn.close()
    }
  }
}

test "SQLite: malformed SQL maps to a QUERY_ERROR DbError, not a panic" {
  match Db.connectSqlite("sqlite::memory:", 5000) {
    case Err(e) -> assertTrue(false, "connect failed: " + e.message)
    case Ok(conn) -> {
      match conn.query(Db.sql("SELECT * FRUM nonexistent_table"), []) {
        case Ok(_) -> assertTrue(false, "expected malformed SQL to fail")
        case Err(e) -> {
          assertEqual(e.code, "QUERY_ERROR", "error code")
          assertTrue(e.message.length > 0, "error message should be non-empty")
        }
      }
      conn.close()
    }
  }
}

test "SQLite: malformed SQL on execute maps to an EXECUTE_ERROR DbError, not a panic" {
  match Db.connectSqlite("sqlite::memory:", 5000) {
    case Err(e) -> assertTrue(false, "connect failed: " + e.message)
    case Ok(conn) -> {
      match conn.execute(Db.sql("INSRT INTO nonexistent_table VALUES (1)"), []) {
        case Ok(_) -> assertTrue(false, "expected malformed SQL to fail")
        case Err(e) -> {
          assertEqual(e.code, "EXECUTE_ERROR", "error code")
          assertTrue(e.message.length > 0, "error message should be non-empty")
        }
      }
      conn.close()
    }
  }
}

test "SQLite: BLOB column round-trips through DbBytes" {
  match Db.connectSqlite("sqlite::memory:", 5000) {
    case Err(e) -> assertTrue(false, "connect failed: " + e.message)
    case Ok(conn) -> {
      val _ = conn.execute(Db.sql("CREATE TABLE blobs (id INTEGER, payload BLOB)"), [])
      // SQLite has no bound-parameter path for raw bytes in this library's
      // String-only parameter API (#5407 scope); use a literal BLOB via
      // CAST so the read-side DbBytes/`$bytes` decoding is still exercised.
      val _ = conn.execute(Db.sql("INSERT INTO blobs (id, payload) VALUES (1, CAST('abc' AS BLOB))"), [])
      match conn.query(Db.sql("SELECT payload FROM blobs WHERE id = 1"), []) {
        case Err(e) -> assertTrue(false, "query failed: " + e.message)
        case Ok(rows) -> {
          assertEqualInt(rows.length, 1, "one row returned")
          if rows.length == 1 {
            match Db.col(rows[0], "payload") {
              case DbValue.DbBytes(bytes) -> assertEqualInt(bytes.length, 3, "payload byte length")
              case _ -> assertTrue(false, "expected DbBytes for payload")
            }
          }
        }
      }
      conn.close()
    }
  }
}

test "SQLite: an injection-shaped value stays data when bound; unsafeRawSql carries an audited table name (#7241)" {
  match Db.connectSqlite("sqlite::memory:", 5000) {
    case Err(e) -> assertTrue(false, "connect failed: " + e.message)
    case Ok(conn) -> {
      val _ = conn.execute(Db.sql("CREATE TABLE people (name TEXT)"), [])
      val payload = "x'); DROP TABLE people; --"
      match conn.execute(Db.sql("INSERT INTO people (name) VALUES (@p0)"), [payload]) {
        case Err(e) -> assertTrue(false, "insert failed: " + e.message)
        case Ok(n) -> assertEqualInt(n, 1, "payload bound as one row")
      }
      val table = "people"
      match conn.query(Db.unsafeRawSql("SELECT name FROM " + table), []) {
        case Err(e) -> assertTrue(false, "query failed: " + e.message)
        case Ok(rows) -> {
          assertEqualInt(rows.length, 1, "table survived, one row")
          if rows.length == 1 {
            assertEqual(Db.dbGetString(rows[0], "name"), payload, "payload stored verbatim")
          }
        }
      }
      conn.close()
    }
  }
}

test "SQLite: a parameter-count mismatch is an Err before the driver runs, on a connection and in a transaction (#8520)" {
  match Db.connectSqlite("sqlite::memory:", 5000) {
    case Err(e) -> assertTrue(false, "connect failed: " + e.message)
    case Ok(conn) -> {
      val _ = conn.execute(Db.sql("CREATE TABLE pairs (a TEXT, b TEXT)"), [])
      match conn.execute(Db.sql("INSERT INTO pairs (a, b) VALUES (@p0, @p1)"), ["only-one"]) {
        case Ok(_) -> assertTrue(false, "too few parameters must be rejected")
        case Err(e) -> assertEqual(e.code, "PARAM_COUNT_MISMATCH", "execute: too few")
      }
      match conn.query(Db.sql("SELECT a FROM pairs"), ["extra"]) {
        case Ok(_) -> assertTrue(false, "an extra parameter must be rejected")
        case Err(e) -> assertEqual(e.code, "PARAM_COUNT_MISMATCH", "query: too many")
      }
      match conn.transaction() {
        case Err(e) -> assertTrue(false, "begin failed: " + e.message)
        case Ok(tx) -> {
          match tx.execute(Db.sql("INSERT INTO pairs (a, b) VALUES (@p0, @p1)"), ["x"]) {
            case Ok(_) -> assertTrue(false, "tx: too few parameters must be rejected")
            case Err(e) -> assertEqual(e.code, "PARAM_COUNT_MISMATCH", "tx execute: too few")
          }
          assertTrue(tx.isActive(), "a rejected statement does not finish the transaction")
          val _ = tx.rollback()
        }
      }
      conn.close()
    }
  }
}

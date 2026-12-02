//! match_nullary_case_instantiation_self_test.l - runtime regression test for
//! a nullary generic case written in a `match` arm whose result type is a
//! DIFFERENT instantiation of the scrutinee's own generic union (#9621).
//!
//! On `--target dotnet` the lowering of `case None -> None` in
//! `match opt { ... }` (scrutinee `Option[Int]`, result `Option[String]`) built
//! `Option_None<Int>`, the scrutinee's own type arguments, instead of
//! `Option_None<String>`; the consumer's cast to `Option[String]` then failed
//! with an InvalidCastException.  Every shape below hands the match result to a
//! function whose parameter is the RESULT type, so a wrongly instantiated case
//! fails at run time on both backends.
//!
//! The shapes (docs/70 phase 4c's TIR port of the MSIL lowering must pass the
//! same cases): `None`-first and `None`-last arms, expression-bodied and
//! block-bodied functions, a `val` with a declared type, a lambda body,
//! `Result` error and success arms across instantiations, a user generic union
//! and a nested match.
//!
//! Run by the native `lyric test` on BOTH targets:
//!   lyric test --target dotnet lyric-compiler/lyric/match_nullary_case_instantiation_self_test.l
//!   lyric test --target jvm    lyric-compiler/lyric/match_nullary_case_instantiation_self_test.l
@test_module
package Lyric.MatchNullaryCaseInstantiationSelfTest

import Std.Core
import Std.Testing
import Std.Collections

union Maybe[T] {
  case Just(value: T)
  case Nothing
}

func show(n: in Int): String {
  "n" + n.toString()
}

func describe(o: in Option[String]): String {
  match o {
    case Some(s) -> s
    case None -> "absent"
  }
}

func describeResult(r: in Result[String, String]): String {
  match r {
    case Ok(s) -> "ok:" + s
    case Err(e) -> "err:" + e
  }
}

func describeResultIntErr(r: in Result[Int, Int]): String {
  match r {
    case Ok(n) -> "ok:" + n.toString()
    case Err(n) -> "err:" + n.toString()
  }
}

func describeMaybe(m: in Maybe[String]): String {
  match m {
    case Just(s) -> "just:" + s
    case Nothing -> "nothing"
  }
}

func noneFirst(o: in Option[Int]): Option[String] {
  match o {
    case None -> None
    case Some(n) -> Some(value = show(n))
  }
}

func noneLast(o: in Option[Int]): Option[String] {
  match o {
    case Some(n) -> Some(value = show(n))
    case None -> None
  }
}

func noneFirstBlockBody(o: in Option[Int]): Option[String] {
  val r: Option[String] = match o {
    case None -> None
    case Some(n) -> Some(value = show(n))
  }
  return r
}

func noneFirstReturned(o: in Option[Int]): Option[String] {
  return match o {
    case None -> None
    case Some(n) -> {
      val s = show(n)
      Some(value = s)
    }
  }
}

func noneFirstTwoStatements(o: in Option[Int]): Option[String] {
  val unused = 1
  match o {
    case None -> None
    case Some(n) -> {
      val s = show(n)
      Some(value = s)
    }
  }
}

func noneFirstLambda(o: in Option[Int]): String {
  val f = { x: Option[Int] ->
    match x {
      case None -> None
      case Some(n) -> Some(value = show(n))
    }
  }
  describe(f(o))
}

func nested(o: in Option[Int], p: in Option[Int]): Option[String] {
  match o {
    case None -> None
    case Some(a) -> {
      match p {
        case None -> None
        case Some(b) -> Some(value = show(a + b))
      }
    }
  }
}

func resultErrIdentity(r: in Result[Int, String]): Result[String, String] {
  match r {
    case Err(e) -> Err(error = e)
    case Ok(n) -> Ok(value = show(n))
  }
}

func resultOkFirst(r: in Result[Int, String]): Result[String, String] {
  match r {
    case Ok(n) -> Ok(value = show(n))
    case Err(e) -> Err(error = e)
  }
}

func resultErrTypeChanges(r: in Result[Int, String]): Result[Int, Int] {
  match r {
    case Err(e) -> Err(error = e.length)
    case Ok(n) -> Ok(value = n)
  }
}

func maybeNothingFirst(m: in Maybe[Int]): Maybe[String] {
  match m {
    case Nothing -> Nothing
    case Just(n) -> Just(value = show(n))
  }
}

func maybeNothingLast(m: in Maybe[Int]): Maybe[String] {
  match m {
    case Just(n) -> Just(value = show(n))
    case Nothing -> Nothing
  }
}

func someOnlyToNone(o: in Option[Int]): Option[String] {
  match o {
    case Some(_) -> None
    case None -> None
  }
}

test "None-first arm builds the result's Option, not the scrutinee's" {
  assertEqual(describe(noneFirst(None)), "absent", "noneFirst(None)")
  assertEqual(describe(noneFirst(Some(value = 4))), "n4", "noneFirst(Some)")
}

test "None-last arm builds the result's Option" {
  assertEqual(describe(noneLast(None)), "absent", "noneLast(None)")
  assertEqual(describe(noneLast(Some(value = 5))), "n5", "noneLast(Some)")
}

test "None-first arm bound to a declared-type val" {
  assertEqual(describe(noneFirstBlockBody(None)), "absent", "block body None")
  assertEqual(describe(noneFirstBlockBody(Some(value = 6))), "n6", "block body Some")
}

test "None-first arm of a returned match" {
  assertEqual(describe(noneFirstReturned(None)), "absent", "returned None")
  assertEqual(describe(noneFirstReturned(Some(value = 7))), "n7", "returned Some")
}

test "None-first arm after another statement" {
  assertEqual(describe(noneFirstTwoStatements(None)), "absent", "stmts None")
  assertEqual(describe(noneFirstTwoStatements(Some(value = 8))), "n8", "stmts Some")
}

test "None-first arm in a lambda body" {
  assertEqual(noneFirstLambda(None), "absent", "lambda None")
  assertEqual(noneFirstLambda(Some(value = 9)), "n9", "lambda Some")
}

test "nested matches with None in both levels" {
  assertEqual(describe(nested(None, Some(value = 1))), "absent", "outer None")
  assertEqual(describe(nested(Some(value = 1), None)), "absent", "inner None")
  assertEqual(describe(nested(Some(value = 1), Some(value = 2))), "n3", "both Some")
}

test "Err arm across Result instantiations, Err first" {
  assertEqual(describeResult(resultErrIdentity(Err(error = "bad"))), "err:bad", "Err first, Err")
  assertEqual(describeResult(resultErrIdentity(Ok(value = 3))), "ok:n3", "Err first, Ok")
}

test "Err arm across Result instantiations, Ok first" {
  assertEqual(describeResult(resultOkFirst(Err(error = "bad"))), "err:bad", "Ok first, Err")
  assertEqual(describeResult(resultOkFirst(Ok(value = 3))), "ok:n3", "Ok first, Ok")
}

test "Result whose error type changes" {
  assertEqual(describeResultIntErr(resultErrTypeChanges(Err(error = "four"))), "err:4", "error type changes, Err")
  assertEqual(describeResultIntErr(resultErrTypeChanges(Ok(value = 2))), "ok:2", "error type changes, Ok")
}

test "nullary case of a user generic union, first and last" {
  assertEqual(describeMaybe(maybeNothingFirst(Nothing)), "nothing", "Nothing first, Nothing")
  assertEqual(describeMaybe(maybeNothingFirst(Just(value = 1))), "just:n1", "Nothing first, Just")
  assertEqual(describeMaybe(maybeNothingLast(Nothing)), "nothing", "Nothing last, Nothing")
  assertEqual(describeMaybe(maybeNothingLast(Just(value = 2))), "just:n2", "Nothing last, Just")
}

test "every arm a bare None with no concrete sibling" {
  assertEqual(describe(someOnlyToNone(None)), "absent", "only-None, None")
  assertEqual(describe(someOnlyToNone(Some(value = 1))), "absent", "only-None, Some")
}

//! A bare case name an enum and a union of one package share is the case of the
//! type the context expects (#9544, D919): the checker types it from the expected
//! type and the pipeline writes it `Type.Case`, so every target builds the case of
//! the same type.
//!
//!   lyric test --target dotnet lyric-compiler/lyric/enum_union_case_self_test.l
//!   lyric test --target jvm    lyric-compiler/lyric/enum_union_case_self_test.l
@test_module
package Lyric.EnumUnionCaseSelfTest

import Std.Core
import Std.Testing

enum Status {
  case Ready
  case Done
}

union Wrapper {
  case Ready
  case Pending
}

func statusToInt(s: in Status): Int {
  match s {
    case Status.Ready -> 1
    case Status.Done -> 2
  }
}

func wrapperToInt(w: in Wrapper): Int {
  match w {
    case Wrapper.Ready -> 10
    case Wrapper.Pending -> 20
  }
}

test "the shared case is the enum's where an enum is expected" {
  var s: Status = Ready
  val t: Status = Ready
  assertEqualInt(statusToInt(s), 1, "var binding")
  assertEqualInt(statusToInt(t), 1, "val binding")
  assertEqualInt(statusToInt(Ready), 1, "argument")
}

test "the shared case is the union's where the union is expected" {
  val w: Wrapper = Ready
  assertEqualInt(wrapperToInt(w), 10, "val binding")
  assertEqualInt(wrapperToInt(Ready), 10, "argument")
}

test "a case only one of them declares is unaffected" {
  assertEqualInt(statusToInt(Done), 2, "the enum's own case")
  assertEqualInt(wrapperToInt(Pending), 20, "the union's own case")
}

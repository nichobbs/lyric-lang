//! A non-generic function overloaded with a generic one of the same name (#9444, D927): a call only the
//! generic overload can take is specialised from it, a call both fit binds the non-generic one (it fills
//! the fewest defaults), and the generic overloads keep their defaults.  Before the fix `gen("a")` bound
//! the non-generic overload during monomorphisation and the build produced an invalid program on dotnet
//! (InvalidProgramException) and a missing class on the JVM (NoClassDefFoundError).
//!
//!   lyric test --target dotnet lyric-compiler/lyric/mixed_overload_self_test.l
//!   lyric test --target jvm    lyric-compiler/lyric/mixed_overload_self_test.l
@test_module
package Lyric.MixedOverloadSelfTest

import Std.Core
import Std.Testing

func gen(x: in Int): Int {
  77
}

func gen[T](x: in T, y: in Int = 1, z: in Int = 2): Int {
  y + z
}

func gen[T](x: in T, y: in Int = 1): Int {
  y * 100
}

test "a call only the generic overloads take fills their defaults" {
  assertEqualInt(gen("a"), 100, "one argument: the overload that fills the fewest defaults")
  assertEqualInt(gen("a", 3), 300, "two arguments")
  assertEqualInt(gen("a", 3, 4), 7, "three arguments")
}

test "a call the non-generic overload fits binds it" {
  assertEqualInt(gen(5), 77, "an Int argument")
}

func pick[T](x: in T, tag: in Int = 1): Int {
  tag + 10
}

func pick(x: in Int): Int {
  5
}

test "the non-generic overload may be declared after the generic one" {
  assertEqualInt(pick("s"), 11, "a String takes the generic overload")
  assertEqualInt(pick("s", 4), 14, "an explicit default")
  assertEqualInt(pick(9), 5, "an Int takes the non-generic overload")
}

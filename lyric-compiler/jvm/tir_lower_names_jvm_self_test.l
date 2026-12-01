//! tir_lower_names_jvm_self_test.l - the name `Jvm.TirLower` gives an instance of a generic function (docs/70 phase 4b, D947):
//! `base[A,B]` becomes `base__A__B`, as the AST lowering's `specFuncName` spells it, and an argument that is itself applied
//! stays unmangled (finds no function, so the function stays on the AST path).
@test_module
package Jvm.TirLowerNamesJvmSelfTest

import Std.Core
import Std.Testing
import Jvm.TirLower

test "a primitive argument is appended to the base name" {
  assertEqual(astInstanceName("pick[Int]"), "pick__Int", "one argument")
  assertEqual(astInstanceName("pairUp[Int,String]"), "pairUp__Int__String", "two arguments")
}

test "a package type is named by its last segment" {
  assertEqual(astInstanceName("keep[App::Point]"), "keep__Point", "the package is dropped")
}

test "an applied, tupled or nullable argument is left unmangled" {
  assertEqual(astInstanceName("keep[List[Int]]"), "keep[List[Int]]", "an application")
  assertEqual(astInstanceName("keep[(Int,Int)]"), "keep[(Int,Int)]", "a tuple")
  assertEqual(astInstanceName("keep[Int?]"), "keep[Int?]", "a nullable")
}

test "a name with no arguments is unchanged" {
  assertEqual(astInstanceName("plain"), "plain", "no brackets")
}

//! tir_lower_names_jvm_self_test.l - the name `Jvm.TirLower` gives an instance of a generic function (docs/70 phase 4b, D947):
//! `base[A,B]` becomes `base__A__B`, as the AST lowering's `specFuncName` spells it, and an applied, tupled, nullable or slice
//! argument is mangled like `Lyric.Mono`'s `typeExprKey`.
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

test "an applied, tupled or nullable argument is mangled like Mono's typeExprKey" {
  assertEqual(astInstanceName("keep[List[Int]]"), "keep__List_Int", "an application")
  assertEqual(astInstanceName("keep[App::Msg[App::Point]]"), "keep__Msg_Point", "a package application")
  assertEqual(astInstanceName("keep[Map[String,List[Int]]]"), "keep__Map_String_List_Int", "nested arguments")
  assertEqual(astInstanceName("keep[(Int,Int)]"), "keep__Tup_Int_Int", "a tuple")
  assertEqual(astInstanceName("keep[Int?]"), "keep__Nullable_Int", "a nullable")
  assertEqual(astInstanceName("keep[slice[Byte]]"), "keep__Slice_Byte", "a slice")
  assertEqual(astInstanceName("pairUp[Msg[Int],String]"), "pairUp__Msg_Int__String", "two arguments, one applied")
}

test "an argument that is not mangled leaves the key unchanged" {
  assertEqual(astInstanceName("keep[func(Int): Int]"), "keep[func(Int): Int]", "a function type")
}

test "a name with no arguments is unchanged" {
  assertEqual(astInstanceName("plain"), "plain", "no brackets")
}

test "a type argument written qualified keeps the last package segment in the alternative name" {
  assertEqual(astInstanceName("concat[Ws::WsEndpoint]"), "concat__WsEndpoint", "bare")
  assertEqual(astInstanceName("concat[Ws::WsEndpoint]", true), "concat__Ws_WsEndpoint", "qualified")
  assertEqual(
    astInstanceName("keep[Std.Core::Option[App::Point]]", true),
    "keep__Core_Option_App_Point",
    "package application"
  )
  assertEqual(astInstanceName("pick[Int]", true), "pick__Int", "a primitive has no package")
  assertEqual(
    astInstanceName("pairUp[Int,Std.Core::Option[Int]]", true),
    "pairUp__Int__Core_Option_Int",
    "two arguments"
  )
}

test "an instance key reads both spellings" {
  match tirTopLevelFn("Std.Iter::concat[Ws::WsEndpoint](slice[T],slice[T])") {
    case Some(n) -> {
      assertEqual(n.name, "concat__WsEndpoint", "bare")
      assertEqual(n.altName, "concat__Ws_WsEndpoint", "qualified")
    }
    case None -> assertTrue(false, "the key is a top-level function")
  }
  match tirTopLevelFn("App::plain(Int)") {
    case Some(n) -> assertEqual(n.altName, n.name, "no type argument")
    case None -> assertTrue(false, "the key is a top-level function")
  }
}

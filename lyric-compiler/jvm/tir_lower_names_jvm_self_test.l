//! tir_lower_names_jvm_self_test.l - the name `Jvm.TirLower` gives an instance of a generic function (docs/70 phase 4b, D947):
//! `base[A,B]` becomes `base__A__B`, as the AST lowering's `specFuncName` spells it, and an applied, tupled, nullable or slice
//! argument is mangled like the former AST monomorphiser's `typeExprKey`.
@test_module
package Jvm.TirLowerNamesJvmSelfTest

import Std.Core
import Std.Collections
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
  assertEqual(astInstanceName("keep[array[2,Int]]"), "keep__ArrV2_Int", "an array")
  assertEqual(astInstanceName("keep[List[array[3,String]]]"), "keep__List_ArrV3_String", "an array in an application")
  assertEqual(astInstanceName("keep[array[N,Int]]"), "keep[array[N,Int]]", "a named length stays on the AST path")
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

test "an extern type argument is read as the alias the program declares for the host (D1098)" {
  val alias: Map[String, String] = newMap()
  alias.add("java.lang.Object", "JObj")
  alias.add("java.lang.String", "JStr")
  assertEqual(
    astInstanceName(aliasExternArgs("keepFirst[extern java.lang.Object]", alias)),
    "keepFirst__JObj",
    "one extern argument"
  )
  assertEqual(
    aliasExternArgs("Main::both[extern java.lang.Object,extern java.lang.String](T)", alias),
    "Main::both[JObj,JStr](T)",
    "two"
  )
  assertEqual(
    aliasExternArgs("Main::f[List[extern java.lang.Object]](T)", alias),
    "Main::f[List[JObj]](T)",
    "inside an application"
  )
  assertEqual(
    aliasExternArgs("Main::g[extern java.io.File](T)", alias),
    "Main::g[extern java.io.File](T)",
    "a host with no alias is left as it is"
  )
  assertEqual(aliasExternArgs("Main::h[Int](T)", alias), "Main::h[Int](T)", "no extern argument")
}

test "an AST copy's name admits each way the AST abbreviates a type argument's package (D1257)" {
  val head = "diff[Ui.Core::SessionMsg[Customers.List.Logic::Msg]]"
  assertTrue(astNameAdmits(head, "diff__SessionMsg_Msg"), "short")
  assertTrue(astNameAdmits(head, "diff__SessionMsg_Logic_Msg"), "two segments")
  assertTrue(astNameAdmits(head, "diff__SessionMsg_Customers_List_Logic_Msg"), "the whole package")
  assertTrue(astNameAdmits(head, "diff__Core_SessionMsg_Customers_List_Logic_Msg"), "head and argument qualified")
  assertTrue(not astNameAdmits(head, "diff__SessionMsg_Edit_Msg"), "another package")
  assertTrue(not astNameAdmits(head, "diff__SessionMsg_Msg__Int"), "an argument too many")
  val three = "instance[Customers.List.Logic::Model,Customers.List.Logic::Msg,Customers.List.Logic::Effect]"
  assertTrue(
    astNameAdmits(three, "instance__Customers_List_Logic_Model__Customers_List_Logic_Msg__Customers_List_Logic_Effect"),
    "three qualified arguments"
  )
  assertTrue(astNameAdmits(three, "instance__Model__Msg__Effect"), "three short arguments")
  assertTrue(
    astNameAdmits(three, "instance__Customers_List_Logic_Model__Msg__Effect"),
    "arguments abbreviated differently"
  )
  assertTrue(not astNameAdmits("pick[Int]", "pick__String"), "a different primitive")
  assertTrue(astNameAdmits("pick[Int]", "pick__Int"), "a primitive")
}

test "an instance's full name carries the whole package path of each argument (D1280)" {
  match tirTopLevelFn("Same.Lib::unbox[Same.A.Logic::Msg](Box[Same.A.Logic::Msg])") {
    case Some(n) -> {
      assertEqual(n.fullName, "unbox__Same_A_Logic_Msg", "the whole path")
      assertEqual(n.name, "unbox__Msg", "the bare name stays for a copy the checker recorded no arguments for")
    }
    case None -> assertTrue(false, "the key names a top-level function")
  }
  match tirTopLevelFn("Same.Lib::unbox[Same.B.Logic::Msg](Box[Same.B.Logic::Msg])") {
    case Some(n) -> assertEqual(n.fullName, "unbox__Same_B_Logic_Msg", "two types of one short name have two names")
    case None -> assertTrue(false, "the key names a top-level function")
  }
}

test "an AST copy of a generic of another package may carry the __in__ alias of its package" {
  match tirTopLevelFn("Ui.Grid::start[Customers.Domain::Customer](Grid[Row])") {
    case Some(n) -> {
      assertEqual(
        withInAlias(n, n.fullName),
        "start__in__Ui_Grid__Customers_Domain_Customer",
        "the alias goes after the base name"
      )
      assertEqual(
        withoutInAlias(n, "start__in__Ui_Grid__Customers_Domain_Customer"),
        n.fullName,
        "and comes off again"
      )
      assertEqual(withoutInAlias(n, "start__Customer"), "start__Customer", "a name without it is unchanged")
    }
    case None -> assertTrue(false, "the key names a top-level function")
  }
}

test "two instance heads that reach one JVM method name are told apart (D1386)" {
  val claimed: Map[String, String] = newMap()
  match tirTopLevelFn("P::f[param(A::Box,0)](Int)") {
    case Some(a) -> match tirTopLevelFn("P::f[param(A__Box,0)](Int)") {
      case Some(b) -> {
        assertTrue(isSome(claimInstanceName(claimed, a)), "the first head claims the name")
        assertTrue(isSome(claimInstanceName(claimed, a)), "the same head may claim it again")
        assertTrue(isNone(claimInstanceName(claimed, b)), "another head with the same name does not")
      }
      case None -> assertTrue(false, "the second key names a top-level function")
    }
    case None -> assertTrue(false, "the first key names a top-level function")
  }
}

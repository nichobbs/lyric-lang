//! tir_lower_names_jvm_self_test.l - the names `Jvm.TirLower` reads from a TIR key and gives an erased instance of a
//! generic function (docs/70 phase 4b, D947, D1386).
@test_module
package Jvm.TirLowerNamesJvmSelfTest

import Std.Core
import Std.Testing
import Std.Collections
import Jvm.TirLower

test "an instance key reads its base name and head" {
  match tirTopLevelFn("Std.Iter::concat[Ws::WsEndpoint](slice[T],slice[T])") {
    case Some(n) -> {
      assertTrue(n.isInstance, "an instance")
      assertEqual(n.base, "concat", "the generic's own name")
      assertEqual(n.head, "concat[Ws::WsEndpoint]", "the head keeps the arguments")
      assertEqualInt(n.arity, 2, "two parameters")
    }
    case None -> assertTrue(false, "the key is a top-level function")
  }
  match tirTopLevelFn("App::plain(Int)") {
    case Some(n) -> {
      assertTrue(not n.isInstance, "not an instance")
      assertEqual(n.name, "plain", "the declared name")
    }
    case None -> assertTrue(false, "the key is a top-level function")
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

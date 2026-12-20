//! iface_items_self_test.l - Lyric.IfaceItems (docs/70 phase 5b): the items built from a package
//! interface have the shapes of the declarations the package was built from.
@test_module
package Lyric.IfaceItemsSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Parser
import Lyric.Resolve.{renumberNodeIds}
import Lyric.Symbols
import Lyric.Iface
import Lyric.IfaceBuild
import Lyric.IfaceItems
import Lyric.TypeChecker

func targets(): List[String] {
  val ts: List[String] = newList()
  ts.add("dotnet")
  ts
}

func joinLines(xs: in List[String]): String {
  var s = ""
  for x in xs {
    s = s + x + "\n"
  }
  s
}

/// The shapes of the source's own items and of the items built from its interface.
func shapesOf(src: in String): List[List[String]] {
  val pr = parse(src)
  val res = check(renumberNodeIds(pr.file).file)
  var errs = ""
  for d in res.diagnostics {
    errs = errs + d.code + " " + d.message + "; "
  }
  assertEqual(errs, "", "the source checks")
  val fromSource = itemShapes(pr.file.items)
  match buildIface(res, newList(), targets()) {
    case Ok(iface) -> {
      val built = itemsOfIface(iface, res.symbols.interner, newMap())
      assertEqual(joinLines(built.notes), "", "nothing was inexpressible")
      val both: List[List[String]] = newList()
      both.add(fromSource)
      both.add(itemShapes(built.items))
      both
    }
    case Err(errs2) -> {
      assertTrue(false, "the interface builds: " + joinLines(errs2))
      newList()
    }
  }
}

func same(src: in String, label: in String) {
  val both = shapesOf(src)
  assertEqual(joinLines(both[1]), joinLines(both[0]), label)
}

test "functions: modes, defaults, async, purity and generics" {
  same(
    "package P\n\n@pure\npub func add(a: Int, b: Int): Int {\n  a + b\n}\n\npub func fill(buf: inout String, n: Int = 3) {\n}\n\npub async func later(x: Int): Int {\n  x\n}\n\npub func pick[T](a: in T, b: in T): T {\n  a\n}\n",
    "functions"
  )
}

test "records, unions, enums and constants" {
  same(
    "package P\n\npub record Point {\n  x: Int\n  y: Int = 0\n}\n\npub union Shape {\n  case Circle(radius: Int)\n  case Empty\n}\n\npub enum Color {\n  case Red\n  case Green\n}\n\npub const Max: Int = 100\n",
    "types"
  )
}

test "aliases, distinct types and ranges" {
  same("package P\n\npub type Age = Int range 0 ..= 150\npub alias Name = String\n", "aliases")
}

test "interfaces and bounds" {
  same(
    "package P\n\npub interface Show {\n  func show(self: in Self): String\n}\n\npub func render[T](x: in T): String\n  where T: Show\n{\n  \"\"\n}\n",
    "interfaces"
  )
}

test "impls of public types are items of the interface" {
  same(
    "package P\n\npub interface Show {\n  func show(self: in Self): String\n}\n\npub record Point {\n  x: Int\n}\n\nimpl Show for Point {\n  func show(self: in Point): String {\n    \"p\"\n  }\n}\n",
    "impls"
  )
}

test "private declarations are not items of the interface" {
  val both = shapesOf("package P\n\nfunc hidden(): Int {\n  1\n}\n\npub func shown(): Int {\n  1\n}\n")
  assertEqual(joinLines(both[1]), joinLines(both[0]), "private")
}

test "a reader that does not use bodies ignores the method declarations under a generic impl (D1227)" {
  same(
    "package P\n\npub interface Sized {\n  func size(self: in Self): Int\n}\n\npub record Box[T] {\n  value: T\n}\n\nimpl[T] Sized for Box[T] {\n  func size(self: in Box[T]): Int {\n    1\n  }\n}\n",
    "generic impls"
  )
}

test "a marker bound is rebuilt as the marker, not as its reserved key (D1310)" {
  same("package P\n\npub func sub2[T](a: in T, b: in T): T where T: Sub {\n  a - b\n}\n", "marker bound")
}

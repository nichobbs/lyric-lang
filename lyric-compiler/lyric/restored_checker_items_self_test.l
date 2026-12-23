//! restored_checker_items_self_test.l - Lyric.Pipeline.pipeInterfaceItems and pipeCrossPackageItemsOf (docs/70 phase 5c,
//! D1565): a restored dependency's declarations are read from its package interface, and a consumer's checker sees the ones
//! another package can name.
@test_module
package Lyric.RestoredCheckerItemsSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Parser
import Lyric.Resolve.{renumberNodeIds}
import Lyric.Iface
import Lyric.IfaceBuild
import Lyric.IfaceItems
import Lyric.TypeChecker
import Lyric.Pipeline
import Lyric.Tir.Build as TirBuild

func targets(): List[String] {
  val ts: List[String] = newList()
  ts.add("dotnet")
  ts
}

func bytesOf(src: in String): slice[Byte] {
  val pr = parse(src)
  val res = check(renumberNodeIds(pr.file).file)
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(b) -> b.bytes
    case _ -> {
      assertTrue(false, "the interface builds");
      [1u8]
    }
  }
}

func funcNames(items: in List[Item]): List[String] {
  val names: List[String] = newList()
  for it in items {
    match it.kind {
      case IFunc(fn) -> names.add(fn.name)
      case _ -> ()
    }
  }
  names
}

func joined(xs: in List[String]): String {
  var s = ""
  for x in xs {
    s = s + x + ","
  }
  s
}

test "a registered interface supplies the declarations, and the checker reads the ones another package can name" {
  val dep = pipeNewDepDefaults()
  TirBuild.registerInterface(
    dep,
    "P",
    bytesOf("package P\n\npub func named(): Int {\n  1\n}\n\nfunc hidden(): Int {\n  2\n}\n")
  )
  val items = pipeInterfaceItems(dep, pipeInterfaceExternNames(dep, newList()), "P")
  assertEqual(joined(funcNames(pipeCrossPackageItemsOf(items))), "named,", "only what another package can name")
}

// A host type declared under a different name by each package (`System.DateTime` is `Instant` in one and `FileTime` in another): a
// restored package of any library reads the name of a package it can see, not the first one declared anywhere (D1551).
test "an extern alias is the one a visible package declares" {
  val names: Map[String, String] = newMap()
  names["System.DateTime"] = "FileTime"
  names["System.Uri"] = "Uri"
  names[IfaceItems.externPackageKey("Lib.Files", "System.DateTime")] = "Lib.Files.FileTime"
  names[IfaceItems.externPackageKey("Lib.Clock", "System.DateTime")] = "Lib.Clock.Instant"
  val seen: List[String] = newList()
  seen.add("Lib.Clock")
  val got = pipeExternNamesVisibleTo(names, seen)
  assertEqual(got["System.DateTime"], "Lib.Clock.Instant", "the visible package's name wins")
  assertEqual(got["System.Uri"], "Uri", "a type no visible package declares keeps the global name")
  assertEqualInt(got.count, 2, "package-keyed entries are not part of the result")
}

//! restored_checker_items_self_test.l - Lyric.Pipeline.pipeRestoredCheckerItems (docs/70 phase 5b, D1541):
//! a restored dependency's declarations are read from its package interface when the interface is
//! registered and readable, and from the contract metadata's source otherwise.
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

test "a registered interface supplies the items, not the contract source" {
  val dep = pipeNewDepDefaults()
  TirBuild.registerInterface(dep, "P", bytesOf("package P\n\npub func fromInterface(): Int {\n  1\n}\n"))
  val source = parse("package P\n\npub func fromSource(): Int {\n  2\n}\n").file
  val got = pipeRestoredCheckerItems(dep, pipeInterfaceExternNames(dep, newList()), "P", source)
  assertTrue(got.fromInterface, "read from the interface")
  assertEqual(joined(funcNames(got.items)), "fromInterface,", "the interface's declarations")
}

test "a package with no registered interface is read from its source" {
  val dep = pipeNewDepDefaults()
  val source = parse("package P\n\npub func fromSource(): Int {\n  2\n}\n\nfunc hidden(): Int {\n  3\n}\n").file
  val got = pipeRestoredCheckerItems(dep, pipeInterfaceExternNames(dep, newList()), "P", source)
  assertTrue(not got.fromInterface, "read from the source")
  assertEqual(joined(funcNames(got.items)), "fromSource,", "only what another package can name")
}

test "an interface that does not decode falls back to the source" {
  val dep = pipeNewDepDefaults()
  val junk: slice[Byte] = [1u8, 2u8, 3u8]
  TirBuild.registerInterface(dep, "P", junk)
  val source = parse("package P\n\npub func fromSource(): Int {\n  2\n}\n").file
  val got = pipeRestoredCheckerItems(dep, pipeInterfaceExternNames(dep, newList()), "P", source)
  assertTrue(not got.fromInterface, "read from the source")
  assertEqual(joined(funcNames(got.items)), "fromSource,", "the source's declarations")
}

test "two declarations of one key keep a package on its contract source (D1541)" {
  val pr = parse("package P\n\npub func f(n: Int): Int {\n  n\n}\n")
  val res = check(renumberNodeIds(pr.file).file)
  match buildIface(res, newList(), targets()) {
    case Ok(iface) -> {
      val twice: List[IfDecl] = newList()
      for d in iface.decls {
        twice.add(d)
        twice.add(d)
      }
      match encodeIface(iface.copy(decls = twice), res.symbols.interner) {
        case Ok(bytes) -> {
          val dep = pipeNewDepDefaults()
          TirBuild.registerInterface(dep, "P", bytes)
          val source = parse("package P\n\npub func fromSource(): Int {\n  2\n}\n").file
          val got = pipeRestoredCheckerItems(dep, pipeInterfaceExternNames(dep, newList()), "P", source)
          assertTrue(not got.fromInterface, "read from the source")
          assertEqual(joined(funcNames(got.items)), "fromSource,", "the source's declarations")
        }
        case Err(msg) -> assertTrue(false, "the interface encodes: " + msg)
      }
    }
    case Err(errs) -> assertTrue(false, "the interface builds: " + joined(errs))
  }
}

test "a default the interface does not carry keeps a package on its contract source (D1541)" {
  val pr = parse("package P\n\npub func fill(n: Int = 3): Int {\n  n\n}\n")
  val res = check(renumberNodeIds(pr.file).file)
  match buildIface(res, newList(), targets()) {
    case Ok(iface) -> {
      val stripped: List[IfDecl] = newList()
      for d in iface.decls {
        match d.detail {
          case IfDFunc(tps, params, ret, isAsync, isAxiom, isPure, isGenerator) -> {
            val ps: List[IfParam] = newList()
            for p in params {
              ps.add(p.copy(dflt = None))
            }
            stripped.add(d.copy(detail = IfDFunc(tps, ps, ret, isAsync, isAxiom, isPure, isGenerator)))
          }
          case _ -> stripped.add(d)
        }
      }
      match encodeIface(iface.copy(decls = stripped), res.symbols.interner) {
        case Ok(bytes) -> {
          val dep = pipeNewDepDefaults()
          TirBuild.registerInterface(dep, "P", bytes)
          val source = parse("package P\n\npub func fromSource(): Int {\n  2\n}\n").file
          val got = pipeRestoredCheckerItems(dep, pipeInterfaceExternNames(dep, newList()), "P", source)
          assertTrue(not got.fromInterface, "read from the source")
        }
        case Err(msg) -> assertTrue(false, "the interface encodes: " + msg)
      }
    }
    case Err(errs) -> assertTrue(false, "the interface builds: " + joined(errs))
  }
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

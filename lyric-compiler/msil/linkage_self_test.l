//! linkage_self_test.l - the MSIL linkage writer reports what it cannot record (docs/70 section 9.5, D1550).
//!
//! `withDotnetFunctionLinkage` appends the dotnet table of a package's functions to its interface.  It reports (I0010) an
//! interface it cannot read back, and (I0011) a declared overload that has no emitted method, instead of returning an interface
//! with a thinner table.
@test_module
package Msil.LinkageSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Lyric.Lexer
import Lyric.Parser
import Lyric.Resolve.{renumberNodeIds}
import Lyric.Symbols
import Lyric.Iface
import Lyric.IfaceBuild
import Lyric.TypeChecker
import Msil.Lowering
import Msil.Linkage
import Msil.LinkageInst

func targets(): List[String] {
  val ts: List[String] = newList()
  ts.add("dotnet")
  ts
}

func builtInterface(src: in String): slice[Byte] {
  val pr = parse(src)
  val res = check(renumberNodeIds(pr.file).file)
  match buildIfaceOutcome(res, newList(), targets()) {
    case IOBuilt(b) -> b.bytes
    case _ -> {
      assertTrue(false, "the interface builds")
      val none: List[Byte] = newList()
      none.toArray()
    }
  }
}

func emitted(name: in String, p: in MsilType): MFunc {
  MFunc(flags = 22, name = name, params = [p], ret = MInt, insns = newList(), maxStack = 0, locals = newList())
}

func packageOf(fs: in List[MFunc]): MPackage {
  val items: List[MPackageItem] = newList()
  items.add(MPFuncs(hostClass = "P", funcs = fs, staticFields = newList(), cctorLocals = newList()))
  MPackage(packageName = "P", items = items)
}

val twoOverloads: String = "package P\n\npub func f(a: Int): Int {\n  a\n}\n\npub func f(a: String): Int {\n  1\n}\n"

test "a package whose overloads were all emitted records no problem" {
  val fs: List[MFunc] = newList()
  fs.add(emitted("f", MInt))
  fs.add(emitted("f", MString))
  val linked = withDotnetFunctionLinkage(builtInterface(twoOverloads), packageOf(fs))
  assertEqualInt(linked.problems.count, 0, "no problem")
  match decodeIface(linked.bytes, newDefPathInterner()) {
    case Ok(back) -> assertEqualInt(lookupFuncLinks(back, "dotnet", "P", "f", 1).count, 2, "one entry per overload")
    case Err(msg) -> assertTrue(false, "the result decodes: " + msg)
  }
}

test "a declared overload with no emitted method is reported, not given a copy of another's entry (I0011)" {
  val fs: List[MFunc] = newList()
  fs.add(emitted("f", MInt))
  val linked = withDotnetFunctionLinkage(builtInterface(twoOverloads), packageOf(fs))
  assertEqualInt(linked.problems.count, 1, "one problem")
  assertEqual(linked.problems[0].code, "I0011", "its code")
  assertTrue(linked.problems[0].message.contains("overload 2 of the function 'f'"), linked.problems[0].message)
  match decodeIface(linked.bytes, newDefPathInterner()) {
    case Ok(back) -> assertEqualInt(
      lookupFuncLinks(back, "dotnet", "P", "f", 1).count,
      1,
      "only the emitted overload has an entry"
    )
    case Err(msg) -> assertTrue(false, "the result decodes: " + msg)
  }
}

test "bytes that are not an interface are reported (I0010)" {
  val junk: List[Byte] = newList()
  junk.add(1u8)
  junk.add(2u8)
  val linked = withDotnetFunctionLinkage(junk.toArray(), packageOf(newList()))
  assertEqualInt(linked.problems.count, 1, "one problem")
  assertEqual(linked.problems[0].code, "I0010", "its code")
}

test "an interface the instance writer cannot read is reported (I0012)" {
  val junk: List[Byte] = newList()
  junk.add(1u8)
  junk.add(2u8)
  val none: List[MsilInstanceLinkIn] = newList()
  val linked = withDotnetInstanceLinkage(junk.toArray(), "P", none, newList(), newList())
  assertEqualInt(linked.problems.count, 1, "one problem")
  assertEqual(linked.problems[0].code, "I0012", "its code")
  assertTrue(linked.problems[0].message.contains("package 'P'"), linked.problems[0].message)
}

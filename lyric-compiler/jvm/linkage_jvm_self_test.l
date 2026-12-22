//! linkage_jvm_self_test.l - the JVM linkage writer reports what it cannot record (docs/70 section 9.5, D1550).
//!
//! `withJvmFunctionLinkage` appends the JVM table of a package's functions, read from its emitted class file, to its interface.
//! It reports (I0010) an interface or a class file it cannot read, and (I0011) a declared overload with no emitted method,
//! instead of returning an interface with a thinner table.
@test_module
package Jvm.LinkageJvmSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.Char
import Lyric.Lexer
import Lyric.Parser
import Lyric.Resolve.{renumberNodeIds}
import Lyric.Symbols
import Lyric.Iface
import Lyric.IfaceBuild
import Lyric.TypeChecker
import Jvm.Linkage
import Jvm.LinkageInst

func targets(): List[String] {
  val ts: List[String] = newList()
  ts.add("jvm")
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

func u2(buf: in List[Byte], v: in Int) {
  buf.add(((v / 256) % 256).toByte())
  buf.add((v % 256).toByte())
}

func utf8Entry(buf: in List[Byte], s: in String) {
  buf.add(1u8)
  u2(buf, s.length)
  var i = 0
  while i < s.length {
    buf.add(toInt(s[i]).toByte())
    i = i + 1
  }
}

/// A class file `P` whose only methods are the public static methods `name` with the descriptors in `descs`.
func classWithStatics(name: in String, descs: in List[String]): slice[Byte] {
  val buf: List[Byte] = newList()
  buf.add(202u8)
  buf.add(254u8)
  buf.add(186u8)
  buf.add(190u8)
  u2(buf, 0)
  u2(buf, 52)
  // The pool: 1 Utf8 P, 2 Class 1, 3 Utf8 java/lang/Object, 4 Class 3, 5 Utf8 name, then one Utf8 per descriptor.
  u2(buf, 6 + descs.count)
  utf8Entry(buf, "P")
  buf.add(7u8)
  u2(buf, 1)
  utf8Entry(buf, "java/lang/Object")
  buf.add(7u8)
  u2(buf, 3)
  utf8Entry(buf, name)
  for d in descs {
    utf8Entry(buf, d)
  }
  u2(buf, 33)
  u2(buf, 2)
  u2(buf, 4)
  u2(buf, 0)
  u2(buf, 0)
  u2(buf, descs.count)
  var k = 0
  while k < descs.count {
    u2(buf, 9)
    u2(buf, 5)
    u2(buf, 6 + k)
    u2(buf, 0)
    k = k + 1
  }
  u2(buf, 0)
  buf.toArray()
}

val twoOverloads: String = "package P\n\npub func f(a: Int): Int {\n  a\n}\n\npub func f(a: String): Int {\n  1\n}\n"

test "a package whose overloads were all emitted records no problem" {
  val descs: List[String] = newList()
  descs.add("(I)I")
  descs.add("(Ljava/lang/String;)I")
  val linked = withJvmFunctionLinkage(builtInterface(twoOverloads), classWithStatics("f", descs), "P")
  assertEqualInt(linked.problems.count, 0, "no problem")
  match decodeIface(linked.bytes, newDefPathInterner()) {
    case Ok(back) -> assertEqualInt(lookupFuncLinks(back, "jvm", "P", "f", 1).count, 2, "one entry per overload")
    case Err(msg) -> assertTrue(false, "the result decodes: " + msg)
  }
}

test "a declared overload with no emitted method is reported, not given a copy of another's entry (I0011)" {
  val descs: List[String] = newList()
  descs.add("(I)I")
  val linked = withJvmFunctionLinkage(builtInterface(twoOverloads), classWithStatics("f", descs), "P")
  assertEqualInt(linked.problems.count, 1, "one problem")
  assertEqual(linked.problems[0].code, "I0011", "its code")
  assertTrue(linked.problems[0].message.contains("overload 2 of the function 'f'"), linked.problems[0].message)
  match decodeIface(linked.bytes, newDefPathInterner()) {
    case Ok(back) -> assertEqualInt(
      lookupFuncLinks(back, "jvm", "P", "f", 1).count,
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
  val linked = withJvmFunctionLinkage(junk.toArray(), classWithStatics("f", newList()), "P")
  assertEqualInt(linked.problems.count, 1, "one problem")
  assertEqual(linked.problems[0].code, "I0010", "its code")
}

test "a class file that does not parse is reported (I0010)" {
  val junk: List[Byte] = newList()
  junk.add(1u8)
  junk.add(2u8)
  val linked = withJvmFunctionLinkage(builtInterface(twoOverloads), junk.toArray(), "P")
  assertEqualInt(linked.problems.count, 1, "one problem")
  assertEqual(linked.problems[0].code, "I0010", "its code")
  assertTrue(linked.problems[0].message.contains("does not parse"), linked.problems[0].message)
}

test "a function declared Type.member is recorded under its mangled method name, found by its declared name" {
  val descs: List[String] = newList()
  descs.add("(LAcc;)I")
  val src = "package P\n\npub record Acc {\n  n: Int\n}\n\npub func Acc.scaled(self: in Acc): Int {\n  self.n\n}\n"
  val linked = withJvmFunctionLinkage(builtInterface(src), classWithStatics("Acc$scaled", descs), "P")
  assertEqualInt(linked.problems.count, 0, "no problem")
  match decodeIface(linked.bytes, newDefPathInterner()) {
    case Ok(back) -> {
      val found = lookupFuncLinks(back, "jvm", "P", "Acc.scaled", 1)
      assertEqualInt(found.count, 1, "one entry")
      assertEqual(found[0].name, "Acc$scaled", "the emitted name")
    }
    case Err(msg) -> assertTrue(false, "the result decodes: " + msg)
  }
}

test "an interface the instance writer cannot read is reported (I0012)" {
  val junk: List[Byte] = newList()
  junk.add(1u8)
  junk.add(2u8)
  val classes: Map[String, slice[Byte]] = newMap()
  val linked = withJvmInstanceLinkage(junk.toArray(), "P", classes)
  assertEqualInt(linked.problems.count, 1, "one problem")
  assertEqual(linked.problems[0].code, "I0012", "its code")
}

test "a class file of an instance that does not parse is reported (I0012)" {
  val junk: List[Byte] = newList()
  junk.add(1u8)
  junk.add(2u8)
  val classes: Map[String, slice[Byte]] = newMap()
  classes.add("P/Box", junk.toArray())
  val members: List[InstanceMember] = newList()
  val ins: List[InstanceLinkIn] = newList()
  ins.add(
    InstanceLinkIn(
      key = "P::Box[uint]",
      homePkg = "P",
      cls = "P/Box",
      isUnion = false,
      caseClasses = newList(),
      members = members
    )
  )
  setInstanceLinkage(ins, newList())
  val linked = withJvmInstanceLinkage(builtInterface(twoOverloads), "P", classes)
  assertEqualInt(linked.problems.count, 1, "one problem")
  assertEqual(linked.problems[0].code, "I0012", "its code")
  assertTrue(linked.problems[0].message.contains("P/Box"), linked.problems[0].message)
}

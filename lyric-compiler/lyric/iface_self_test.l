//! iface_self_test.l - Lyric.Iface codec and model (docs/70 §9.2, §9.6).
//!
//! Covers the LEB128 and string-table primitives, the encode/decode round trip
//! for every declaration kind, determinism (the bytes do not depend on the
//! order a producer collected declarations in), the hash, a golden dump, and
//! the rejection of every kind of malformed file.
@test_module
package Lyric.IfaceSelfTest

import Std.Core
import Std.Collections
import Std.Testing
import Std.Hash as Hash
import Std.Encoding as Enc
import Std.String as Str
import Std.File as File
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Iface

func path(pkg: in String, a: in String): DefPath {
  topDefPath(pkg, a)
}

func decl(pkg: in String, name: in String, kind: in IfKind, vis: in IfVis): IfDecl {
  IfDecl(path = path(pkg, name), kind = kind, vis = vis, detail = IfDNone)
}

func declWith(pkg: in String, name: in String, kind: in IfKind, detail: in IfDetail): IfDecl {
  IfDecl(path = path(pkg, name), kind = kind, vis = IfPublic, detail = detail)
}

func header(pkg: in String): IfHeader {
  val against: List[IfBuiltAgainst] = newList()
  against.add(IfBuiltAgainst(pkg = "Std.Core", version = "0.1.0", hash = "aa11"))
  against.add(IfBuiltAgainst(pkg = "Std.Collections", version = "0.1.0", hash = "bb22"))
  val anns: List[String] = newList()
  anns.add("pure")
  val targets: List[String] = newList()
  targets.add("jvm")
  targets.add("dotnet")
  IfHeader(
    formatVersion = ifaceFormatVersion,
    pkg = pkg,
    builtAgainst = against,
    verification = IfProofRequired,
    consumerAnnotations = anns,
    targets = targets
  )
}

func sample(): Iface {
  val decls: List[IfDecl] = newList()
  decls.add(decl("Shapes", "area", IfKFunc, IfPublic))
  decls.add(decl("Shapes", "Shape", IfKUnion, IfPublic))
  decls.add(
    IfDecl(
      path = memberDefPath(path("Shapes", "Shape"), "Circle"),
      kind = IfKUnionCase,
      vis = IfPublic,
      detail = IfDNone
    )
  )
  decls.add(decl("Shapes", "helper", IfKFunc, IfPrivate))
  decls.add(decl("Shapes", "Id", IfKDistinct, IfInternal))
  val re: List[String] = newList()
  re.add("Std.Json")
  re.add("Std.Collections")
  Iface(header = header("Shapes"), decls = decls, reexports = re)
}

func bytesOf(xs: in List[Int]): slice[Byte] {
  val buf: List[Byte] = newList()
  for x in xs {
    buf.add(x.toByte())
  }
  buf.toArray()
}

func enc(i: in Iface, it: in DefPathInterner): slice[Byte] {
  match encodeIface(i, it) {
    case Ok(b) -> b
    case Err(e) -> {
      assertTrue(false, "encode: " + e)
      bytesOf(newList())
    }
  }
}

func decodeErr(bytes: in slice[Byte]): String {
  match decodeIface(bytes, newDefPathInterner()) {
    case Ok(_) -> ""
    case Err(e) -> e
  }
}

func readUOf(xs: in List[Int]): Int {
  val r = newIfaceReader(bytesOf(xs))
  readU(r)
}

func encU(n: in Int): List[Int] {
  val w = newIfaceWriter()
  putU(w, n)
  val buf: List[Int] = newList()
  for b in w.buf {
    buf.add(b.toInt().and(255))
  }
  buf
}

test "LEB128 integers use the fewest bytes and round trip" {
  assertEqualInt(encU(0).count, 1, "0")
  assertEqualInt(encU(127).count, 1, "127")
  assertEqualInt(encU(128).count, 2, "128")
  assertEqualInt(encU(16383).count, 2, "16383")
  assertEqualInt(encU(16384).count, 3, "16384")
  assertEqualInt(encU(2147483647).count, 5, "Int max")
  val cases: List[Int] = newList()
  cases.add(0)
  cases.add(1)
  cases.add(127)
  cases.add(128)
  cases.add(300)
  cases.add(16384)
  cases.add(2097152)
  cases.add(2147483647)
  for n in cases {
    assertEqualInt(readUOf(encU(n)), n, "round trip " + toString(n))
  }
}

test "a longer integer encoding than needed is not canonical" {
  val bad: List[Int] = newList()
  bad.add(128)
  bad.add(0)
  val r = newIfaceReader(bytesOf(bad))
  readU(r)
  assertTrue(r.failed, "0x80 0x00 is a padded zero")
}

test "an integer past Int range fails" {
  val big: List[Int] = newList()
  big.add(255)
  big.add(255)
  big.add(255)
  big.add(255)
  big.add(127)
  val r = newIfaceReader(bytesOf(big))
  readU(r)
  assertTrue(r.failed, "needs more than 31 bits")
}

test "strings are interned in order of first use" {
  val w = newIfaceWriter()
  putStr(w, "b")
  putStr(w, "a")
  putStr(w, "b")
  assertEqualInt(w.table.count, 2, "two distinct strings")
  assertEqual(w.table[0], "b", "first use first")
  assertEqual(w.table[1], "a", "second")
  assertEqualInt(w.buf.count, 3, "three references")
}

test "an interface round trips" {
  val bytes = enc(sample(), newDefPathInterner())
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Err(e) -> assertTrue(false, "decode: " + e)
    case Ok(back) -> {
      assertEqual(dumpIface(back, it), dumpIface(sample(), it), "the dump is unchanged")
      assertEqualInt(enc(back, it).length, bytes.length, "the bytes are unchanged")
      assertEqual(ifaceHash(enc(back, it)), ifaceHash(bytes), "the hash is unchanged")
    }
  }
}

func allKinds(): List[IfKind] {
  val ks: List[IfKind] = newList()
  ks.add(IfKFunc)
  ks.add(IfKMethod)
  ks.add(IfKVal)
  ks.add(IfKConst)
  ks.add(IfKRecord)
  ks.add(IfKExposedRecord)
  ks.add(IfKUnion)
  ks.add(IfKEnum)
  ks.add(IfKOpaque)
  ks.add(IfKProtected)
  ks.add(IfKDistinct)
  ks.add(IfKAlias)
  ks.add(IfKInterface)
  ks.add(IfKExternType)
  ks.add(IfKWire)
  ks.add(IfKScope)
  ks.add(IfKConfig)
  ks.add(IfKAspect)
  ks.add(IfKUnionCase)
  ks.add(IfKEnumCase)
  ks
}

test "every declaration kind and visibility round trips" {
  val decls: List[IfDecl] = newList()
  var n = 0
  for k in allKinds() {
    val vis = if n % 3 == 0 then IfPublic else if n % 3 == 1 then IfInternal else IfPrivate
    decls.add(decl("Kinds", "D" + toString(n), k, vis))
    n = n + 1
  }
  val iface = Iface(header = header("Kinds"), decls = decls, reexports = newList())
  val it = newDefPathInterner()
  match decodeIface(enc(iface, it), it) {
    case Err(e) -> assertTrue(false, "decode: " + e)
    case Ok(back) -> {
      assertEqualInt(back.decls.count, 20, "all twenty kinds")
      assertEqual(dumpIface(back, it), dumpIface(iface, it), "same dump")
    }
  }
  var c = 0
  for k in allKinds() {
    match ifKindOfCode(ifKindCode(k)) {
      case Some(back) -> assertEqual(ifKindName(back), ifKindName(k), "kind code " + toString(c))
      case None -> assertTrue(false, "kind code " + toString(c))
    }
    c = c + 1
  }
}

test "the bytes do not depend on collection order" {
  val a = sample()
  val rev: List[IfDecl] = newList()
  var i = a.decls.count - 1
  while i >= 0 {
    rev.add(a.decls[i])
    i = i - 1
  }
  val re: List[String] = newList()
  re.add("Std.Collections")
  re.add("Std.Json")
  val b = Iface(header = a.header, decls = rev, reexports = re)
  val it = newDefPathInterner()
  assertEqual(ifaceHash(enc(a, it)), ifaceHash(enc(b, it)), "same hash")
  assertEqual(dumpIface(a, it), dumpIface(b, it), "same dump")
}

test "encoding twice gives identical bytes" {
  val x = enc(sample(), newDefPathInterner())
  val y = enc(sample(), newDefPathInterner())
  assertEqual(Enc.encodeHex(x), Enc.encodeHex(y), "identical")
}

test "the hash is the SHA-256 of the canonical bytes" {
  val bytes = enc(sample(), newDefPathInterner())
  assertEqual(ifaceHash(bytes), Hash.sha256OfBytes(bytes).toLower(), "hash")
  assertEqualInt(ifaceHash(bytes).length, 64, "64 hex digits")
}

test "a different declaration changes the hash" {
  val a = sample()
  val decls: List[IfDecl] = newList()
  for d in a.decls {
    decls.add(d)
  }
  decls.add(decl("Shapes", "extra", IfKVal, IfPublic))
  val b = Iface(header = a.header, decls = decls, reexports = a.reexports)
  val it = newDefPathInterner()
  assertFalse(ifaceHash(enc(a, it)) == ifaceHash(enc(b, it)), "hash differs")
}

test "the dump is canonical text" {
  val expected = "interface Shapes (format 23)\n" + "verification: @proof_required\n" + "targets: dotnet, jvm\n" +
    "verifier: none\n" +
    "compiler:  (unknown build)\n" +
    "features: \n" +
    "defines: \n" +
    "annotations: pure\n" +
    "reexports: Std.Collections, Std.Json\n" +
    "version: 0.0.0\n" +
    "imports: \n" +
    "whole imports: \n" +
    "selected imports: \n" +
    "built against (2):\n" +
    "  Std.Collections 0.1.0 bb22\n" +
    "  Std.Core 0.1.0 aa11\n" +
    "declarations (5):\n" +
    "  internal distinct Shapes::Id\n" +
    "      attrs #0\n" +
    "  pub union Shapes::Shape\n" +
    "      attrs #0\n" +
    "  pub union case Shapes::Shape::Circle\n" +
    "      attrs #0\n" +
    "  pub func Shapes::area\n" +
    "      attrs #0\n" +
    "  private func Shapes::helper\n" +
    "      attrs #0\n" +
    "linkage (0 table(s)):\n"
  assertEqual(dumpIface(sample(), newDefPathInterner()), expected, "golden dump")
}

test "the imports of a package round trip, sorted, and are not written before format 16 (D1572)" {
  val all: List[String] = newList()
  all.add("Std.Core")
  all.add("Lib.Shapes")
  val whole: List[String] = newList()
  whole.add("Std.Core")
  val selected: List[String] = newList()
  selected.add("Lib.Shapes::Shape")
  val i = sample().copy(imports = all, wholeImports = whole, selectedImports = selected)
  match decodeIface(enc(i, newDefPathInterner()), newDefPathInterner()) {
    case Err(e) -> assertTrue(false, e)
    case Ok(back) -> {
      assertEqualInt(back.imports.count, 2, "both imports")
      assertEqual(back.imports[0], "Lib.Shapes", "sorted")
      assertEqual(back.wholeImports[0], "Std.Core", "whole")
      assertEqual(back.selectedImports[0], "Lib.Shapes::Shape", "selected")
    }
  }
  val v15 = i.copy(header = i.header.copy(formatVersion = 15))
  match decodeIface(enc(v15, newDefPathInterner()), newDefPathInterner()) {
    case Err(e) -> assertTrue(false, e)
    case Ok(back) -> assertEqualInt(back.imports.count, 0, "format 15 records none")
  }
}

test "the package version round trips, is not written before format 16, and may not be empty (D1573)" {
  val i = sample().copy(header = sample().header.copy(packageVersion = "3.7.2-rc.1"))
  match decodeIface(enc(i, newDefPathInterner()), newDefPathInterner()) {
    case Err(e) -> assertTrue(false, e)
    case Ok(back) -> assertEqual(back.header.packageVersion, "3.7.2-rc.1", "round trip")
  }
  assertTrue(Str.contains(dumpIface(i, newDefPathInterner()), "version: 3.7.2-rc.1"), "dumped")
  val v15 = i.copy(header = i.header.copy(formatVersion = 15))
  match decodeIface(enc(v15, newDefPathInterner()), newDefPathInterner()) {
    case Err(e) -> assertTrue(false, e)
    case Ok(back) -> assertEqual(back.header.packageVersion, "0.0.0", "format 15 records none")
  }
  val empty = sample().copy(header = sample().header.copy(packageVersion = ""))
  assertTrue(
    Str.contains(decodeErr(enc(empty, newDefPathInterner())), "version is empty"),
    "an empty version is malformed"
  )
}

test "a declaration's stability round trips and is not written before format 16 (D1573)" {
  val base = sample()
  val decls: List[IfDecl] = newList()
  for d in base.decls {
    decls.add(d.copy(attrs = noAttrs(0).copy(stability = "experimental")))
  }
  val i = base.copy(decls = decls)
  match decodeIface(enc(i, newDefPathInterner()), newDefPathInterner()) {
    case Err(e) -> assertTrue(false, e)
    case Ok(back) -> assertEqual(back.decls[0].attrs.stability, "experimental", "round trip")
  }
  val v15 = i.copy(header = i.header.copy(formatVersion = 15))
  match decodeIface(enc(v15, newDefPathInterner()), newDefPathInterner()) {
    case Err(e) -> assertTrue(false, e)
    case Ok(back) -> assertEqual(back.decls[0].attrs.stability, "", "format 15 records none")
  }
}

test "malformed files are rejected" {
  val good = enc(sample(), newDefPathInterner())
  assertTrue(decodeErr(bytesOf(newList())).length > 0, "empty")
  val badMagic: List[Int] = newList()
  badMagic.add(88)
  badMagic.add(89)
  badMagic.add(82)
  badMagic.add(73)
  badMagic.add(1)
  badMagic.add(0)
  assertTrue(decodeErr(bytesOf(badMagic)).length > 0, "bad magic")
  val badVersion: List[Int] = newList()
  badVersion.add(76)
  badVersion.add(89)
  badVersion.add(82)
  badVersion.add(73)
  badVersion.add(99)
  badVersion.add(0)
  assertTrue(decodeErr(bytesOf(badVersion)).length > 0, "version 99")
  val cut: List[Byte] = newList()
  var i = 0
  while i < good.length - 3 {
    cut.add(good[i])
    i = i + 1
  }
  assertTrue(decodeErr(cut.toArray()).length > 0, "truncated")
  val extra: List[Byte] = newList()
  var j = 0
  while j < good.length {
    extra.add(good[j])
    j = j + 1
  }
  extra.add(0.toByte())
  assertTrue(decodeErr(extra.toArray()).length > 0, "trailing byte")
}

test "a corrupt count cannot make the reader loop" {
  val huge: List[Int] = newList()
  huge.add(76)
  huge.add(89)
  huge.add(82)
  huge.add(73)
  huge.add(1)
  huge.add(255)
  huge.add(255)
  huge.add(255)
  huge.add(255)
  huge.add(7)
  assertTrue(decodeErr(bytesOf(huge)).length > 0, "a table count past the data")
}

test "decoding rejects declarations out of canonical order" {
  val a = sample()
  val w = newIfaceWriter()
  putStr(w, "Shapes")
  putU(w, 0)
  putU(w, ifVerifCode(IfRuntimeChecked))
  putU(w, 0)
  putU(w, 0)
  putU(w, 0)
  putU(w, 2)
  putStr(w, "Shapes")
  putU(w, 1)
  putStr(w, "b")
  putU(w, ifKindCode(IfKFunc))
  putU(w, ifVisCode(IfPublic))
  putStr(w, "Shapes")
  putU(w, 1)
  putStr(w, "a")
  putU(w, ifKindCode(IfKFunc))
  putU(w, ifVisCode(IfPublic))
  assertTrue(decodeErr(finishIface(w)).length > 0, "b before a")
}

// ── Types and declaration detail (D324) ──────────────────────────────────────
func named(it: in DefPathInterner, pkg: in String, name: in String): Ty {
  TNamed(sym = internDefPath(it, typeDefPath(pkg, name)), args = newList())
}

func owner(it: in DefPathInterner, pkg: in String, name: in String): SymbolId {
  internDefPath(it, typeDefPath(pkg, name))
}

func oneDecl(detail: in IfDetail): Iface {
  val decls: List[IfDecl] = newList()
  decls.add(declWith("T", "X", IfKFunc, detail))
  Iface(header = header("T"), decls = decls, reexports = newList())
}

func roundTrip(iface: in Iface, it: in DefPathInterner): String {
  match encodeIface(iface, it) {
    case Err(e) -> "encode: " + e
    case Ok(bytes) -> {
      val other = newDefPathInterner()
      match decodeIface(bytes, other) {
        case Err(e) -> "decode: " + e
        case Ok(back) -> {
          val a = dumpIface(iface, it)
          val b = dumpIface(back, other)
          if a == b then "" else "dump differs:\n" + a + "\nvs\n" + b
        }
      }
    }
  }
}

func valueOf(ty: in Ty): IfDetail {
  IfDValue(ty = ty, mutable = false, value = None)
}

func tyCases(it: in DefPathInterner): List[Ty] {
  val ts: List[Ty] = newList()
  ts.add(TPrim(kind = TPInt))
  ts.add(TPrim(kind = TPUnit))
  val elems: List[Ty] = newList()
  elems.add(TPrim(kind = TPString))
  elems.add(named(it, "Shapes", "Shape"))
  ts.add(TTuple(elems = elems))
  ts.add(TNullable(inner = TPrim(kind = TPBool)))
  val ps: List[TParamTy] = newList()
  ps.add(TParamTy(mode = TMIn, ty = TPrim(kind = TPInt)))
  ps.add(TParamTy(mode = TMOut, ty = TPrim(kind = TPString)))
  ps.add(TParamTy(mode = TMInout, ty = TPrim(kind = TPDouble)))
  ts.add(TFunc(params = ps, ret = TNever, isAsync = true))
  ts.add(TArray(len = ALKnown(n = 3), element = TPrim(kind = TPByte)))
  ts.add(TArray(len = ALParam(owner = owner(it, "T", "Buf"), index = 1), element = TPrim(kind = TPChar)))
  ts.add(TArray(len = ALUnsized, element = TPrim(kind = TPLong)))
  ts.add(TSlice(element = TPrim(kind = TPFloat)))
  val args: List[Ty] = newList()
  args.add(TPrim(kind = TPInt))
  args.add(TLen(n = 4))
  ts.add(TNamed(sym = owner(it, "Std.Core", "Result"), args = args))
  ts.add(TNamed(sym = SymbolId(id = -2), args = newList()))
  ts.add(TParam(owner = owner(it, "T", "Box"), index = 0))
  ts.add(tySelfOf(owner(it, "T", "Show")))
  ts.add(
    TRefined(
      underlying = TPrim(kind = TPInt),
      lo = Some(value = -5i64),
      hi = Some(value = 150i64),
      hiInclusive = true,
      loF = None,
      hiF = None
    )
  )
  ts.add(
    TRefined(
      underlying = TPrim(kind = TPLong),
      lo = None,
      hi = Some(value = -9223372036854775807i64),
      hiInclusive = false,
      loF = None,
      hiF = None
    )
  )
  ts.add(
    TRefined(
      underlying = TPrim(kind = TPDouble),
      lo = None,
      hi = None,
      hiInclusive = true,
      loF = Some(value = -0.5),
      hiF = Some(value = 1.5)
    )
  )
  ts.add(
    TRefined(
      underlying = TPrim(kind = TPFloat),
      lo = None,
      hi = None,
      hiInclusive = false,
      loF = Some(value = 0.0),
      hiF = None
    )
  )
  ts.add(TLen(n = 0))
  ts.add(TNever)
  ts.add(TException)
  ts.add(TExtern(host = HostTypeRef(name = "System.Math", args = newList())))
  ts.add(TExtern(host = HostTypeRef(name = "java.util.ArrayList", args = args)))
  ts.add(TPrim(kind = TPUInt))
  ts.add(TPrim(kind = TPULong))
  ts.add(TPrim(kind = TPNat))
  ts
}

test "every form of Ty round trips through another interner" {
  val it = newDefPathInterner()
  var n = 0
  for t in tyCases(it) {
    assertEqual(roundTrip(oneDecl(valueOf(t)), it), "", "type case " + toString(n))
    n = n + 1
  }
  assertEqualInt(n, 25, "all type cases ran")
}

test "types are written by DefPath, so ids need not match between compilations" {
  val a = newDefPathInterner()
  internDefPath(a, typeDefPath("Other", "Pad"))
  val ta = named(a, "Shapes", "Shape")
  val b = newDefPathInterner()
  val tb = named(b, "Shapes", "Shape")
  val ia = enc(oneDecl(valueOf(ta)), a)
  val ib = enc(oneDecl(valueOf(tb)), b)
  assertEqual(ifaceHash(ia), ifaceHash(ib), "same hash though the ids differ")
}

test "a function's signature, generic parameters and flags round trip" {
  val it = newDefPathInterner()
  val bounds: List[Ty] = newList()
  bounds.add(named(it, "Std.Core", "Ordered"))
  val tps: List[TTypeParam] = newList()
  tps.add(TTypeParam(name = "T", bounds = bounds, valueTy = None))
  tps.add(TTypeParam(name = "N", bounds = newList(), valueTy = Some(value = TPrim(kind = TPInt))))
  val ps: List[IfParam] = newList()
  ps.add(
    IfParam(
      name = "xs",
      mode = TMIn,
      ty = TSlice(element = TParam(owner = owner(it, "T", "X"), index = 0)),
      hasDefault = false
    )
  )
  ps.add(IfParam(name = "limit", mode = TMIn, ty = TPrim(kind = TPInt), hasDefault = true))
  ps.add(IfParam(name = "sink", mode = TMOut, ty = TPrim(kind = TPString), hasDefault = false))
  val d = IfDFunc(
    typeParams = tps,
    params = ps,
    ret = TNullable(inner = TPrim(kind = TPInt)),
    isAsync = true,
    isAxiom = true,
    isPure = true,
    isGenerator = false
  )
  assertEqual(roundTrip(oneDecl(d), it), "", "function")
  val line = dumpIface(oneDecl(d), it)
  assertTrue(
    line.contains(
      "[T: Std.Core::Ordered, N: value Int](xs: in slice[param T::X#0], limit: in Int = <default>, sink: out String): Int? async @axiom @pure"
    ),
    "dump line: " + line
  )
}

test "an async generator keeps its generator flag through the codec and the dump" {
  val it = newDefPathInterner()
  val d = IfDFunc(
    typeParams = newList(),
    params = newList(),
    ret = TPrim(kind = TPInt),
    isAsync = true,
    isAxiom = false,
    isPure = false,
    isGenerator = true
  )
  assertEqual(roundTrip(oneDecl(d), it), "", "generator")
  val line = dumpIface(oneDecl(d), it)
  assertTrue(line.contains("(): Int async generator"), "dump line: " + line)
}

test "records, cases, aliases, values and extern types round trip" {
  val it = newDefPathInterner()
  val fs: List[IfField] = newList()
  fs.add(IfField(name = "x", ty = TPrim(kind = TPDouble), mutable = false, hasDefault = false))
  fs.add(IfField(name = "label", ty = TPrim(kind = TPString), mutable = true, hasDefault = true))
  assertEqual(roundTrip(oneDecl(IfDRecord(typeParams = newList(), fields = fs)), it), "", "record")
  assertEqual(roundTrip(oneDecl(IfDCase(fields = fs)), it), "", "case with payload")
  assertEqual(roundTrip(oneDecl(IfDCase(fields = newList())), it), "", "case without payload")
  val tps: List[TTypeParam] = newList()
  tps.add(TTypeParam(name = "T", bounds = newList(), valueTy = None))
  assertEqual(roundTrip(oneDecl(IfDType(typeParams = tps)), it), "", "union")
  assertEqual(
    roundTrip(
      oneDecl(
        IfDAlias(
          typeParams = newList(),
          underlying = TRefined(
            underlying = TPrim(kind = TPInt),
            lo = Some(value = 0i64),
            hi = Some(value = 150i64),
            hiInclusive = true,
            loF = None,
            hiF = None
          )
        )
      ),
      it
    ),
    "",
    "range subtype"
  )
  assertEqual(roundTrip(oneDecl(IfDExtern(typeParams = newList(), host = "System.Math")), it), "", "extern")
  assertEqual(roundTrip(oneDecl(IfDNone), it), "", "none")
}

func litValue(l: in TLit): IfDetail {
  IfDValue(ty = TPrim(kind = TPInt), mutable = false, value = Some(value = l))
}

test "constant values of every literal form round trip exactly" {
  val it = newDefPathInterner()
  assertEqual(roundTrip(oneDecl(litValue(TLInt(value = -9223372036854775807i64))), it), "", "int")
  assertEqual(roundTrip(oneDecl(litValue(TLInt(value = 9223372036854775807i64))), it), "", "int max")
  assertEqual(roundTrip(oneDecl(litValue(TLFloat(value = 0.1))), it), "", "float")
  assertEqual(roundTrip(oneDecl(litValue(TLFloat(value = -2.5e300))), it), "", "float big")
  assertEqual(roundTrip(oneDecl(litValue(TLChar(codepoint = 128512))), it), "", "char")
  assertEqual(roundTrip(oneDecl(litValue(TLString(text = "héllo"))), it), "", "string")
  assertEqual(roundTrip(oneDecl(litValue(TLBool(value = true))), it), "", "bool")
  assertEqual(roundTrip(oneDecl(litValue(TLUnit)), it), "", "unit")
  assertEqual(roundTrip(oneDecl(IfDValue(ty = TPrim(kind = TPInt), mutable = true, value = None)), it), "", "var")
}

test "a type naming a declaration with no DefPath cannot be encoded" {
  val it = newDefPathInterner()
  val fresh = freshSymbolId(it)
  match encodeIface(oneDecl(valueOf(TNamed(sym = fresh, args = newList()))), it) {
    case Ok(_) -> assertTrue(false, "should not encode")
    case Err(e) -> assertTrue(e.contains("no DefPath"), "error: " + e)
  }
}

test "types nested past the limit are rejected" {
  val it = newDefPathInterner()
  var t: Ty = TPrim(kind = TPInt)
  var i = 0
  while i < 250 {
    t = TNullable(inner = t)
    i = i + 1
  }
  val bytes = enc(oneDecl(valueOf(t)), it)
  assertTrue(decodeErr(bytes).contains("nesting"), "deep type")
}

test "the golden dump shows types and detail" {
  val it = newDefPathInterner()
  val fs: List[IfField] = newList()
  fs.add(IfField(name = "radius", ty = TPrim(kind = TPDouble), mutable = false, hasDefault = false))
  val ps: List[IfParam] = newList()
  ps.add(IfParam(name = "s", mode = TMIn, ty = named(it, "Shapes", "Shape"), hasDefault = false))
  val decls: List[IfDecl] = newList()
  decls.add(
    IfDecl(
      path = memberDefPath(path("Shapes", "Shape"), "Circle"),
      kind = IfKUnionCase,
      vis = IfPublic,
      detail = IfDCase(fields = fs)
    )
  )
  decls.add(declWith("Shapes", "Shape", IfKUnion, IfDType(typeParams = newList())))
  decls.add(
    declWith(
      "Shapes",
      "area",
      IfKFunc,
      IfDFunc(
        typeParams = newList(),
        params = ps,
        ret = TPrim(kind = TPDouble),
        isAsync = false,
        isAxiom = false,
        isPure = true,
        isGenerator = false
      )
    )
  )
  decls.add(
    declWith(
      "Shapes",
      "Max",
      IfKConst,
      IfDValue(ty = TPrim(kind = TPInt), mutable = false, value = Some(value = TLInt(value = 100i64)))
    )
  )
  val iface = Iface(header = header("Shapes"), decls = decls, reexports = newList())
  val text = dumpIface(iface, it)
  assertTrue(text.contains("  pub const Shapes::Max: Int = 100\n"), text)
  assertTrue(text.contains("  pub union Shapes::Shape\n"), text)
  assertTrue(text.contains("  pub union case Shapes::Shape::Circle(radius: Double)\n"), text)
  assertTrue(text.contains("  pub func Shapes::area(s: in Shapes::Shape): Double @pure\n"), text)
}

func node(ty: in Ty, kind: in TExprKind): TExpr {
  TExpr(id = NodeId(id = 0), ty = ty, span = noSourceSpan(), kind = kind)
}

func intLit(n: in Long): TExpr {
  node(TPrim(kind = TPInt), XLit(lit = TLInt(value = n)))
}

func defaultsFn(it: in DefPathInterner, dflts: in List[Option[TExpr]]): IfDetail {
  val ps: List[IfParam] = newList()
  var i = 0
  for d in dflts {
    ps.add(IfParam(name = "p" + toString(i), mode = TMIn, ty = TPrim(kind = TPInt), hasDefault = isSome(d), dflt = d))
    i = i + 1
  }
  IfDFunc(
    typeParams = newList(),
    params = ps,
    ret = TPrim(kind = TPUnit),
    isAsync = false,
    isAxiom = false,
    isPure = false,
    isGenerator = false
  )
}

func intTypeArgs(): List[Ty] {
  val xs: List[Ty] = newList()
  xs.add(TPrim(kind = TPInt))
  xs
}

test "parameter defaults of every carried kind round trip through another interner" {
  val it = newDefPathInterner()
  val listTy = TNamed(sym = owner(it, "Std.Collections", "List"), args = newList())
  val callee = internDefPath(it, typeDefPath("T", "make"))
  val args: List[TArg] = newList()
  args.add(TArgIn(value = intLit(2i64)))
  val targs: List[Ty] = newList()
  targs.add(TPrim(kind = TPString))
  val fields: List[TExpr] = newList()
  fields.add(intLit(1i64))
  val elems: List[TExpr] = newList()
  elems.add(intLit(4i64))
  elems.add(node(TPrim(kind = TPString), XLit(lit = TLString(text = "a"))))
  val host = HostMemberRef(
    owner = HostTypeRef(name = "System.Math", args = newList()),
    name = "Max",
    kind = HMMethod,
    isStatic = true,
    params = newList(),
    ret = TPrim(kind = TPInt),
    typeArgs = intTypeArgs()
  )
  val dflts: List[Option[TExpr]] = newList()
  dflts.add(Some(value = intLit(3i64)))
  dflts.add(Some(value = node(listTy, XCall(callee = Direct(sym = callee, typeArgs = targs), args = args))))
  dflts.add(Some(value = node(TPrim(kind = TPInt), XConstruct(sym = callee, fields = fields))))
  dflts.add(Some(value = node(TTuple(elems = newList()), XTuple(elems = elems))))
  dflts.add(Some(value = node(TPrim(kind = TPLong), XConvert(kind = CvWiden(to = TPLong), inner = intLit(5i64)))))
  dflts.add(Some(value = node(TPrim(kind = TPInt), XCall(callee = Extern(member = host), args = newList()))))
  dflts.add(
    Some(
      value = node(TPrim(kind = TPString), XCall(callee = Intrinsic(op = IoBuiltin(name = "toString")), args = args))
    )
  )
  dflts.add(Some(value = node(listTy, XListLit(elems = newList()))))
  dflts.add(Some(value = node(TPrim(kind = TPInt), XGlobal(sym = callee, typeArgs = newList()))))
  dflts.add(None)
  assertEqual(roundTrip(oneDecl(defaultsFn(it, dflts)), it), "", "defaults")
  val line = dumpIface(oneDecl(defaultsFn(it, dflts)), it)
  assertTrue(line.contains("p0: in Int = {3 : Int}"), "a literal default: " + line)
  assertTrue(line.contains("call T::make[String]({2 : Int})"), "a call default: " + line)
  assertFalse(line.contains("p9: in Int ="), "no default: " + line)
}

test "a default outside the carried kinds is not offered to the producer, though the codec records every kind (D1175)" {
  val it = newDefPathInterner()
  val x = intLit(1i64)
  val lam = node(TPrim(kind = TPInt), XAwait(inner = x))
  assertFalse(defaultCarriable(lam), "an await is not carried")
  assertTrue(defaultCarriable(x), "a literal is")
  val dflts: List[Option[TExpr]] = newList()
  dflts.add(Some(value = lam))
  match encodeIface(oneDecl(defaultsFn(it, dflts)), it) {
    case Err(e) -> assertTrue(false, "the codec records an await: " + e)
    case Ok(bytes) -> match decodeIface(bytes, newDefPathInterner()) {
      case Ok(_) -> ()
      case Err(e2) -> assertTrue(false, "it reads back: " + e2)
    }
  }
}

test "a default is found by the function's key and the parameter's name, before and after a round trip" {
  val it = newDefPathInterner()
  val dflts: List[Option[TExpr]] = newList()
  dflts.add(Some(value = intLit(3i64)))
  dflts.add(None)
  val iface = oneDecl(defaultsFn(it, dflts))
  assertTrue(isSome(paramDefaultOf(iface, "T::X", "p0")), "built: p0 has a default")
  assertFalse(isSome(paramDefaultOf(iface, "T::X", "p1")), "built: p1 has none")
  assertFalse(isSome(paramDefaultOf(iface, "T::X", "nope")), "built: no such parameter")
  assertFalse(isSome(paramDefaultOf(iface, "T::Y", "p0")), "built: no such function")
  match encodeIface(iface, it) {
    case Err(e) -> assertTrue(false, e)
    case Ok(bytes) -> {
      val other = newDefPathInterner()
      match decodeIface(bytes, other) {
        case Err(e) -> assertTrue(false, e)
        case Ok(back) -> match paramDefaultOf(back, "T::X", "p0") {
          case Some(d) -> assertEqual(exprText(other, d), "{3 : Int}", "decoded default")
          case None -> assertTrue(false, "decoded: p0 has a default")
        }
      }
    }
  }
}

test "the declarations a default names, and a record field's default, survive a round trip in the reader's numbering" {
  val it = newDefPathInterner()
  val callee = internDefPath(it, typeDefPath("Other", "make"))
  val ps: List[TParamTy] = newList()
  ps.add(TParamTy(mode = TMIn, ty = TPrim(kind = TPInt)))
  val entry = TSymEntry(
    sym = callee,
    kind = TSkFunc,
    typeParamCount = 0,
    sig = Some(value = TSig(typeParamCount = 0, params = ps, ret = TPrim(kind = TPString), isAsync = false)),
    fields = newList(),
    ty = None,
    mutable = false
  )
  val rec = TSymEntry(
    sym = internDefPath(it, typeDefPath("Other", "Box")),
    kind = TSkType,
    typeParamCount = 0,
    sig = None,
    fields = [TFieldSig(name = "v", ty = TPrim(kind = TPInt), mutable = true)],
    ty = None,
    mutable = false
  )
  val args: List[TArg] = newList()
  args.add(TArgIn(value = intLit(1i64)))
  val call = node(TPrim(kind = TPString), XCall(callee = Direct(sym = callee, typeArgs = newList()), args = args))
  val fnParams: List[IfParam] = newList()
  fnParams.add(
    IfParam(
      name = "p0",
      mode = TMIn,
      ty = TPrim(kind = TPString),
      hasDefault = true,
      dflt = Some(value = call),
      dfltEntries = [entry, rec]
    )
  )
  val fn = IfDFunc(
    typeParams = newList(),
    params = fnParams,
    ret = TPrim(kind = TPUnit),
    isAsync = false,
    isAxiom = false,
    isPure = false,
    isGenerator = false
  )
  val fields: List[IfField] = newList()
  fields.add(
    IfField(
      name = "label",
      ty = TPrim(kind = TPString),
      mutable = false,
      hasDefault = true,
      dflt = Some(value = call),
      dfltEntries = [entry]
    )
  )
  val decls: List[IfDecl] = newList()
  decls.add(declWith("T", "X", IfKFunc, fn))
  decls.add(declWith("T", "Rec", IfKRecord, IfDRecord(typeParams = newList(), fields = fields)))
  val iface = Iface(header = header("T"), decls = decls, reexports = newList())
  match encodeIface(iface, it) {
    case Err(e) -> assertTrue(false, e)
    case Ok(bytes) -> {
      val other = newDefPathInterner()
      val _ = internDefPath(other, typeDefPath("Unrelated", "first"))
      match decodeIface(bytes, other) {
        case Err(e) -> assertTrue(false, e)
        case Ok(back) -> {
          match paramDefaultWithEntries(back, "T::X", "p0") {
            case Some(d) -> {
              assertEqual(toString(d.entries.count), "2", "the parameter default's declarations")
              match defPathKeyOf(other, d.entries[0].sym) {
                case Some(k) -> assertEqual(k, "Other::make", "the callee is numbered by the reader")
                case None -> assertTrue(false, "the callee has a key")
              }
              assertTrue(isSome(d.entries[0].sig), "the callee's signature is carried")
              assertEqual(toString(d.entries[1].fields.count), "1", "the record entry's fields")
            }
            case None -> assertTrue(false, "decoded: p0 has a default")
          }
          match fieldDefaultOf(back, "T::Rec", "label") {
            case Some(d) -> assertEqual(toString(d.entries.count), "1", "the field default's declarations")
            case None -> assertTrue(false, "decoded: the field has a default")
          }
          assertFalse(isSome(fieldDefaultOf(back, "T::Rec", "nope")), "no such field")
        }
      }
    }
  }
}

func localNode(id: in Int): TExpr {
  node(TPrim(kind = TPInt), XLocal(local = LocalId(id = id)))
}

func geZero(id: in Int): TExpr {
  val args: List[TArg] = newList()
  args.add(TArgIn(value = localNode(id)))
  args.add(TArgIn(value = intLit(0i64)))
  node(TPrim(kind = TPBool), XCall(callee = Intrinsic(op = IoGte), args = args))
}

func oneParamFn(): IfDetail {
  val ps: List[IfParam] = newList()
  ps.add(IfParam(name = "x", mode = TMIn, ty = TPrim(kind = TPInt), hasDefault = false))
  IfDFunc(
    typeParams = newList(),
    params = ps,
    ret = TPrim(kind = TPInt),
    isAsync = false,
    isAxiom = false,
    isPure = false,
    isGenerator = false
  )
}

/// The subjects the carried default `p0` of `bytes` records: the conversion's and the assigned place's.
func decodedSubjects(bytes: in slice[Byte]): (String, String) {
  val other = newDefPathInterner()
  match decodeIface(bytes, other) {
    case Err(e) -> (e, e)
    case Ok(back) -> match paramDefaultOf(back, "T::X", "p0") {
      case None -> ("no default", "no default")
      case Some(d) -> match d.kind {
        case XAssign(place, _, value) -> {
          val conv = match value.kind {
            case XConvert(k, _) -> match k {
              case CvRangeCheck(subject) -> match subject {
                case Some(s) -> s
                case None -> "none"
              }
              case _ -> "another conversion"
            }
            case _ -> "no conversion"
          };
          (conv, match place.rangeSubject { case Some(s) -> s; case None -> "none" })
        }
        case _ -> ("no assignment", "no assignment")
      }
    }
  }
}

test "the name of a range-checked position round trips at format 23 and is not written before it (D1734)" {
  val it = newDefPathInterner()
  val target = internDefPath(it, typeDefPath("T", "level"))
  val check = node(
    TPrim(kind = TPInt),
    XConvert(kind = CvRangeCheck(subject = Some(value = "Slot field i")), inner = intLit(2i64))
  )
  val place = TPlace(
    ty = TPrim(kind = TPInt),
    kind = PlGlobal(sym = target),
    rangeSubject = Some(value = "Dial field level")
  )
  val dflts: List[Option[TExpr]] = newList()
  dflts.add(Some(value = node(TPrim(kind = TPUnit), XAssign(place = place, op = AkAdd, value = check))))
  val iface = oneDecl(defaultsFn(it, dflts))
  val (conv, assigned) = decodedSubjects(enc(iface, it))
  assertEqual(conv, "Slot field i", "the conversion's subject")
  assertEqual(assigned, "Dial field level", "the place's subject")
  val older = iface.copy(header = iface.header.copy(formatVersion = 21))
  val (oldConv, oldAssigned) = decodedSubjects(enc(older, it))
  assertEqual(oldConv, "none", "format 21 names nothing on a conversion")
  assertEqual(oldAssigned, "none", "nor on a place")
}

func contractIface(builderId: in Int): Iface {
  val pre: List[IfClause] = newList()
  pre.add(IfClause(expr = geZero(builderId), text = "x >= 0"))
  val post: List[IfClause] = newList()
  post.add(IfClause(expr = node(TPrim(kind = TPBool), XLit(lit = TLBool(value = true))), text = "true"))
  val locals: List[Int] = newList()
  locals.add(builderId)
  val c = IfContracts(
    paramLocals = locals,
    pre = pre,
    post = post,
    complete = true,
    postComplete = true,
    entries = newList()
  )
  val d = declWith("Contracts", "f", IfKFunc, oneParamFn()).copy(
    level = IfProofRequired,
    proof = IfPProven(verifier = "v1", goalHash = "ab12"),
    contracts = Some(value = c)
  )
  val decls: List[IfDecl] = newList()
  decls.add(d)
  Iface(header = header("Contracts"), decls = decls, reexports = newList())
}

test "a function's level, proof status and contract clauses round trip (D1180)" {
  val it = newDefPathInterner()
  val i = contractIface(7)
  val bytes = enc(i, it)
  val other = newDefPathInterner()
  match decodeIface(bytes, other) {
    case Err(e) -> assertTrue(false, e)
    case Ok(back) -> {
      assertEqual(dumpIface(back, other), dumpIface(i, it), "the dump is unchanged by the round trip")
      val d = back.decls[0]
      assertTrue(d.level == IfProofRequired, "the level")
      match d.proof {
        case IfPProven(v, h) -> {
          assertEqual(v, "v1", "the verifier")
          assertEqual(h, "ab12", "the goal hash")
        }
        case _ -> assertTrue(false, "proven")
      }
      match d.contracts {
        case Some(c) -> {
          assertEqualInt(c.pre.count, 1, "one precondition")
          assertEqualInt(c.post.count, 1, "one postcondition")
          assertTrue(c.complete, "complete")
          assertEqualInt(c.paramLocals[0], 0, "a decoded parameter is its position")
        }
        case None -> assertTrue(false, "a contract")
      }
    }
  }
}

test "the bytes of a contract do not depend on the numbering of the builder's locals" {
  val a = enc(contractIface(7), newDefPathInterner())
  val b = enc(contractIface(901), newDefPathInterner())
  assertEqual(toString(a.length), toString(b.length), "same length")
  var same = true
  var k = 0
  while k < a.length {
    if a[k] != b[k] {
      same = false
    }
    k = k + 1
  }
  assertTrue(same, "same bytes")
}

test "a clause that reads a local that is not a parameter fails the write rather than being dropped" {
  val i = contractIface(7)
  val d = i.decls[0]
  val c = match d.contracts { case Some(x) -> x; case None -> return }
  val bad = c.copy(paramLocals = newList())
  val decls: List[IfDecl] = newList()
  decls.add(d.copy(contracts = Some(value = bad)))
  val j = Iface(header = i.header, decls = decls, reexports = newList())
  match encodeIface(j, newDefPathInterner()) {
    case Ok(_) -> assertTrue(false, "the write should fail")
    case Err(e) -> assertTrue(e.contains("neither a parameter nor a quantifier"), e)
  }
}

test "the features and defines of a build round trip, sorted, and are not written before format 17 (D1655)" {
  val features: List[String] = newList()
  features.add("zip")
  features.add("tls")
  val defines: List[String] = newList()
  defines.add("region=eu")
  val i = sample().copy(header = sample().header.copy(features = features, defines = defines))
  match decodeIface(enc(i, newDefPathInterner()), newDefPathInterner()) {
    case Err(e) -> assertTrue(false, e)
    case Ok(back) -> {
      assertEqualInt(back.header.features.count, 2, "both features")
      assertEqual(back.header.features[0], "tls", "sorted")
      assertEqual(back.header.defines[0], "region=eu", "define")
    }
  }
  val older = i.copy(header = i.header.copy(formatVersion = 16))
  match decodeIface(enc(older, newDefPathInterner()), newDefPathInterner()) {
    case Err(e) -> assertTrue(false, e)
    case Ok(back) -> {
      assertEqualInt(back.header.features.count, 0, "format 16 records no features")
      assertEqualInt(back.header.defines.count, 0, "format 16 records no defines")
    }
  }
}

test "format versions 8 to 23 are read, 7 and 24 are not" {
  val it = newDefPathInterner()
  val i = contractIface(3)
  val v8 = Iface(header = i.header.copy(formatVersion = 8), decls = i.decls, reexports = newList())
  val bytes = enc(v8, it)
  match decodeIface(bytes, newDefPathInterner()) {
    case Ok(back) -> {
      assertTrue(back.decls[0].contracts == None, "no contract in version 8")
      assertTrue(back.decls[0].level == IfRuntimeChecked, "runtime-checked in version 8")
    }
    case Err(e) -> assertTrue(false, e)
  }
  val v7 = Iface(header = i.header.copy(formatVersion = 7), decls = i.decls, reexports = newList())
  match encodeIface(v7, it) {
    case Ok(_) -> assertTrue(false, "version 7 is not written")
    case Err(_) -> ()
  }
  val v24 = Iface(header = i.header.copy(formatVersion = 24), decls = i.decls, reexports = newList())
  match encodeIface(v24, it) {
    case Ok(_) -> assertTrue(false, "version 24 is not written")
    case Err(_) -> ()
  }
}

test "a named re-export round trips at format 21, and a format 20 interface's package re-export still reads (D1686)" {
  val it = newDefPathInterner()
  val i = contractIface(3)
  val named: List[String] = newList()
  named.add("Money::Amount")
  match decodeIface(enc(Iface(header = i.header, decls = i.decls, reexports = named), it), newDefPathInterner()) {
    case Ok(back) -> assertEqual(Str.join(",", back.reexports.toArray()), "Money::Amount", "named entry")
    case Err(e) -> assertTrue(false, e)
  }
  val whole: List[String] = newList()
  whole.add("Money")
  val previous = Iface(header = i.header.copy(formatVersion = 20), decls = i.decls, reexports = whole)
  match decodeIface(enc(previous, it), newDefPathInterner()) {
    case Ok(back) -> {
      assertEqual(toString(back.header.formatVersion), "20", "format")
      assertEqual(Str.join(",", back.reexports.toArray()), "Money", "package entry")
    }
    case Err(e) -> assertTrue(false, e)
  }
}

test "an interface newer than this compiler's format is rejected by its version" {
  val bytes = enc(contractIface(3), newDefPathInterner())
  val newer: List[Byte] = newList()
  var i = 0
  while i < bytes.length {
    newer.add(if i == 4 { 24.toByte() } else { bytes[i] })
    i = i + 1
  }
  match decodeIface(newer.toArray(), newDefPathInterner()) {
    case Ok(_) -> assertTrue(false, "format 24 is not read")
    case Err(e) -> assertTrue(Str.contains(e, "unsupported interface format version 24"), e)
  }
}

func invariantIface(builderId: in Int): Iface {
  val clauses: List[IfClause] = newList()
  clauses.add(IfClause(expr = geZero(builderId), text = "self >= 0"))
  val inv = IfInvariants(selfLocal = builderId, clauses = clauses, complete = true, entries = newList())
  val d = declWith("Inv", "Box", IfKOpaque, IfDType(typeParams = newList())).copy(invariants = Some(value = inv))
  val decls: List[IfDecl] = newList()
  decls.add(d)
  Iface(header = header("Inv").copy(verifier = "lyric-verifier/1"), decls = decls, reexports = newList())
}

test "the verifier version and a type's invariants round trip at format 11 (D1187, D1217)" {
  val it = newDefPathInterner()
  val i = invariantIface(5)
  val other = newDefPathInterner()
  match decodeIface(enc(i, it), other) {
    case Err(e) -> assertTrue(false, e)
    case Ok(back) -> {
      assertEqual(back.header.verifier, "lyric-verifier/1", "the verifier version")
      assertEqual(dumpIface(back, other), dumpIface(i, it), "the dump is unchanged by the round trip")
      match back.decls[0].invariants {
        case Some(v) -> {
          assertEqualInt(v.clauses.count, 1, "one clause")
          assertTrue(v.complete, "complete")
          assertEqualInt(v.selfLocal, 0, "a decoded value is slot 0")
        }
        case None -> assertTrue(false, "invariants")
      }
    }
  }
}

test "the bytes of an invariant do not depend on the numbering of the builder's locals (D1217)" {
  val a = enc(invariantIface(5), newDefPathInterner())
  val b = enc(invariantIface(731), newDefPathInterner())
  assertEqualInt(a.length, b.length, "same length")
  var same = true
  var k = 0
  while k < a.length {
    if a[k] != b[k] {
      same = false
    }
    k = k + 1
  }
  assertTrue(same, "same bytes")
}

test "an artifact older than 11 has no verifier version and unknown invariants" {
  val it = newDefPathInterner()
  val i11 = invariantIface(5)
  val i10 = Iface(header = i11.header.copy(formatVersion = 10, verifier = ""), decls = i11.decls, reexports = newList())
  match decodeIface(enc(i10, it), newDefPathInterner()) {
    case Ok(back) -> {
      assertEqual(back.header.verifier, "", "no verifier version")
      assertTrue(back.decls[0].invariants == None, "invariants are unknown, not absent")
    }
    case Err(e) -> assertTrue(false, e)
  }
}

test "attributes round trip at format 10 and read as not carried from format 9 (D1171)" {
  val a = noAttrs(3).copy(
    isRef = true,
    sendable = true,
    isIo = true,
    inBody = true,
    isEntry = true,
    derives = ["Equatable", "Hashable"],
    externTarget = "Math.Max",
    externHint = "static",
    declName = "Dictionary",
    clrQuoted = true,
    arityAppended = true,
    symbol = "c_sym"
  )
  val d = declWith("Q", "f", IfKFunc, oneParamFn()).copy(attrs = a)
  val decls: List[IfDecl] = newList()
  decls.add(d)
  val i10 = Iface(header = header("Q"), decls = decls, reexports = newList())
  val it = newDefPathInterner()
  match decodeIface(enc(i10, it), newDefPathInterner()) {
    case Ok(back) -> {
      val b = back.decls[0].attrs
      assertTrue(b.carried, "carried")
      assertEqual(toString(b.position), "3", "position")
      assertTrue(
        b.isRef and b.sendable and b.isIo and b.inBody and b.isEntry and b.clrQuoted and b.arityAppended and not b.isForeign,
        "flags"
      )
      assertEqual(joinStrings(b.derives), "Equatable,Hashable", "derives")
      assertEqual(
        b.externTarget + "/" + b.externHint + "/" + b.declName + "/" + b.symbol,
        "Math.Max/static/Dictionary/c_sym",
        "strings"
      )
    }
    case Err(e) -> assertTrue(false, e)
  }
  val i9 = Iface(header = i10.header.copy(formatVersion = 9), decls = decls, reexports = newList())
  match decodeIface(enc(i9, it), newDefPathInterner()) {
    case Ok(back) -> assertFalse(back.decls[0].attrs.carried, "format 9 attributes are not carried")
    case Err(e) -> assertTrue(false, e)
  }
}

func joinStrings(xs: in List[String]): String {
  var s = ""
  var k = 0
  while k < xs.count {
    if k > 0 {
      s = s + ","
    }
    s = s + xs[k]
    k = k + 1
  }
  s
}

test "an impl declaration round trips with its interface and target (D1171)" {
  val it = newDefPathInterner()
  val showSym = internDefPath(it, path("Q", "Show"))
  val pointSym = internDefPath(it, path("Q", "Point"))
  val d = declWith(
    "Q",
    "Point",
    IfKImpl,
    IfDImpl(
      typeParams = newList(),
      iface = TNamed(sym = showSym, args = newList()),
      target = TNamed(sym = pointSym, args = newList())
    )
  )
  val decls: List[IfDecl] = newList()
  decls.add(d)
  val i = Iface(header = header("Q"), decls = decls, reexports = newList())
  val other = newDefPathInterner()
  match decodeIface(enc(i, it), other) {
    case Ok(back) -> {
      assertTrue(ifKindCode(back.decls[0].kind) == ifKindCode(IfKImpl), "kind")
      assertTrue(dumpIface(back, other).contains("impl Q::Point"), "dump")
    }
    case Err(e) -> assertTrue(false, e)
  }
}

test "a quantifier's binders are numbered after the parameters, in the order written" {
  val intTy = TPrim(kind = TPInt)
  val boolTy = TPrim(kind = TPBool)
  val bi = LocalDecl(id = LocalId(id = 40), name = "i", ty = intTy, mutable = false)
  val bj = LocalDecl(id = LocalId(id = 41), name = "j", ty = intTy, mutable = false)
  val inner = node(boolTy, XExists(binders = [bj], whereExpr = None, body = geZero(41)))
  val outer = node(boolTy, XForall(binders = [bi], whereExpr = Some(value = geZero(40)), body = inner))
  val pre: List[IfClause] = newList()
  pre.add(IfClause(expr = outer, text = "forall i where i >= 0 { exists j { j >= 0 } }"))
  val locals: List[Int] = newList()
  locals.add(7)
  val c = IfContracts(
    paramLocals = locals,
    pre = pre,
    post = newList(),
    complete = true,
    postComplete = true,
    entries = newList()
  )
  val d = declWith("Q", "f", IfKFunc, oneParamFn()).copy(contracts = Some(value = c))
  val decls: List[IfDecl] = newList()
  decls.add(d)
  val i = Iface(header = header("Q"), decls = decls, reexports = newList())
  val it = newDefPathInterner()
  val bytes = enc(i, it)
  val other = newDefPathInterner()
  match decodeIface(bytes, other) {
    case Err(e) -> assertTrue(false, e)
    case Ok(back) -> {
      assertEqual(dumpIface(back, other), dumpIface(i, it), "the quantified clause round trips")
      match back.decls[0].contracts {
        case Some(bc) -> match bc.pre[0].expr.kind {
          case XForall(bs, wh, body) -> {
            assertEqualInt(bs[0].id.id, 1, "the first binder follows the one parameter")
            match body.kind {
              case XExists(inner2, _, _) -> assertEqualInt(inner2[0].id.id, 2, "the nested binder is the next slot")
              case _ -> assertTrue(false, "an exists")
            }
          }
          case _ -> assertTrue(false, "a forall")
        }
        case None -> assertTrue(false, "a contract")
      }
    }
  }
}

func linkIface(): Iface {
  val decls: List[IfDecl] = newList()
  decls.add(
    declWith("L", "Box", IfKRecord, IfDRecord(typeParams = newList(), fields = newList())).copy(
      attrs = noAttrs(1).copy(layoutSensitive = true)
    )
  )
  decls.add(
    declWith(
      "L",
      "f",
      IfKFunc,
      IfDFunc(
        typeParams = newList(),
        params = newList(),
        ret = TPrim(kind = TPInt),
        isAsync = false,
        isAxiom = false,
        isPure = false,
        isGenerator = false
      )
    )
  )
  val dotnet: List[IfLink] = newList()
  dotnet.add(IfLink(key = "L::f()", kind = IfLkFunc, owner = "L.L", name = "f", shape = "() -> Int"))
  dotnet.add(IfLink(key = "L::Box", kind = IfLkType, owner = "L.Box", name = "", shape = ""))
  dotnet.add(
    IfLink(
      key = "L::Box[UInt]",
      kind = IfLkInstance,
      owner = "L.Box[UInt]",
      name = "",
      shape = "v:UInt",
      flags = ifLinkInstance + ifLinkLayoutSensitive
    )
  )
  val jvm: List[IfLink] = newList()
  jvm.add(IfLink(key = "L::f()", kind = IfLkFunc, owner = "L/L", name = "f", shape = "()I"))
  jvm.add(
    IfLink(
      key = "L::Box[UInt]",
      kind = IfLkInstance,
      owner = "L/Box_UInt",
      name = "",
      shape = "v:I;",
      flags = ifLinkInstance + ifLinkLayoutSensitive
    )
  )
  val tables: List[IfLinkTable] = newList()
  tables.add(IfLinkTable(target = "jvm", entries = jvm))
  tables.add(IfLinkTable(target = "dotnet", entries = dotnet))
  Iface(header = header("L"), decls = decls, reexports = newList(), linkage = tables)
}

test "the linkage tables and the layout-sensitive bit round trip at format 13 (D1544)" {
  val it = newDefPathInterner()
  val i = linkIface()
  assertEqual(roundTrip(i, it), "", "round trip")
  match decodeIface(enc(i, it), newDefPathInterner()) {
    case Ok(back) -> {
      assertEqual(toString(back.linkage.count), "2", "two tables")
      assertEqual(back.linkage[0].target, "dotnet", "tables are in target order")
      assertEqual(toString(back.linkage[0].entries.count), "3", "three dotnet entries")
      var sensitive = 0
      for d in back.decls {
        if d.attrs.layoutSensitive {
          sensitive = sensitive + 1
        }
      }
      assertEqual(toString(sensitive), "1", "the generic record is layout-sensitive")
      match lookupLink(back, "dotnet", IfLkInstance, "L::Box[UInt]") {
        case Some(e) -> {
          assertEqual(e.owner, "L.Box[UInt]", "the instance type's owner")
          assertEqual(e.shape, "v:UInt", "the instance type's fields")
        }
        case None -> assertTrue(false, "the instance entry is found")
      }
      assertTrue(not isSome(lookupLink(back, "native", IfLkFunc, "L::f()")), "no native table")
      assertTrue(not isSome(lookupLink(back, "dotnet", IfLkType, "L::f()")), "a key is found by its kind")
    }
    case Err(e) -> assertTrue(false, e)
  }
}

test "the bytes of the linkage do not depend on the order it was built in (D1544)" {
  val it = newDefPathInterner()
  val a = linkIface()
  val reversedTables: List[IfLinkTable] = newList()
  var ti = a.linkage.count - 1
  while ti >= 0 {
    val t = a.linkage[ti]
    val rev: List[IfLink] = newList()
    var k = t.entries.count - 1
    while k >= 0 {
      rev.add(t.entries[k])
      k = k - 1
    }
    reversedTables.add(IfLinkTable(target = t.target, entries = rev))
    ti = ti - 1
  }
  val b = Iface(header = a.header, decls = a.decls, reexports = a.reexports, linkage = reversedTables)
  assertEqual(ifaceHash(enc(a, it)), ifaceHash(enc(b, it)), "same hash")
  assertEqual(dumpIface(a, it), dumpIface(b, it), "same dump")
}

test "a format 12 interface has no linkage and reads the layout-sensitive bit as off (D1544)" {
  val it = newDefPathInterner()
  val i = linkIface()
  val v12 = Iface(
    header = i.header.copy(formatVersion = 12),
    decls = i.decls,
    reexports = i.reexports,
    linkage = i.linkage
  )
  match decodeIface(enc(v12, it), newDefPathInterner()) {
    case Ok(back) -> {
      assertEqual(toString(back.linkage.count), "0", "version 12 records no linkage")
      for d in back.decls {
        assertTrue(not d.attrs.layoutSensitive, "version 12 has no layout-sensitive bit")
      }
    }
    case Err(e) -> assertTrue(false, e)
  }
}

test "restoredInstanceGaps names an instance of a restored package its table does not record (D1553)" {
  val it = newDefPathInterner()
  val ifaces: Map[String, slice[Byte]] = newMap()
  ifaces.add("L", enc(linkIface(), it))
  val keys: List[String] = newList()
  keys.add("L::Box[UInt]")
  keys.add("L::Box[Char]")
  keys.add("Other::Box[UInt]")
  val gaps = restoredInstanceGaps("dotnet", keys, ifaces)
  assertEqual(toString(gaps.count), "1", "one gap: " + joinStrings(gaps))
  assertEqual(gaps[0], "L::Box[Char]", "the unrecorded instance")
  assertEqual(
    toString(restoredInstanceGaps("native", keys, ifaces).count),
    "0",
    "a package with no table for the target is not held to it"
  )
  assertTrue(isSome(restoredInstanceKeys(enc(linkIface(), it), "dotnet")), "the dotnet table is read")
  assertTrue(not isSome(restoredInstanceKeys(enc(linkIface(), it), "native")), "no native table")
}

test "restoredSensitiveKeys names the types a restored interface marks layout-sensitive (D1553)" {
  val it = newDefPathInterner()
  val ifaces: Map[String, slice[Byte]] = newMap()
  ifaces.add("L", enc(linkIface(), it))
  val keys = restoredSensitiveKeys(ifaces)
  assertEqual(toString(keys.count), "1", "one sensitive type: " + joinStrings(keys))
  assertEqual(keys[0], "L::Box", "the generic record")
}

test "withLinkTable replaces the table of its target and adds a new one (D1544)" {
  val i = linkIface()
  val replaced = withLinkTable(i, IfLinkTable(target = "jvm", entries = newList()))
  assertEqual(toString(replaced.linkage.count), "2", "still two tables")
  assertTrue(not isSome(lookupLink(replaced, "jvm", IfLkFunc, "L::f()")), "the jvm table was replaced")
  assertTrue(isSome(lookupLink(replaced, "dotnet", IfLkFunc, "L::f()")), "the dotnet table is kept")
  val added = withLinkTable(i, IfLinkTable(target = "native", entries = newList()))
  assertEqual(toString(added.linkage.count), "3", "a third table")
}

test "restoredInstanceGaps reads the jvm table (D1553)" {
  val it = newDefPathInterner()
  val ifaces: Map[String, slice[Byte]] = newMap()
  ifaces.add("L", enc(linkIface(), it))
  val keys: List[String] = newList()
  keys.add("L::Box[UInt]")
  keys.add("L::Box[Char]")
  val gaps = restoredInstanceGaps("jvm", keys, ifaces)
  assertEqual(toString(gaps.count), "1", "one gap: " + joinStrings(gaps))
  assertEqual(gaps[0], "L::Box[Char]", "the unrecorded instance")
  match restoredInstanceKeys(enc(linkIface(), it), "jvm") {
    case Some(rows) -> assertEqual(joinStrings(rows), "L::Box[UInt]", "the jvm instance rows")
    case None -> assertTrue(false, "the jvm table is read")
  }
}

test "a member's emitted method name is matched whole, not by suffix (D1553)" {
  assertTrue(isMemberMethodName("__tir_3_App__Box_UInt___show", "App__Box_UInt___show"), "the member's own method")
  assertTrue(
    not isMemberMethodName("__tir_3_App__Box_UInt___tshow", "App__Box_UInt___show"),
    "a longer key ending in the same text"
  )
  assertTrue(
    not isMemberMethodName("__tir_3_x_App__Box_UInt___show", "App__Box_UInt___show"),
    "a prefix before the key"
  )
  assertTrue(not isMemberMethodName("__tir__App__Box_UInt___show", "App__Box_UInt___show"), "no ordinal")
  assertTrue(
    not isMemberMethodName("helper_3_App__Box_UInt___show", "App__Box_UInt___show"),
    "not an emitted instance method"
  )
}

test "a build's snapshot of restored interfaces is forgotten by the next build (D1553)" {
  val it = newDefPathInterner()
  resetRestoredInterfaces()
  snapshotRestoredInterface("L", enc(linkIface(), it))
  assertEqual(toString(restoredInterfaceSnapshot().count), "1", "the snapshot holds the registered interface")
  resetRestoredInterfaces()
  assertEqual(toString(restoredInterfaceSnapshot().count), "0", "a build with no restored interfaces starts empty")
}

test "a format 14 interface records the compiler build and verifies its self-hash (D1558)" {
  val it = newDefPathInterner()
  val i = linkIface()
  val stamped = Iface(
    header = i.header.copy(compilerBuild = "9.9.9", compilerBuildId = "abc123-dirty"),
    decls = i.decls,
    reexports = i.reexports,
    linkage = i.linkage
  )
  val bytes = enc(stamped, it)
  assertTrue(not isSome(ifaceSelfHashProblem(bytes)), "the written image verifies")
  match decodeIface(bytes, newDefPathInterner()) {
    case Ok(back) -> {
      assertEqual(back.header.compilerBuild, "9.9.9", "the compiler version")
      assertEqual(back.header.compilerBuildId, "abc123-dirty", "the build id")
    }
    case Err(e) -> assertTrue(false, e)
  }
  // One byte of the body changed: the image no longer matches its hash, and decoding says so.
  val tampered: List[Byte] = newList()
  var k = 0
  while k < bytes.length {
    if k == bytes.length - ifaceSelfHashLength - 1 {
      tampered.add((bytes[k].toInt() + 1).toByte())
    } else {
      tampered.add(bytes[k])
    }
    k = k + 1
  }
  val bad = tampered.toArray()
  assertTrue(isSome(ifaceSelfHashProblem(bad)), "the tampered image does not verify")
  match decodeIface(bad, newDefPathInterner()) {
    case Ok(_) -> assertTrue(false, "a tampered interface is not read")
    case Err(e) -> assertTrue(e.contains("I0013"), e)
  }
}

test "a format 13 interface has no self-hash and still reads (D1558)" {
  val it = newDefPathInterner()
  val i = linkIface()
  val v13 = Iface(
    header = i.header.copy(formatVersion = 13),
    decls = i.decls,
    reexports = i.reexports,
    linkage = i.linkage
  )
  val bytes = enc(v13, it)
  assertTrue(not isSome(ifaceSelfHashProblem(bytes)), "nothing to verify")
  match decodeIface(bytes, newDefPathInterner()) {
    case Ok(back) -> assertEqual(back.header.compilerBuild, "", "no compiler build")
    case Err(e) -> assertTrue(false, e)
  }
}

/// The interface the 0.7.16 seed wrote (format 7) for
/// `package SeedLib`, `pub record R { pub n: Int, pub xs: List[Int] = newList() }` and
/// `pub func count(n: Int, ys: List[Int] = newList()): Int`.
func seedInterfaceBytes(): slice[Byte] {
  var hex = ""
  hex = hex + "4c595249070907536565644c696206646f746e65740152016e0278732153797374656d2e436f6c6c656374696f6e732e"
  hex = hex + "47656e657269632e4c69737460311e5374642e436f6c6c656374696f6e73486f73743a3a6e65774c697374282914636f"
  hex = hex + "756e7428496e742c4c6973745b496e745d2902797300000000010100020001020402020002030002000000040c050100"
  hex = hex + "020001010c05010002020001060100020001010600010101000c05010701060100000000000107000201000203000002"
  hex = hex + "000008000c0501000201010c05010002020001060100020001010600010101000c050107010601000000000002000000"
  match Enc.tryDecodeHex(hex) {
    case Some(bytes) -> bytes
    case None -> {
      assertTrue(false, "the fixture is hex")
      val none: List[Byte] = newList()
      none.toArray()
    }
  }
}

test "an interface the 0.7.16 seed wrote (format 7) is not decoded, and still declares its format (D1565)" {
  assertTrue(declaredIfaceVersion(seedInterfaceBytes()) == Some(value = 7), "declared format")
  match decodeIface(seedInterfaceBytes(), newDefPathInterner()) {
    case Ok(_) -> assertTrue(false, "format 7 is not read")
    case Err(e) -> assertTrue(Str.contains(e, "unsupported interface format version 7"), e)
  }
}

test "the type-spelled keys of a format 17 interface are read as this format's keys (D1678)" {
  val decls: List[IfDecl] = newList()
  val detail = IfDFunc(
    typeParams = newList(),
    params = newList(),
    ret = TPrim(kind = TPInt),
    isAsync = false,
    isAxiom = false,
    isPure = false,
    isGenerator = false
  )
  decls.add(declWith("L", "f((Int,Int)->Unit,List[Int])", IfKFunc, detail))
  decls.add(
    declWith("L", "Box", IfKRecord, IfDRecord(typeParams = newList(), fields = newList())).copy(attrs = noAttrs(1))
  )
  decls.add(
    IfDecl(
      path = memberDefPath(path("L", "Box"), "same(Box,Option[Self])"),
      kind = IfKFunc,
      vis = IfPublic,
      detail = detail,
      attrs = noAttrs(2).copy(inBody = true)
    )
  )
  val entries: List[IfLink] = newList()
  entries.add(IfLink(key = "L::f(Int)", kind = IfLkFunc, owner = "L.L", name = "f", shape = "() -> Int"))
  val tables: List[IfLinkTable] = newList()
  tables.add(IfLinkTable(target = "dotnet", entries = entries))
  val prior = Iface(
    header = header("L").copy(formatVersion = 17),
    decls = decls,
    reexports = newList(),
    linkage = tables
  )
  val it = newDefPathInterner()
  match decodeIface(enc(prior, it), newDefPathInterner()) {
    case Err(e) -> assertTrue(false, e)
    case Ok(back) -> {
      val keys: List[String] = newList()
      var spellings = ""
      for d in back.decls {
        keys.add(defPathKey(d.path))
        for p in d.attrs.paramSpellings {
          spellings = spellings + "<" + p + ">"
        }
      }
      val all = Str.join(" ", keys.toArray())
      assertEqual(all, "L::Box L::Box::same(_,_) L::f(_,_)", "keys")
      assertEqual(spellings, "<Box><Option[Self]><(Int,Int)->Unit><List[Int]>", "the written parameter types")
      assertEqual(back.linkage[0].entries[0].key, "L::f(_)", "linkage key")
    }
  }
}

// The files under testdata/iface are the interfaces of testdata/iface/oldlib.l as written by the 0.7.19 release (format
// 16), the last format 17 compiler and this format 18.  An older one read through the key upgrade is the same as 18.
func checkOldLib(version: in Int): Unit {
  val path = "lyric-compiler/lyric/testdata/iface/oldlib-format" + toString(version) + ".lyri"
  val bytes = match File.readBytes(path) { case Ok(b) -> b; case Err(_) -> panic("cannot read " + path) }
  match decodeIface(bytes, newDefPathInterner()) {
    case Err(e) -> assertTrue(false, e)
    case Ok(back) -> {
      assertEqual(toString(back.header.formatVersion), toString(version), "format")
      val keys: List[String] = newList()
      for d in back.decls {
        var key = defPathKey(d.path)
        for p in d.attrs.paramSpellings {
          key = key + "<" + p + ">"
        }
        keys.add(key)
      }
      val expected = "OldLib::Box OldLib::Box::$impl(Shape) OldLib::Box::same(_,_,_)<Self><Box><Option[Self]> " +
        "OldLib::SelfService OldLib::SelfService::merge(_,_)<Self><SelfService> OldLib::Shape OldLib::Shape::area() " +
        "OldLib::Shape::larger(_)<Self> OldLib::apply(_)<(Int)->Int> OldLib::apply(_,_)<(Int,Int)->Int><Int> " +
        "OldLib::pick(_,_)<List[T]><Int>"
      assertEqual(Str.join(" ", keys.toArray()), expected, "declarations")
      val links: List[String] = newList()
      for t in back.linkage {
        for e in t.entries {
          links.add(e.key)
        }
      }
      assertEqual(Str.join(" ", links.toArray()), "OldLib::apply(_) OldLib::apply(_,_)", "linkage keys")
    }
  }
}

test "a checked-in format 16 interface is read through the key upgrade (D1678)" {
  checkOldLib(16)
}

test "a checked-in format 17 interface is read through the key upgrade (D1678)" {
  checkOldLib(17)
}

test "a checked-in format 18 interface of the same source reads as the upgraded ones do (D1678)" {
  checkOldLib(18)
}

test "only the type-spelled synthesised functions keep their keys through the upgrade (D1678)" {
  assertEqual(arityKey("P::__lyric_checked_Age(Age)"), "P::__lyric_checked_Age(Age)", "construction checker")
  assertEqual(arityKey("P::__lyric_eq_Box(Box,Box)"), "P::__lyric_eq_Box(Box,Box)", "record equality")
  assertEqual(arityKey("P::__lyric_mine(Int,Int)"), "P::__lyric_mine(_,_)", "a user's __lyric_ name")
  assertEqual(arityKey("P::Box::__lyric_str_Box(Box,Int)"), "P::Box::__lyric_str_Box(_,_)", "renderer")
}

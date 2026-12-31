//! iface_encode.l - encoding, decoding, canonical order and hash of a
//! `Lyric.Iface.Iface` (docs/70 §9.6).
//!
//! `encodeIface` writes the canonical form: declarations sorted by DefPath key,
//! and the string lists (re-exports, annotations, targets, built-against)
//! sorted, so the bytes do not depend on the order a producer happened to
//! collect them in.  `decodeIface` is its inverse and returns the canonical
//! order.  `ifaceHash` is the SHA-256 of the canonical bytes, the hash a
//! dependent records in its `builtAgainst`.
package Lyric.Iface

import Std.Core
import Std.Collections
import Std.Hash as Hash
import Std.String as Str
import Std.Sort as Sort
import Lyric.Symbols
import Lyric.Tir

func sortedStrings(xs: in List[String]): List[String] {
  val sorted = Sort.sort(xs.toArray(), { a, b -> Str.compare(a, b) })
  val buf: List[String] = newList()
  var i = 0
  while i < sorted.length {
    buf.add(sorted[i])
    i = i + 1
  }
  buf
}

func declKey(d: in IfDecl): String {
  defPathKey(d.path)
}

/// The canonical form of `i`: the order `encodeIface` writes and
/// `decodeIface` returns.
pub func canonicalIface(i: in Iface): Iface {
  val decls = Sort.sort(i.decls.toArray(), { a, b -> Str.compare(declKey(a), declKey(b)) })
  val outDecls: List[IfDecl] = newList()
  var k = 0
  while k < decls.length {
    outDecls.add(decls[k])
    k = k + 1
  }
  val against = Sort.sort(i.header.builtAgainst.toArray(), { a, b -> Str.compare(a.pkg, b.pkg) })
  val outAgainst: List[IfBuiltAgainst] = newList()
  var j = 0
  while j < against.length {
    outAgainst.add(against[j])
    j = j + 1
  }
  val tables = Sort.sort(i.linkage.toArray(), { a, b -> Str.compare(a.target, b.target) })
  val outTables: List[IfLinkTable] = newList()
  var t = 0
  while t < tables.length {
    val entries = Sort.sort(tables[t].entries.toArray(), { a, b -> Str.compare(linkSortKey(a), linkSortKey(b)) })
    val outEntries: List[IfLink] = newList()
    var e = 0
    while e < entries.length {
      outEntries.add(entries[e])
      e = e + 1
    }
    outTables.add(IfLinkTable(target = tables[t].target, entries = outEntries))
    t = t + 1
  }
  Iface(
    header = IfHeader(
      formatVersion = i.header.formatVersion,
      pkg = i.header.pkg,
      builtAgainst = outAgainst,
      verification = i.header.verification,
      consumerAnnotations = sortedStrings(i.header.consumerAnnotations),
      targets = sortedStrings(i.header.targets),
      verifier = i.header.verifier,
      compilerBuild = i.header.compilerBuild,
      compilerBuildId = i.header.compilerBuildId,
      features = sortedStrings(i.header.features),
      defines = sortedStrings(i.header.defines),
      packageVersion = i.header.packageVersion
    ),
    decls = outDecls,
    reexports = sortedStrings(i.reexports),
    linkage = outTables,
    imports = sortedStrings(i.imports),
    wholeImports = sortedStrings(i.wholeImports),
    selectedImports = sortedStrings(i.selectedImports)
  )
}

/// The order the entries of one table are written in: by key, then by kind (a key may name a type and its
/// constructor, or an instance and a member of it).
func linkSortKey(l: in IfLink): String {
  l.key + "\u{0001}" + toString(ifLinkKindCode(l.kind))
}

func sameBytes(a: in slice[Byte], b: in slice[Byte]): Bool {
  if a.length != b.length {
    return false
  }
  var i = 0
  while i < a.length {
    if a[i] != b[i] {
      return false
    }
    i = i + 1
  }
  true
}

func putStrList(w: in IfaceWriter, xs: in List[String]) {
  putU(w, xs.count)
  for s in xs {
    putStr(w, s)
  }
}

func putDefPath(w: in IfaceWriter, p: in DefPath) {
  putStr(w, p.pkg)
  putU(w, p.segments.count)
  for s in p.segments {
    putStr(w, s)
  }
}

/// A default is an expression of its own: the locals it declares (a lambda's parameters, a `match` arm's
/// bindings) are numbered from 0, so the bytes do not depend on what was written before it.
func putDefault(w: in IfaceWriter, it: in DefPathInterner, d: in TExpr) {
  for k in mapKeys(w.locals) {
    w.locals.remove(k)
  }
  w.nextSlot = 0
  putExpr(w, it, d)
}

/// Reads what `putDefault` wrote.
func readDefault(r: in IfaceReader, it: in DefPathInterner): TExpr {
  r.nextSlot = 0
  readExpr(r, it)
}

func putFields(w: in IfaceWriter, it: in DefPathInterner, fs: in List[IfField]) {
  putU(w, fs.count)
  for f in fs {
    putStr(w, f.name)
    putTy(w, it, f.ty)
    putBool(w, f.mutable)
    putBool(w, f.hasDefault)
    match f.dflt {
      case Some(d) -> {
        putBool(w, true)
        putDefault(w, it, d)
        putEntries(w, it, f.dfltEntries)
      }
      case None -> putBool(w, false)
    }
  }
}

func readFields(r: in IfaceReader, it: in DefPathInterner): List[IfField] {
  val n = readCount(r)
  val res: List[IfField] = newList()
  var k = 0
  while k < n and not r.failed {
    val name = readStr(r)
    val ty = readTy(r, it)
    val mutable = readBool(r)
    val hasDefault = readBool(r)
    var dflt: Option[TExpr] = None
    var es: List[TSymEntry] = newList()
    if readBool(r) {
      dflt = Some(value = readDefault(r, it))
      es = readEntries(r, it)
    }
    res.add(IfField(name = name, ty = ty, mutable = mutable, hasDefault = hasDefault, dflt = dflt, dfltEntries = es))
    k = k + 1
  }
  res
}

func putDetail(w: in IfaceWriter, it: in DefPathInterner, d: in IfDetail) {
  match d {
    case IfDNone -> putU(w, 0)
    case IfDFunc(tps, ps, ret, isAsync, isAxiom, isPure, isGenerator) -> {
      putU(w, 1)
      putTypeParams(w, it, tps)
      putU(w, ps.count)
      for p in ps {
        putStr(w, p.name)
        putU(w, modeCode(p.mode))
        putTy(w, it, p.ty)
        putBool(w, p.hasDefault)
        match p.dflt {
          case Some(d) -> {
            putBool(w, true)
            putDefault(w, it, d)
            putEntries(w, it, p.dfltEntries)
          }
          case None -> putBool(w, false)
        }
      }
      putTy(w, it, ret)
      putBool(w, isAsync)
      putBool(w, isAxiom)
      putBool(w, isPure)
      putBool(w, isGenerator)
    }
    case IfDRecord(tps, fs) -> {
      putU(w, 2)
      putTypeParams(w, it, tps)
      putFields(w, it, fs)
    }
    case IfDType(tps) -> {
      putU(w, 3)
      putTypeParams(w, it, tps)
    }
    case IfDAlias(tps, underlying) -> {
      putU(w, 4)
      putTypeParams(w, it, tps)
      putTy(w, it, underlying)
    }
    case IfDCase(fs) -> {
      putU(w, 5)
      putFields(w, it, fs)
    }
    case IfDValue(ty, mutable, value) -> {
      putU(w, 6)
      putTy(w, it, ty)
      putBool(w, mutable)
      match value {
        case None -> putBool(w, false)
        case Some(l) -> {
          putBool(w, true)
          putLit(w, l)
        }
      }
    }
    case IfDExtern(tps, host) -> {
      putU(w, 7)
      putTypeParams(w, it, tps)
      putStr(w, host)
    }
    case IfDTemplate(source, imports, localTypes, file, line) -> {
      putU(w, 9)
      putStr(w, source)
      putStrList(w, imports)
      putStrList(w, localTypes)
      putStr(w, file)
      putU(w, line)
    }
    case IfDImpl(tps, iface, target) -> {
      putU(w, 8)
      putTypeParams(w, it, tps)
      putTy(w, it, iface)
      putTy(w, it, target)
    }
  }
}

func readDetail(r: in IfaceReader, it: in DefPathInterner): IfDetail {
  val tag = readU(r)
  if r.failed {
    return IfDNone
  }
  match tag {
    case 0 -> IfDNone
    case 1 -> {
      val tps = readTypeParams(r, it)
      val n = readCount(r)
      val ps: List[IfParam] = newList()
      var k = 0
      while k < n and not r.failed {
        val name = readStr(r)
        val mc = readU(r)
        val ty = readTy(r, it)
        val hasDefault = readBool(r)
        var dflt: Option[TExpr] = None
        var des: List[TSymEntry] = newList()
        if readBool(r) {
          dflt = Some(value = readDefault(r, it))
          des = readEntries(r, it)
        }
        match modeOfCode(mc) {
          case Some(m) -> ps.add(
            IfParam(name = name, mode = m, ty = ty, hasDefault = hasDefault, dflt = dflt, dfltEntries = des)
          )
          case None -> readFail(r, "unknown parameter mode " + toString(mc))
        }
        k = k + 1
      }
      val ret = readTy(r, it)
      val isAsync = readBool(r)
      val isAxiom = readBool(r)
      val isPure = readBool(r)
      val isGenerator = readBool(r)
      IfDFunc(
        typeParams = tps,
        params = ps,
        ret = ret,
        isAsync = isAsync,
        isAxiom = isAxiom,
        isPure = isPure,
        isGenerator = isGenerator
      )
    }
    case 2 -> {
      val tps = readTypeParams(r, it)
      IfDRecord(typeParams = tps, fields = readFields(r, it))
    }
    case 3 -> IfDType(typeParams = readTypeParams(r, it))
    case 4 -> {
      val tps = readTypeParams(r, it)
      IfDAlias(typeParams = tps, underlying = readTy(r, it))
    }
    case 5 -> IfDCase(fields = readFields(r, it))
    case 6 -> {
      val ty = readTy(r, it)
      val mutable = readBool(r)
      val value = if readBool(r) then Some(value = readLit(r)) else None
      IfDValue(ty = ty, mutable = mutable, value = value)
    }
    case 7 -> {
      val tps = readTypeParams(r, it)
      IfDExtern(typeParams = tps, host = readStr(r))
    }
    case 8 -> {
      val tps = readTypeParams(r, it)
      val iface = readTy(r, it)
      IfDImpl(typeParams = tps, iface = iface, target = readTy(r, it))
    }
    case 9 -> {
      val source = readStr(r)
      val imports = readStrList(r)
      val localTypes = readStrList(r)
      val file = readStr(r)
      IfDTemplate(source = source, imports = imports, localTypes = localTypes, file = file, line = readU(r))
    }
    case _ -> {
      readFail(r, "unknown declaration detail tag " + toString(tag))
      IfDNone
    }
  }
}

// The bits of the attribute flags byte (docs/70 section 5): all eight are taken, so a ninth attribute needs a
// second byte and a format version.
val attrFlagRef: Int = 1

val attrFlagForeign: Int = 2

val attrFlagSendable: Int = 4

val attrFlagIo: Int = 8

val attrFlagInBody: Int = 16

val attrFlagClrQuoted: Int = 32

val attrFlagArityAppended: Int = 64

val attrFlagEntry: Int = 128

// Format 13 widens the flags past a byte: the variable-length integer holds the ninth attribute.
val attrFlagLayoutSensitive: Int = 256

func flagBit(on: in Bool, bit: in Int): Int {
  if on {
    bit
  } else {
    0
  }
}

func putAttrs(w: in IfaceWriter, a: in IfAttrs) {
  putU(w, a.position)
  putU(
    w,
    flagBit(a.isRef, attrFlagRef) + flagBit(a.isForeign, attrFlagForeign) + flagBit(a.sendable, attrFlagSendable) +
      flagBit(a.isIo, attrFlagIo) +
      flagBit(a.inBody, attrFlagInBody) +
      flagBit(a.clrQuoted, attrFlagClrQuoted) +
      flagBit(a.arityAppended, attrFlagArityAppended) +
      flagBit(a.isEntry, attrFlagEntry) +
      (if w.version >= 13 { flagBit(a.layoutSensitive, attrFlagLayoutSensitive) } else { 0 })
  )
  putStrList(w, a.derives)
  putStr(w, a.externTarget)
  putStr(w, a.externHint)
  putStr(w, a.declName)
  putStr(w, a.symbol)
  if w.version >= 15 {
    putStr(w, a.retSpelling)
  }
  if w.version >= 16 {
    putStr(w, a.stability)
  }
  if w.version >= 18 {
    putStrList(w, a.paramSpellings)
  }
}

func readAttrs(r: in IfaceReader): IfAttrs {
  if r.version < 10 {
    return notCarriedAttrs()
  }
  val position = readU(r)
  val flags = readU(r)
  val derives = readStrList(r)
  val externTarget = readStr(r)
  val externHint = readStr(r)
  val declName = readStr(r)
  val symbol = readStr(r)
  val retSpelling = if r.version >= 15 then readStr(r) else ""
  val stability = if r.version >= 16 then readStr(r) else ""
  val paramSpellings = if r.version >= 18 then readStrList(r) else newList()
  IfAttrs(
    carried = true,
    position = position,
    isRef = flags.and(attrFlagRef) != 0,
    isForeign = flags.and(attrFlagForeign) != 0,
    derives = derives,
    sendable = flags.and(attrFlagSendable) != 0,
    isIo = flags.and(attrFlagIo) != 0,
    inBody = flags.and(attrFlagInBody) != 0,
    isEntry = flags.and(attrFlagEntry) != 0,
    externTarget = externTarget,
    externHint = externHint,
    declName = declName,
    clrQuoted = flags.and(attrFlagClrQuoted) != 0,
    arityAppended = flags.and(attrFlagArityAppended) != 0,
    symbol = symbol,
    stability = stability,
    layoutSensitive = r.version >= 13 and flags.and(attrFlagLayoutSensitive) != 0,
    retSpelling = retSpelling,
    paramSpellings = paramSpellings
  )
}

/// A function's verification level, proof status and contract (format version 9); nothing for another kind.
func putFuncExtras(w: in IfaceWriter, it: in DefPathInterner, d: in IfDecl) {
  match d.detail {
    case IfDFunc(_, _, _, _, _, _, _) -> {
      putU(w, ifVerifCode(d.level))
      match d.proof {
        case IfPNone -> putU(w, 0)
        case IfPProven(verifier, goalHash) -> {
          putU(w, 1)
          putStr(w, verifier)
          putStr(w, goalHash)
        }
        case IfPAxiom -> putU(w, 2)
      }
      match d.contracts {
        case Some(c) -> {
          putBool(w, true)
          putContracts(w, it, c)
        }
        case None -> putBool(w, false)
      }
    }
    case _ -> ()
  }
}

/// Reads what `putFuncExtras` wrote for a declaration with `detail`: version 8 files have none.
func readFuncExtras(r: in IfaceReader, it: in DefPathInterner, detail: in IfDetail): IfDecl {
  val base = IfDecl(path = DefPath(pkg = "", segments = newList()), kind = IfKFunc, vis = IfPrivate, detail = detail)
  if r.version < 9 {
    return base
  }
  match detail {
    case IfDFunc(_, _, _, _, _, _, _) -> {
      val lc = readU(r)
      val level = match ifVerifOfCode(lc) {
        case Some(v) -> v
        case None -> {
          readFail(r, "unknown function verification level " + toString(lc))
          IfRuntimeChecked
        }
      }
      val pc = readU(r)
      var proof: IfProof = IfPNone
      if pc == 1 {
        val verifier = readStr(r)
        proof = IfPProven(verifier = verifier, goalHash = readStr(r))
      } else if pc == 2 {
        proof = IfPAxiom
      } else if pc != 0 {
        readFail(r, "unknown proof status " + toString(pc))
      }
      val contracts = if readBool(r) then Some(value = readContracts(r, it)) else None
      base.copy(level = level, proof = proof, contracts = contracts)
    }
    case _ -> base
  }
}

/// The canonical bytes of `i`, or the reason it cannot be written: a type
/// that names a declaration `it` has no DefPath for.
pub func encodeIface(i: in Iface, it: in DefPathInterner): Result[slice[Byte], String] {
  val c = canonicalIface(i)
  if c.header.formatVersion < ifaceMinFormatVersion or c.header.formatVersion > ifaceFormatVersion {
    return Err(error = "cannot write interface format version " + toString(c.header.formatVersion))
  }
  val w = newIfaceWriterAt(c.header.formatVersion)
  putStr(w, c.header.pkg)
  putU(w, c.header.builtAgainst.count)
  for b in c.header.builtAgainst {
    putStr(w, b.pkg)
    putStr(w, b.version)
    putStr(w, b.hash)
  }
  putU(w, ifVerifCode(c.header.verification))
  putStrList(w, c.header.consumerAnnotations)
  putStrList(w, c.header.targets)
  if w.version >= 11 {
    putStr(w, c.header.verifier)
  }
  if w.version >= 14 {
    putStr(w, c.header.compilerBuild)
    putStr(w, c.header.compilerBuildId)
  }
  putStrList(w, c.reexports)
  if w.version >= 16 {
    putStr(w, c.header.packageVersion)
    putStrList(w, c.imports)
    putStrList(w, c.wholeImports)
    putStrList(w, c.selectedImports)
  }
  if w.version >= 17 {
    putStrList(w, c.header.features)
    putStrList(w, c.header.defines)
  }
  putU(w, c.decls.count)
  for d in c.decls {
    putDefPath(w, d.path)
    putU(w, ifKindCode(d.kind))
    putU(w, ifVisCode(d.vis))
    putDetail(w, it, d.detail)
    // A version 8 image has no level, proof status or contract (deliberately: the format predates them), so an
    // interface written at 8 reads back with their defaults.
    if w.version >= 9 {
      putFuncExtras(w, it, d)
    }
    if w.version >= 10 {
      putAttrs(w, d.attrs)
      match d.body {
        case Some(b) -> {
          putBool(w, true)
          putBody(w, it, b)
        }
        case None -> putBool(w, false)
      }
    }
    if w.version >= 11 {
      match d.invariants {
        case Some(v) -> {
          putBool(w, true)
          putInvariants(w, it, v)
        }
        case None -> putBool(w, false)
      }
    }
  }
  if w.version >= 13 {
    putU(w, c.linkage.count)
    for t in c.linkage {
      putStr(w, t.target)
      putU(w, t.entries.count)
      for e in t.entries {
        putStr(w, e.key)
        putU(w, ifLinkKindCode(e.kind))
        putStr(w, e.owner)
        putStr(w, e.name)
        putStr(w, e.shape)
        putU(w, e.flags)
      }
    }
  }
  if w.err.length > 0 {
    Err(error = w.err)
  } else {
    Ok(value = finishIface(w))
  }
}

/// The interface hash of §9.6: SHA-256 of the canonical bytes, as lower-case hex.
pub func ifaceHash(bytes: in slice[Byte]): String {
  Str.toLower(Hash.sha256OfBytes(bytes))
}

func readStrList(r: in IfaceReader): List[String] {
  val n = readCount(r)
  val buf: List[String] = newList()
  var k = 0
  while k < n and not r.failed {
    buf.add(readStr(r))
    k = k + 1
  }
  buf
}

func readDefPath(r: in IfaceReader): DefPath {
  val pkg = readStr(r)
  val n = readCount(r)
  val segs: List[String] = newList()
  var k = 0
  while k < n and not r.failed {
    segs.add(readStr(r))
    k = k + 1
  }
  DefPath(pkg = pkg, segments = segs)
}

/// A declaration of a file older than `arityKeyVersion` under this compiler's key.  Its old key is also where such a
/// file records which of a member's parameters are `Self`.
func upgradeDeclKey(d: in IfDecl): IfDecl {
  val segs: List[String] = newList()
  for s in Str.split(arityKey(defPathKey(d.path)), "::") {
    segs.add(s)
  }
  segs.removeAt(0)
  val path = DefPath(pkg = d.path.pkg, segments = segs)
  val last = d.path.segments[d.path.segments.count - 1]
  val spelled = keyParamSpellings(last, keyParamsOpen(last))
  var writesSelf = false
  val selfs: List[String] = newList()
  for p in spelled {
    val isSelf = Str.contains(p, "Self")
    writesSelf = writesSelf or isSelf
    selfs.add(if isSelf then p else "")
  }
  if writesSelf and d.attrs.inBody and keyParamsOpen(last) != 0 {
    d.copy(path = path, attrs = d.attrs.copy(paramSpellings = selfs))
  } else {
    d.copy(path = path)
  }
}

/// Decodes `bytes`.  The error names the first problem and the byte it was
/// found at; a file whose body is followed by extra bytes, or whose lists are
/// not in canonical order, is rejected too, so one interface has one image.
pub func decodeIface(bytes: in slice[Byte], it: in DefPathInterner): Result[Iface, String] {
  val probe = newIfaceReader(bytes)
  readIfacePrelude(probe)
  if probe.failed or probe.version >= arityKeyVersion {
    return decodeIfaceAs(bytes, it, false)
  }
  // The canonical-form check compares bytes, so it runs on the keys as the file spells them.
  match decodeIfaceAs(bytes, newDefPathInterner(), false) {
    case Err(msg) -> Err(error = msg)
    case Ok(_) -> decodeIfaceAs(bytes, it, true)
  }
}

func decodeIfaceAs(bytes: in slice[Byte], it: in DefPathInterner, upgrade: in Bool): Result[Iface, String] {
  val r = newIfaceReader(bytes)
  r.upgradeKeys = upgrade
  readIfacePrelude(r)
  val pkg = readStr(r)
  val nAgainst = readCount(r)
  val against: List[IfBuiltAgainst] = newList()
  var a = 0
  while a < nAgainst and not r.failed {
    val p = readStr(r)
    val v = readStr(r)
    val h = readStr(r)
    against.add(IfBuiltAgainst(pkg = p, version = v, hash = h))
    a = a + 1
  }
  val verifCode = readU(r)
  val annotations = readStrList(r)
  val targets = readStrList(r)
  val verifier = if r.version >= 11 then readStr(r) else ""
  val compilerBuild = if r.version >= 14 then readStr(r) else ""
  val compilerBuildId = if r.version >= 14 then readStr(r) else ""
  val reexports = readStrList(r)
  val packageVersion = if r.version >= 16 then readStr(r) else "0.0.0"
  if r.version >= 16 and packageVersion.length == 0 {
    readFail(r, "the package version is empty")
  }
  val imports: List[String] = if r.version >= 16 then readStrList(r) else newList()
  val wholeImports: List[String] = if r.version >= 16 then readStrList(r) else newList()
  val selectedImports: List[String] = if r.version >= 16 then readStrList(r) else newList()
  val features: List[String] = if r.version >= 17 then readStrList(r) else newList()
  val defines: List[String] = if r.version >= 17 then readStrList(r) else newList()
  val nDecls = readCount(r)
  val decls: List[IfDecl] = newList()
  var d = 0
  while d < nDecls and not r.failed {
    val path = readDefPath(r)
    val kindCode = readU(r)
    val visCode = readU(r)
    val detail = readDetail(r, it)
    val extras0 = readFuncExtras(r, it, detail)
    val attrs = readAttrs(r)
    val body = if r.version >= 10 and readBool(r) then Some(value = readBody(r, it)) else None
    val invariants = if r.version >= 11 and readBool(r) then Some(value = readInvariants(r, it)) else None
    val extras = extras0.copy(attrs = attrs, body = body, invariants = invariants)
    if not r.failed {
      match ifKindOfCode(kindCode) {
        case None -> readFail(r, "unknown declaration kind " + toString(kindCode))
        case Some(kind) -> match ifVisOfCode(visCode) {
          case None -> readFail(r, "unknown visibility " + toString(visCode))
          case Some(vis) -> {
            val decl = extras.copy(path = path, kind = kind, vis = vis)
            decls.add(if upgrade then upgradeDeclKey(decl) else decl)
          }
        }
      }
    }
    d = d + 1
  }
  val linkage: List[IfLinkTable] = newList()
  if r.version >= 13 {
    val nTables = readCount(r)
    var tb = 0
    while tb < nTables and not r.failed {
      val target = readStr(r)
      val nEntries = readCount(r)
      val entries: List[IfLink] = newList()
      var en = 0
      while en < nEntries and not r.failed {
        val written = readStr(r)
        val key = if upgrade then arityKey(written) else written
        val kindCode = readU(r)
        val owner = readStr(r)
        val name = readStr(r)
        val shape = readStr(r)
        val flags = readU(r)
        match ifLinkKindOfCode(kindCode) {
          case Some(kind) -> entries.add(
            IfLink(key = key, kind = kind, owner = owner, name = name, shape = shape, flags = flags)
          )
          case None -> readFail(r, "unknown linkage kind " + toString(kindCode))
        }
        en = en + 1
      }
      linkage.add(IfLinkTable(target = target, entries = entries))
      tb = tb + 1
    }
  }
  if r.failed {
    return Err(error = r.err)
  }
  if not readAtEnd(r) {
    return Err(error = "trailing bytes after the interface body (at byte " + toString(r.pos) + ")")
  }
  match ifVerifOfCode(verifCode) {
    case None -> Err(error = "unknown verification level " + toString(verifCode))
    case Some(verification) -> {
      val iface = Iface(
        header = IfHeader(
          formatVersion = r.version,
          pkg = pkg,
          builtAgainst = against,
          verification = verification,
          consumerAnnotations = annotations,
          targets = targets,
          verifier = verifier,
          compilerBuild = compilerBuild,
          compilerBuildId = compilerBuildId,
          features = features,
          defines = defines,
          packageVersion = packageVersion
        ),
        decls = decls,
        reexports = reexports,
        linkage = linkage,
        imports = imports,
        wholeImports = wholeImports,
        selectedImports = selectedImports
      )
      if upgrade {
        return Ok(value = canonicalIface(iface))
      }
      match encodeIface(iface, it) {
        case Err(msg) -> Err(error = msg)
        case Ok(again) -> if not sameBytes(again, bytes) {
          Err(error = "the interface is not in canonical form")
        } else {
          Ok(value = iface)
        }
      }
    }
  }
}

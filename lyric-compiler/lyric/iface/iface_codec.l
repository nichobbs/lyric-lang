//! iface_codec.l - the canonical binary encoding of a package interface
//! (docs/70 §9.6): tagged records, LEB128 integers and one string table.
//!
//! Layout of an interface file:
//!
//!   magic       4 bytes, "LYRI"
//!   version     LEB128, the format version
//!   strings     LEB128 count, then each string as LEB128 byte length + UTF-8
//!   body        the records, referring to strings by table index
//!
//! The encoding is canonical: an integer uses the fewest bytes, the string
//! table lists strings in order of first use, and the encoder visits the
//! model in one fixed order, so one interface has exactly one byte image.  The
//! reader rejects anything else (a longer-than-needed integer, a string
//! table entry that is not UTF-8, bytes after the body), which is what lets
//! the bootstrap's reproducibility check compare interface bytes.
package Lyric.Iface

import Std.Core
import Std.Collections
import Std.Encoding as Enc
import Std.Hash as Hash
import Std.String as Str

/// The first four bytes of an interface file.
pub val ifaceMagic0: Int = 76

pub val ifaceMagic1: Int = 89

pub val ifaceMagic2: Int = 82

pub val ifaceMagic3: Int = 73

/// The format version this compiler writes.  Version 9 adds, for each function, its verification
/// level, proof status and contract clauses (docs/70 §9.2, §10.3, D1180).  Version 10 adds, for
/// each declaration, the attributes of `IfAttrs` (D1171).  Version 11 adds the verifier version the package
/// was proved with (`IfHeader.verifier`, D1187) and each type's `invariant:` clauses (`IfDecl.invariants`,
/// D1217).  Version 12 adds the floating bounds of a `Double` or `Float` range type (`TRefined.loF`/`hiF`, D1327).
/// Version 13 adds the per-target linkage tables (`Iface.linkage`, docs/70 §9.5) and the `layoutSensitive` attribute
/// (D1544).  Version 14 adds the compiler build that wrote the interface (`IfHeader.compilerBuild`) and a trailing self-hash of
/// every byte before it, which a reader verifies (D1558).  Version 15 records the field layout of every opaque type with a body,
/// the printed `pub` aspect, wire and config templates (`IfDTemplate`), and a member's written `Self` return type.
/// Version 16 records the package's imports, whole imports and selected names (`Iface.imports`, D1572).  Version 17 records
/// the features and defines the build was made with (`IfHeader.features` and `.defines`, D1655).
/// Version 18 keys a function by its name and parameter count rather than its parameter types (D1678).  Version 19
/// records the caller-side entry points of functions and interface methods with preconditions as hidden exports
/// (docs/70 §10.2, D1687); a library without them keeps the callee's own check.  Version 20 adds the conversion of a
/// `T?` to `Option[T]` to the expression encoding (`CvNullableToOption`, D1711).  Version 21 lets a re-export entry name one
/// declaration (`Package::name`, D1686); an older reader would take such an entry for a package, so it is not read there.
/// Version 22 encodes nothing new: it marks a `.NET` library as built for the current slice and generic interface method
/// ABI (D1696), which `Lyric.RestoredPackages.requiredDotnetInterfaceFormat` requires of a library.
/// Version 23 records the name a failed range check gives its position, on a `CvRangeCheck` conversion and on an
/// assignment's place (D1734); an older file names nothing.
pub val ifaceFormatVersion: Int = 23

/// The version the hashes that decide whether two builds present the same surface are written at, so a newer format
/// that adds build information does not make every older dependency look changed.  Raise it only with a change to what
/// a consumer compiles against.
pub val ifaceSurfaceVersion: Int = 16

/// The oldest version a reader decodes (docs/70 §12.2).  Version 8 has no per-function level, proof status or
/// contracts, and a function read from it is `@runtime_checked` with no recorded contract.  A newer version is never
/// read.  A library a build consumes needs `Lyric.RestoredPackages.requiredInterfaceFormat`.
pub val ifaceMinFormatVersion: Int = 8

/// Collects the body of an interface and the string table it refers to.
/// `err` is the first thing the model could not be encoded as (a type that
/// names a declaration with no DefPath); `encodeIface` returns it.
pub ref record IfaceWriter {
  buf: List[Byte]
  strings: Map[String, Int]
  table: List[String]
  var err: String
  /// The format version being written (`ifaceMinFormatVersion` to `ifaceFormatVersion`).
  version: Int = 0
  /// The slot each local of the contract clause being written has (`bindContractLocal`): parameters take
  /// their position and a quantifier binder the next free number, so the bytes do not depend on the
  /// builder's local numbering.
  locals: Map[Int, Int] = newMap()
  var nextSlot: Int = 0
}

pub func newIfaceWriter(): IfaceWriter {
  IfaceWriter(buf = newList(), strings = newMap(), table = newList(), err = "", version = ifaceFormatVersion)
}

/// A writer that writes format version `version`.
pub func newIfaceWriterAt(version: in Int): IfaceWriter {
  IfaceWriter(buf = newList(), strings = newMap(), table = newList(), err = "", version = version)
}

func putByteTo(buf: in List[Byte], b: in Int) {
  buf.add(b.and(255).toByte())
}

func putUTo(buf: in List[Byte], n: in Int) {
  var v = n
  while v >= 128 {
    putByteTo(buf, v.and(127).or(128))
    v = v.shr(7)
  }
  putByteTo(buf, v)
}

/// One raw byte (0..255).
pub func putByte(w: in IfaceWriter, b: in Int) {
  putByteTo(w.buf, b)
}

/// A non-negative integer as LEB128.
pub func putU(w: in IfaceWriter, n: in Int) {
  putUTo(w.buf, n)
}

/// A 64-bit integer as eight little-endian bytes: fixed width keeps it
/// canonical without a sign convention.
pub func putLong(w: in IfaceWriter, n: in Long) {
  var k = 0
  while k < 8 {
    putByteTo(w.buf, n.shr(8 * k).and(255i64).toInt())
    k = k + 1
  }
}

pub func writeFail(w: in IfaceWriter, msg: in String) {
  if w.err.length == 0 {
    w.err = msg
  }
}

pub func putBool(w: in IfaceWriter, b: in Bool) {
  putByteTo(w.buf, if b then 1 else 0)
}

/// The table index of `s`, interning it on first use.
pub func internString(w: in IfaceWriter, s: in String): Int {
  match mapGet(w.strings, s) {
    case Some(i) -> i
    case None -> {
      val i = w.table.count
      w.table.add(s)
      w.strings.add(s, i)
      i
    }
  }
}

/// A string, as its table index.
pub func putStr(w: in IfaceWriter, s: in String) {
  putUTo(w.buf, internString(w, s))
}

/// The complete interface file: magic, version, string table, then the body.
/// The first format version whose image ends in a self-hash (D1558).
pub val ifaceSelfHashVersion: Int = 14

/// The length of the self-hash at the end of an image: the 64 hex digits of a SHA-256.
pub val ifaceSelfHashLength: Int = 64

func selfHashOf(bytes: in slice[Byte]): String {
  Str.toLower(Hash.sha256OfBytes(bytes))
}

/// The format version `bytes` declares when it starts as an interface image whose version fits one byte; `None` otherwise.
pub func declaredIfaceVersion(bytes: in slice[Byte]): Option[Int] {
  if bytes.length < 5 {
    return None
  }
  if bytes[0].toInt() != ifaceMagic0 or bytes[1].toInt() != ifaceMagic1 or bytes[2].toInt() != ifaceMagic2 or bytes[3].toInt() != ifaceMagic3 {
    return None
  }
  val v = bytes[4].toInt()
  if v >= 128 {
    None
  } else {
    Some(value = v)
  }
}

/// Why the self-hash of `bytes` does not verify: `None` when it does, or when `bytes` is not an interface image of a format
/// that carries one.  A consumer treats `Some` as a corrupted or hand-edited artifact (I0013).
pub func ifaceSelfHashProblem(bytes: in slice[Byte]): Option[String] {
  val version = match declaredIfaceVersion(bytes) { case Some(v) -> v; case None -> return None }
  if version < ifaceSelfHashVersion or version > ifaceFormatVersion {
    return None
  }
  if bytes.length < 5 + ifaceSelfHashLength {
    return Some(value = "the interface is too short to hold its self-hash")
  }
  val body: List[Byte] = newList()
  val recorded: List[Byte] = newList()
  var i = 0
  while i < bytes.length {
    if i < bytes.length - ifaceSelfHashLength {
      body.add(bytes[i])
    } else {
      recorded.add(bytes[i])
    }
    i = i + 1
  }
  val expected = selfHashOf(body.toArray())
  match Enc.tryDecodeUtf8(recorded.toArray()) {
    case Some(h) -> if h == expected { None } else { Some(value = "the interface does not match its self-hash") }
    case None -> Some(value = "the interface does not match its self-hash")
  }
}

pub func finishIface(w: in IfaceWriter): slice[Byte] {
  val all: List[Byte] = newList()
  putByteTo(all, ifaceMagic0)
  putByteTo(all, ifaceMagic1)
  putByteTo(all, ifaceMagic2)
  putByteTo(all, ifaceMagic3)
  putUTo(all, w.version)
  putUTo(all, w.table.count)
  for s in w.table {
    val bytes = Enc.encodeUtf8(s)
    putUTo(all, bytes.length)
    var i = 0
    while i < bytes.length {
      all.add(bytes[i])
      i = i + 1
    }
  }
  for b in w.buf {
    all.add(b)
  }
  if w.version >= ifaceSelfHashVersion {
    // The self-hash: the hex SHA-256 of every byte before it (D1558).
    for h in Enc.encodeUtf8(selfHashOf(all.toArray())) {
      all.add(h)
    }
  }
  all.toArray()
}

/// Reads an interface file.  A read never throws: the first problem sets
/// `failed` and `err`, every later read returns a neutral value, and the
/// caller checks `failed` once at the end.
pub ref record IfaceReader {
  data: slice[Byte]
  var pos: Int
  var failed: Bool
  var err: String
  var depth: Int
  strings: List[String]
  /// The format version the file declares, set by `readIfacePrelude`.
  var version: Int = 0
  /// The next quantifier-variable slot of the contract clause being read: the clause's parameter count
  /// to begin with (`beginClauseRead`).
  var nextSlot: Int = 0
  /// Whether the keys of a file older than `arityKeyVersion` are rewritten as they are read.
  var upgradeKeys: Bool = false
}

/// The first format that records the subject of a range check (D1734).
pub val rangeSubjectVersion: Int = 23

/// The first format whose DefPath keys spell a function's parameter count rather than its parameter types (D1678).
pub val arityKeyVersion: Int = 18

/// The parameter types the list opening at `open` in `segment` spells, `name(T1,T2)`.
pub func keyParamSpellings(segment: in String, open: in Int): List[String] {
  val res: List[String] = newList()
  if open + 2 >= segment.length {
    return res
  }
  val inner = segment.substring(open + 1, segment.length - open - 2)
  var depth = 0
  var start = 0
  var i = 0
  while i < inner.length {
    val ch = inner.substring(i, 1)
    if ch == "(" or ch == "[" {
      depth = depth + 1
    } else if ch == ")" or ch == "]" {
      depth = depth - 1
    } else if ch == "," and depth == 0 {
      res.add(inner.substring(start, i - start))
      start = i + 1
    }
    i = i + 1
  }
  res.add(inner.substring(start, inner.length - start))
  res
}

/// Where a segment's parameter list opens: the first `(` outside any `[..]` (an instance spells its type arguments
/// first), or 0 when the segment has none.
pub func keyParamsOpen(segment: in String): Int {
  if not Str.endsWith(segment, ")") {
    return 0
  }
  var depth = 0
  var i = 0
  while i < segment.length {
    val ch = segment.substring(i, 1)
    if ch == "[" {
      depth = depth + 1
    } else if ch == "]" {
      depth = depth - 1
    } else if ch == "(" and depth == 0 {
      return i
    }
    i = i + 1
  }
  0
}

/// Whether segment `i` of a key lists a function's parameters: not an impl's target or `$impl(..)` segment, and not a
/// synthesised function whose key still spells types.  Those are `__lyric_checked_T(T)` (`Lyric.Tir.Build`'s
/// construction checkers) and `__lyric_eq_T(T,T)` (record equality); every other function, a user's `__lyric_...` one
/// included, is keyed by parameter count (`Lyric.Resolve.paramsKey`).
pub func keySegmentHasParams(segments: in slice[String], i: in Int): Bool {
  val s = segments[i]
  not Str.startsWith(s, "$impl(") and not Str.startsWith(s, "__lyric_checked_") and not Str.startsWith(s, "__lyric_eq_") and
    not (i + 1 < segments.length and Str.startsWith(segments[i + 1], "$impl("))
}

/// `segment` with its parameter types replaced by one `_` each.
func arityKeySegment(segment: in String): String {
  val open = keyParamsOpen(segment)
  if open == 0 {
    return segment
  }
  val n = keyParamSpellings(segment, open).count
  var res = segment.substring(0, open) + "("
  var k = 0
  while k < n {
    res = res + (if k == 0 then "_" else ",_")
    k = k + 1
  }
  res + ")"
}

/// The key `key` of an older file as this compiler spells it.
pub func arityKey(key: in String): String {
  val parts = Str.split(key, "::")
  var res = parts[0]
  var i = 1
  while i < parts.length {
    res = res + "::" + (if keySegmentHasParams(parts, i) then arityKeySegment(parts[i]) else parts[i])
    i = i + 1
  }
  res
}

pub func newIfaceReader(data: in slice[Byte]): IfaceReader {
  IfaceReader(data = data, pos = 0, failed = false, err = "", depth = 0, strings = newList())
}

pub func readFail(r: in IfaceReader, msg: in String) {
  if not r.failed {
    r.failed = true
    r.err = msg + " (at byte " + toString(r.pos) + ")"
  }
}

pub func readByte(r: in IfaceReader): Int {
  if r.failed {
    return 0
  }
  if r.pos >= r.data.length {
    readFail(r, "unexpected end of interface")
    return 0
  }
  val b = r.data[r.pos].toInt().and(255)
  r.pos = r.pos + 1
  b
}

/// A LEB128 integer that fits an `Int`.  A longer encoding than the value
/// needs is not canonical and fails.
pub func readU(r: in IfaceReader): Int {
  var result = 0
  var shift = 0
  var more = true
  while more and not r.failed {
    val b = readByte(r)
    if shift > 28 or (shift == 28 and b.and(127) > 7) {
      readFail(r, "integer out of range")
      return 0
    }
    result = result.or(b.and(127).shl(shift))
    if b < 128 {
      more = false
      if b == 0 and shift > 0 {
        readFail(r, "non-canonical integer")
        return 0
      }
    } else {
      shift = shift + 7
    }
  }
  result
}

pub func readLong(r: in IfaceReader): Long {
  var v = 0i64
  var k = 0
  while k < 8 {
    v = v.or(readByte(r).toLong().shl(8 * k))
    k = k + 1
  }
  v
}

/// Enters one level of a nested structure; a file nested deeper than any
/// real type is rejected rather than risking the stack.
pub func readEnter(r: in IfaceReader): Bool {
  r.depth = r.depth + 1
  if r.depth > 200 {
    readFail(r, "nesting too deep")
    return false
  }
  true
}

pub func readLeave(r: in IfaceReader) {
  r.depth = r.depth - 1
}

pub func readBool(r: in IfaceReader): Bool {
  val b = readByte(r)
  if b > 1 {
    readFail(r, "invalid boolean " + toString(b))
    return false
  }
  b == 1
}

/// A string, from its table index.
pub func readStr(r: in IfaceReader): String {
  val i = readU(r)
  if r.failed {
    return ""
  }
  if i >= r.strings.count {
    readFail(r, "string index " + toString(i) + " outside the table of " + toString(r.strings.count))
    return ""
  }
  r.strings[i]
}

/// A count that must not exceed the bytes that remain, so a corrupt length
/// cannot make a reader loop or allocate without bound.
pub func readCount(r: in IfaceReader): Int {
  val n = readU(r)
  if not r.failed and n > r.data.length - r.pos {
    readFail(r, "count " + toString(n) + " exceeds the remaining bytes")
    return 0
  }
  n
}

/// Reads the magic, version and string table.  After a successful call the
/// reader is positioned at the body.
pub func readIfacePrelude(r: in IfaceReader) {
  if readByte(r) != ifaceMagic0 or readByte(r) != ifaceMagic1 or readByte(r) != ifaceMagic2 or readByte(r) != ifaceMagic3 {
    readFail(r, "not an interface file (bad magic)")
    return
  }
  val v = readU(r)
  if r.failed {
    return
  }
  if v < ifaceMinFormatVersion or v > ifaceFormatVersion {
    readFail(
      r,
      "unsupported interface format version " + toString(v) + " (this compiler reads " + toString(ifaceMinFormatVersion) +
        " to " +
        toString(ifaceFormatVersion) +
        ")"
    )
    return
  }
  if v >= ifaceSelfHashVersion {
    match ifaceSelfHashProblem(r.data) {
      case Some(why) -> {
        readFail(r, why + " (I0013: the artifact is corrupted or was edited; rebuild the package)")
        return
      }
      case None -> ()
    }
  }
  r.version = v
  val n = readCount(r)
  var k = 0
  while k < n and not r.failed {
    val len = readCount(r)
    val bytes: List[Byte] = newList()
    var i = 0
    while i < len and not r.failed {
      bytes.add(r.data[r.pos])
      r.pos = r.pos + 1
      i = i + 1
    }
    if not r.failed {
      match Enc.tryDecodeUtf8(bytes.toArray()) {
        case Some(s) -> r.strings.add(s)
        case None -> readFail(r, "string " + toString(k) + " is not UTF-8")
      }
    }
    k = k + 1
  }
}

/// True when every byte has been consumed, the trailing self-hash excepted.
pub func readAtEnd(r: in IfaceReader): Bool {
  r.pos == r.data.length - (if r.version >= ifaceSelfHashVersion { ifaceSelfHashLength } else { 0 })
}

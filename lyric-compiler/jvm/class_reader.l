//! jvm/class_reader.l — Java class-file parser for auto-FFI method extraction.
//!
//! Parses the JVMS §4 class-file format (the bytes of a `.class` entry, as
//! `Std.Zip.readZipEntry` returns them) and returns
//! the public-method surface of the class: names, JVM descriptors, and
//! static/instance flags.  Skips enums and annotations; classes and
//! interfaces are both parsed (`ClassInfo.isInterface` distinguishes them
//! for `invokeinterface` vs `invokevirtual` call-site selection).
//!
//! Constant pool tags handled:
//!   1  CONSTANT_Utf8       — method names and descriptors
//!   7  CONSTANT_Class      — this_class name
//!   3,4,5,6,8,9,10,11,12  — skipped but stepped over correctly
//!   15,16,17,18,19,20      — skipped
//! Long (5) and Double (6) entries occupy two pool slots (JVMS §4.4.5).
//!
//! Bitwise operations are expressed as arithmetic so this file compiles cleanly
//! under both the self-hosted compiler and the F# stage-0 bootstrap emitter
//! (which lacks support for the .and/.or/.shl/.shr method forms on Int).
package Jvm.ClassReader

import Std.Core
import Std.Collections
import Std.Encoding

// ── Big-endian u2/u4 readers ──────────────────────────────────────────────────
func rdU8(b: in slice[Byte], o: in Int): Int {
  b[o].toInt()
}

func rdU16(b: in slice[Byte], o: in Int): Int {
  rdU8(b, o) * 256 + rdU8(b, o + 1)
}

func rdU32(b: in slice[Byte], o: in Int): Int {
  rdU8(b, o) * 16777216 + rdU8(b, o + 1) * 65536 + rdU8(b, o + 2) * 256 + rdU8(b, o + 3)
}

// ── Output types ─────────────────────────────────────────────────────────────
pub record ClassMethod {
  name: String
  descriptor: String   // JVM method descriptor, e.g. "(II)I"
  isStatic: Bool
  // ACC_ABSTRACT (0x0400): true for an interface's abstract methods (i.e. not
  // `default` and not `static`).  Drives functional-interface (SAM) detection
  // in `Jvm.AutoFfi.findSamMethod`; always false for fields and constructors.
  isAbstract: Bool
  // ACC_FINAL (0x0010), recorded for fields only: a write to one is refused at
  // compile time, since `putfield` on a final field throws at run time.
  isFinal: Bool = false
}

pub record ClassInfo {
  binaryName: String             // JVM binary name, e.g. "java/lang/Math"
  superName: String             // JVM binary name of superclass, e.g. "java/lang/AbstractStringBuilder"; "" for Object
  interfaces: List[String]      // JVM binary names of directly-declared interfaces, e.g. ["java/util/List", "java/util/RandomAccess"]
  methods: List[ClassMethod]  // public non-synthetic non-constructor methods
  constructors: List[ClassMethod]  // public <init> constructors (isStatic=false)
  // Public fields, reusing the ClassMethod shape (`descriptor` carries the
  // FIELD descriptor, e.g. "Ljava/io/PrintStream;").  Static fields let the
  // auto-FFI resolve JDK constants (`System.out`, `Duration.ZERO`) as
  // `getstatic` instead of failing method resolution.
  fields: List[ClassMethod]
  // ACC_ABSTRACT (0x0400): true when the class cannot be instantiated directly.
  // Used by `lowerAutoFfiConstructorCall` to emit a compile-time error instead
  // of bytecode that throws `InstantiationError` at runtime (#2215).
  isAbstract: Bool
  // ACC_INTERFACE (0x0200): true for `interface` declarations (also implies
  // `isAbstract`).  Used by `lowerAutoFfiInstanceCall` to select
  // `invokeinterface` over `invokevirtual` — the JVM verifier rejects
  // `invokevirtual` against an interface-owned method with "Found interface
  // X, but class was expected" (see the JVMS §5.4.3.3/§6.5.invokevirtual
  // "must not be an interface" rule; the analogous fix for user-defined
  // `impl` dispatch landed as #3687 / m-17b, this is the auto-FFI/extern-type
  // counterpart, found while binding `io.lettuce:lettuce-core`'s
  // interface-shaped client API — `RedisClient`/`SetArgs` are concrete
  // classes but `StatefulRedisConnection`/`RedisCommands` are interfaces).
  isInterface: Bool
  // The class's generic `Signature` attribute (JVMS 4.7.9.1), e.g.
  // `<E:Ljava/lang/Object;>Ljava/util/AbstractList<TE;>;Ljava/util/List<TE;>;`;
  // "" for a class that is not generic and has no generic supertype.  The
  // `interfaces` above are the erased names; this carries their type arguments.
  signature: String = ""
}

// ── Constant pool helpers ─────────────────────────────────────────────────────
// Mutable-map state helpers.
func getS(m: in Map[String, Int], k: in String): Int {
  match mapGet(m, k) {
    case Some(v) -> v
    case None -> 0
  }
}

func setS(m: in Map[String, Int], k: in String, v: in Int): Unit {
  if m.containsKey(k) {
    m.remove(k)
  }
  m.add(k, v)
}

func getSStr(m: in Map[String, String], k: in String): String {
  match mapGet(m, k) {
    case Some(v) -> v
    case None -> ""
  }
}

func setSStr(m: in Map[String, String], k: in String, v: in String): Unit {
  if m.containsKey(k) {
    m.remove(k)
  }
  m.add(k, v)
}

// Read a CONSTANT_Utf8 entry starting at `pos` (after the tag byte).
// The entry is JVM "modified UTF-8" (JVMS §4.4.7): standard UTF-8 except
// that U+0000 is the two bytes 0xC0 0x80 (decoded by the 2-byte branch) and
// a supplementary-plane character is its UTF-16 surrogate pair, each half
// encoded as its own 3-byte sequence (CESU-8).  Such a pair decodes to one
// code point; an unpaired surrogate becomes U+FFFD, since a `Char` is a
// BMP scalar value (#7252).  Malformed bytes are skipped.
func readUtf8Entry(b: in slice[Byte], pos: in Int): String {
  val len = rdU16(b, pos)
  var s = ""
  var i = 0
  while i < len {
    val c0 = rdU8(b, pos + 2 + i)
    if c0 < 128 {
      // 1-byte ASCII
      s = s + codepointToString(c0)
      i = i + 1
    } else if c0 / 32 == 6 and i + 1 < len {
      // 2-byte sequence: first byte 0xC0..0xDF (c0/32 == 6)
      val c1 = rdU8(b, pos + 2 + i + 1)
      s = s + codepointToString((c0 % 32) * 64 + c1 % 64)
      i = i + 2
    } else if c0 / 16 == 14 and i + 2 < len {
      // 3-byte sequence: first byte 0xE0..0xEF (c0/16 == 14)
      val cp = utf8Unit3(b, pos + 2 + i)
      if cp >= 0xD800 and cp <= 0xDBFF and i + 5 < len and rdU8(b, pos + 2 + i + 3) / 16 == 14 {
        val low = utf8Unit3(b, pos + 2 + i + 3)
        if low >= 0xDC00 and low <= 0xDFFF {
          s = s + codepointToString(0x10000 + (cp - 0xD800) * 0x400 + (low - 0xDC00))
          i = i + 6
        } else {
          s = s + "�"
          i = i + 3
        }
      } else if cp >= 0xD800 and cp <= 0xDFFF {
        s = s + "�"
        i = i + 3
      } else {
        s = s + codepointToString(cp)
        i = i + 3
      }
    } else {
      i = i + 1   // skip invalid/unhandled byte
    }
  }
  s
}

// The 16-bit value of the 3-byte UTF-8 sequence starting at byte `at`.
func utf8Unit3(b: in slice[Byte], at: in Int): Int {
  (rdU8(b, at) % 16) * 4096 + (rdU8(b, at + 1) % 64) * 64 + rdU8(b, at + 2) % 64
}

// Return the byte offset after a constant pool entry starting at `pos`
// (pos points at the tag byte).  Also returns whether this entry consumes
// an extra pool slot (Long/Double).
record PoolStep {
  nextPos: Int
  isDouble: Bool   // true for Long (tag 5) and Double (tag 6): consume two pool slots
}

func poolEntryEnd(b: in slice[Byte], pos: in Int): PoolStep {
  val tag = rdU8(b, pos)
  if tag == 1 {
    // CONSTANT_Utf8: tag + 2-byte length + length bytes
    PoolStep(nextPos = pos + 3 + rdU16(b, pos + 1), isDouble = false)
  } else if tag == 5 or tag == 6 {
    // Long / Double: 8-byte data, consumes two pool slots
    PoolStep(nextPos = pos + 9, isDouble = true)
  } else if tag == 7 or tag == 8 or tag == 16 or tag == 19 or tag == 20 {
    // 2-byte index
    PoolStep(nextPos = pos + 3, isDouble = false)
  } else if tag == 15 {
    // CONSTANT_MethodHandle: 1-byte kind + 2-byte index
    PoolStep(nextPos = pos + 4, isDouble = false)
  } else {
    // Tags 3,4,9,10,11,12,17,18: 4-byte data
    PoolStep(nextPos = pos + 5, isDouble = false)
  }
}

// ── Class-file parser ─────────────────────────────────────────────────────────
// Access-flag bit positions as powers-of-2 for arithmetic flag tests.
// ACC_PUBLIC    = 0x0001 = 1
// ACC_STATIC    = 0x0008 = 8
// ACC_BRIDGE    = 0x0040 = 64
// ACC_SYNTHETIC = 0x1000 = 4096
// ACC_INTERFACE = 0x0200 = 512
// ACC_ABSTRACT  = 0x0400 = 1024
// ACC_ENUM      = 0x4000 = 16384
// ACC_ANNOTATION= 0x2000 = 8192
/// Parse a Java class file and return its method surface.
/// Returns None if the class is an annotation, or the data is too short to be
/// a valid class file.  Package-private and abstract classes are included:
/// they appear in superclass chains (e.g. `AbstractStringBuilder` is
/// package-private but declares `length()`).  Interfaces are included too
/// (`ClassInfo.isInterface`) so auto-FFI can resolve calls on interface-typed
/// extern types.  Enums are included so auto-FFI can resolve enum-constant
/// static-field reads (`RoundingMode.HALF_EVEN`) and enum-typed method
/// arguments (`BigDecimal.setScale(int, RoundingMode)`).
pub func parseClass(b: in slice[Byte]): Option[ClassInfo] {
  parseClassWith(b, false)
}

/// `parseClass`, optionally listing the synthetic methods too: a package's hidden exports are `ACC_SYNTHETIC` (D1222), and the
/// linkage table of the package records them (docs/70 section 9.5, D1552).
pub func parseClassWith(b: in slice[Byte], includeSynthetic: in Bool): Option[ClassInfo] {
  if b.length < 8 {
    return None
  }

  // Magic check: 0xCAFEBABE (checked byte-by-byte to avoid 32-bit overflow)
  if rdU8(b, 0) != 0xCA or rdU8(b, 1) != 0xFE or rdU8(b, 2) != 0xBA or rdU8(b, 3) != 0xBE {
    return None
  }

  // Skip minor_version (2) + major_version (2).
  val cpCount = rdU16(b, 8)   // constant_pool_count (1-based)

  // First pass over the constant pool: store Utf8 strings and Class name indices.
  // Pool indices are 1-based; index 0 is unused.
  val utf8Map: Map[String, String] = newMap()   // toString(idx) → string
  val classMap: Map[String, Int] = newMap()   // toString(idx) → name_index

  var pos = 10   // byte offset after constant_pool_count
  var idx = 1
  while idx < cpCount {
    val tag = rdU8(b, pos)
    if tag == 1 {
      setSStr(utf8Map, toString(idx), readUtf8Entry(b, pos + 1))
    } else if tag == 7 {
      setS(classMap, toString(idx), rdU16(b, pos + 1))
    }
    val step = poolEntryEnd(b, pos)
    pos = step.nextPos
    if step.isDouble {
      idx = idx + 2
    } else {
      idx = idx + 1
    }
  }

  // access_flags, this_class, super_class
  if pos + 6 > b.length {
    return None
  }
  val accessFlags = rdU16(b, pos)
  val thisClassIdx = rdU16(b, pos + 2)
  val superClassIdx = rdU16(b, pos + 4)
  pos = pos + 6
  val superClassNameIdx = getS(classMap, toString(superClassIdx))
  val superName = getSStr(utf8Map, toString(superClassNameIdx))

  // Skip annotations; include public and package-private classes,
  // interfaces (needed to resolve method calls on interface-typed extern
  // types, e.g. `io.lettuce.core.api.sync.RedisCommands` — previously
  // skipped here, which silently routed every interface method call through
  // the legacy `(Object...)Object` `invokevirtual` guess and crashed the
  // JVM verifier with "Found interface X, but class was expected"), AND
  // enums (previously skipped, which made every enum-constant read
  // (`RoundingMode.HALF_EVEN`) and enum-typed overload unresolvable —
  // an enum class file is an ordinary class whose constants are public
  // static final fields, so nothing further is needed to support it).
  // ACC_INTERFACE=512: (accessFlags/512) % 2 != 0 means interface.
  val isInterface = (accessFlags / 512) % 2 != 0
  // ACC_ANNOTATION=8192: (accessFlags/8192) % 2 != 0 means annotation.
  // Annotation types are themselves interfaces (ACC_INTERFACE is always set
  // too) but aren't a call target the auto-FFI needs to resolve; skip them
  // as before.
  if (accessFlags / 8192) % 2 != 0 {
    return None
  }
  // ACC_ABSTRACT=1024: abstract classes (and all interfaces) are included —
  // callers must not emit `new` for either (#2215).
  val isAbstract = (accessFlags / 1024) % 2 != 0

  // Resolve this class's binary name.
  val classNameIdx = getS(classMap, toString(thisClassIdx))
  val binaryName = getSStr(utf8Map, toString(classNameIdx))

  // Parse the directly-declared interface names.  Each entry is a constant-pool
  // index to a CONSTANT_Class_info, resolved through classMap -> utf8Map exactly
  // like super_class above.  Used by the auto-FFI resolver to verify reference
  // assignability (e.g. ArrayList IS-A java/util/List) when ranking overloads.
  if pos + 2 > b.length {
    return None
  }
  val ifaceCount = rdU16(b, pos)
  pos = pos + 2
  val interfaces: List[String] = newList()
  var ii = 0
  while ii < ifaceCount {
    if pos + 2 > b.length {
      return None
    }
    val ifaceCpIdx = rdU16(b, pos)
    val ifaceNameIdx = getS(classMap, toString(ifaceCpIdx))
    val ifaceName = getSStr(utf8Map, toString(ifaceNameIdx))
    if ifaceName.length > 0 {
      interfaces.add(ifaceName)
    }
    pos = pos + 2
    ii = ii + 1
  }

  // Parse fields (each field_info: access(2) + name(2) + desc(2) + attCount(2) + attrs).
  // Public fields are collected (reusing the ClassMethod shape with the FIELD
  // descriptor) so the auto-FFI can resolve static constants like `System.out`
  // and `Duration.ZERO` as `getstatic`.
  if pos + 2 > b.length {
    return None
  }
  val fieldCount = rdU16(b, pos)
  pos = pos + 2
  val fields: List[ClassMethod] = newList()
  var fi = 0
  while fi < fieldCount {
    if pos + 8 > b.length {
      return None
    }
    val fAccess = rdU16(b, pos)
    val fNameIdx = rdU16(b, pos + 2)
    val fDescIdx = rdU16(b, pos + 4)
    val attrCount = rdU16(b, pos + 6)
    pos = pos + 8
    // ACC_PUBLIC=1; ACC_STATIC=8; ACC_SYNTHETIC=4096.
    val fIsPublic = fAccess % 2 != 0
    val fIsStatic = (fAccess / 8) % 2 != 0
    val fIsFinal = (fAccess / 16) % 2 != 0
    val fIsSynthetic = (fAccess / 4096) % 2 != 0
    if fIsPublic and not fIsSynthetic {
      val fName = getSStr(utf8Map, toString(fNameIdx))
      val fDesc = getSStr(utf8Map, toString(fDescIdx))
      if fName.length > 0 and fDesc.length > 0 {
        fields.add(
          ClassMethod(name = fName, descriptor = fDesc, isStatic = fIsStatic, isAbstract = false, isFinal = fIsFinal)
        )
      }
    }
    var ai = 0
    while ai < attrCount {
      if pos + 6 > b.length {
        return None
      }
      val attrLen = rdU32(b, pos + 2)
      pos = pos + 6 + attrLen
      ai = ai + 1
    }
    fi = fi + 1
  }

  // Parse methods.
  if pos + 2 > b.length {
    return None
  }
  val methodCount = rdU16(b, pos)
  pos = pos + 2
  val methods: List[ClassMethod] = newList()
  val constructors: List[ClassMethod] = newList()

  var mi = 0
  while mi < methodCount {
    if pos + 8 > b.length {
      return None
    }
    val mAccess = rdU16(b, pos)
    val nameIdx = rdU16(b, pos + 2)
    val descIdx = rdU16(b, pos + 4)
    val attrCount = rdU16(b, pos + 6)
    pos = pos + 8

    // Skip attributes.
    var ai = 0
    while ai < attrCount {
      if pos + 6 > b.length {
        return Some(
          value = ClassInfo(
            binaryName = binaryName,
            superName = superName,
            interfaces = interfaces,
            methods = methods,
            constructors = constructors,
            fields = fields,
            isAbstract = isAbstract,
            isInterface = isInterface
          )
        )
      }
      val attrLen = rdU32(b, pos + 2)
      pos = pos + 6 + attrLen
      ai = ai + 1
    }

    // Keep only public, non-synthetic, non-bridge, non-constructor methods.
    // ACC_PUBLIC=1, ACC_SYNTHETIC=4096, ACC_BRIDGE=64, ACC_STATIC=8, ACC_ABSTRACT=1024
    val isPublic = mAccess % 2 != 0
    val isSynthetic = (mAccess / 4096) % 2 != 0
    val isBridge = (mAccess / 64) % 2 != 0
    val isStatic = (mAccess / 8) % 2 != 0
    val mIsAbstract = (mAccess / 1024) % 2 != 0
    if isPublic and (includeSynthetic or not isSynthetic) and not isBridge {
      val mName = getSStr(utf8Map, toString(nameIdx))
      val mDesc = getSStr(utf8Map, toString(descIdx))
      if mName == "<init>" {
        constructors.add(ClassMethod(name = "<init>", descriptor = mDesc, isStatic = false, isAbstract = false))
      } else if mName != "<clinit>" and mName.length > 0 {
        methods.add(ClassMethod(name = mName, descriptor = mDesc, isStatic = isStatic, isAbstract = mIsAbstract))
      }
    }

    mi = mi + 1
  }

  // Class attributes: only `Signature` (u2 index of a Utf8) is read.
  var classSignature = ""
  if pos + 2 <= b.length {
    val classAttrCount = rdU16(b, pos)
    pos = pos + 2
    var cai = 0
    while cai < classAttrCount and pos + 6 <= b.length {
      val attrNameIdx = rdU16(b, pos)
      val attrLen = rdU32(b, pos + 2)
      if attrLen == 2 and pos + 8 <= b.length and getSStr(utf8Map, toString(attrNameIdx)) == "Signature" {
        classSignature = getSStr(utf8Map, toString(rdU16(b, pos + 6)))
      }
      pos = pos + 6 + attrLen
      cai = cai + 1
    }
  }

  Some(
    value = ClassInfo(
      binaryName = binaryName,
      superName = superName,
      interfaces = interfaces,
      methods = methods,
      constructors = constructors,
      fields = fields,
      isAbstract = isAbstract,
      isInterface = isInterface,
      signature = classSignature
    )
  )
}

// ── Generic class signatures (JVMS 4.7.9.1) ──────────────────────────────────
/// A reference type in a generic signature.  `GSClass` names a class by its
/// binary name (`java/util/Map$Entry`) with its type arguments; `GSVar` is a
/// type variable by name; `GSWild` is an unbounded or lower-bounded wildcard;
/// `GSArray` is an array type.
pub union GenSig {
  case GSClass(name: String, args: List[GenSig])
  case GSVar(name: String)
  case GSWild
  case GSArray(elem: GenSig)
}

/// A parsed class `Signature`: the class's type parameter names and its
/// generic supertypes (the superclass first, then each interface).
pub record ClassSig {
  typeParams: List[String]
  supers: List[GenSig]
}

record GenSigParse {
  sig: GenSig
  next: Int
}

func sigChar(s: in String, i: in Int): String {
  if i < s.length {
    s.substring(i, 1)
  } else {
    ""
  }
}

func isSigIdentEnd(c: in String): Bool {
  c == "<" or c == ";" or c == "." or c == ":" or c == ">" or c == ""
}

func parseSigIdent(s: in String, i: in Int): GenSigParse {
  var j = i
  while not isSigIdentEnd(sigChar(s, j)) {
    j = j + 1
  }
  GenSigParse(sig = GSVar(name = s.substring(i, j - i)), next = j)
}

func parseTypeArgs(s: in String, start: in Int, acc: in List[GenSig]): Int {
  var i = start + 1
  while sigChar(s, i) != ">" and i < s.length {
    val c = sigChar(s, i)
    if c == "*" {
      acc.add(GSWild)
      i = i + 1
    } else if c == "-" {
      val r = parseRefSig(s, i + 1)
      acc.add(GSWild)
      i = r.next
    } else {
      val start2 = if c == "+" { i + 1 } else { i }
      val r = parseRefSig(s, start2)
      acc.add(r.sig)
      i = r.next
    }
  }
  i + 1
}

func parseRefSig(s: in String, i: in Int): GenSigParse {
  val c = sigChar(s, i)
  if c == "L" {
    var name = ""
    var args: List[GenSig] = newList()
    var j = i + 1
    var done = false
    while not done and j < s.length {
      val id = parseSigIdent(s, j)
      val part = match id.sig { case GSVar(n) -> n; case _ -> "" }
      name = if name.length == 0 { part } else { name + "$" + part }
      j = id.next
      args = newList()
      if sigChar(s, j) == "<" {
        j = parseTypeArgs(s, j, args)
      }
      if sigChar(s, j) == "." {
        j = j + 1
      } else {
        done = true
      }
    }
    GenSigParse(sig = GSClass(name = name, args = args), next = j + 1)
  } else if c == "T" {
    val id = parseSigIdent(s, i + 1)
    val vn = match id.sig { case GSVar(n) -> n; case _ -> "" }
    GenSigParse(sig = GSVar(name = vn), next = id.next + 1)
  } else if c == "[" {
    val inner = parseRefSig(s, i + 1)
    GenSigParse(sig = GSArray(elem = inner.sig), next = inner.next)
  } else {
    GenSigParse(sig = GSClass(name = c, args = newList()), next = i + 1)
  }
}

/// Parse a class `Signature` attribute value.
pub func parseClassSignature(s: in String): ClassSig {
  val params: List[String] = newList()
  val supers: List[GenSig] = newList()
  var i = 0
  if sigChar(s, 0) == "<" {
    i = 1
    while sigChar(s, i) != ">" and i < s.length {
      val id = parseSigIdent(s, i)
      params.add(match id.sig { case GSVar(n) -> n; case _ -> "" })
      i = id.next
      while sigChar(s, i) == ":" {
        i = i + 1
        if sigChar(s, i) != ":" and sigChar(s, i) != ">" {
          i = parseRefSig(s, i).next
        }
      }
    }
    i = i + 1
  }
  while i < s.length {
    val r = parseRefSig(s, i)
    supers.add(r.sig)
    i = r.next
  }
  ClassSig(typeParams = params, supers = supers)
}

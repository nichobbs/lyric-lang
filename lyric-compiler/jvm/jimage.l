//! jvm/jimage.l — reader for the JDK runtime image (`$JAVA_HOME/lib/modules`).
//!
//! JDK 24 and later (JEP 493) can be built without `jmods/`, and the
//! Eclipse Temurin 25 build is: the only copy of the platform classes is then
//! the jimage the JVM itself loads them from.  This package reads a class out
//! of that image so `Jvm.AutoFfi` resolves JDK calls on every JDK, with the
//! jmods as a fallback where they exist.
//!
//! Layout (the `jdk.internal.jimage` package of the JDK; the file is in the
//! byte order of the machine that built it, told apart by the magic):
//!
//!   header (28 bytes)   magic 0xCAFEDADA, version, flags, resource count,
//!                       table length, locations size, strings size
//!   redirect table      `table length` signed 32-bit words
//!   offsets table       `table length` unsigned 32-bit offsets into locations
//!   locations           per resource, a run of attributes: a byte holds the
//!                       kind (high 5 bits) and the value's length less one
//!                       (low 3 bits), then the value big-endian; kind 0 ends
//!   strings             NUL-terminated names the attributes point into
//!   resources           the bytes, at `data offset + OFFSET attribute`
//!
//! A resource is found by perfect hash: `hash(path, seed)` picks a redirect
//! word; a negative word is `-1 - index`, a positive one is the seed of a
//! second hash that picks the index, zero means absent.  The location found
//! is checked against the path, because a hash also answers for a name that is
//! not in the image.  A class is `/<module>/<package>/<Name>.class`, and the
//! module that holds a package is listed by the resource `/packages/<package>`
//! (8-byte entries: an is-empty word, then the module name's string offset).
//!
//! Resources of a jlinked image may be compressed (`jlink --compress`); the
//! `zip` decompressor is supported.  Any other one reports itself by name.
package Jvm.Jimage

import Std.Core
import Std.Collections
import Std.Encoding
import Std.Zip as Zip

// Attribute kinds of a location.
val ATTR_END: Int = 0

val ATTR_MODULE: Int = 1

val ATTR_PARENT: Int = 2

val ATTR_BASE: Int = 3

val ATTR_EXTENSION: Int = 4

val ATTR_OFFSET: Int = 5

val ATTR_COMPRESSED: Int = 6

val ATTR_UNCOMPRESSED: Int = 7

// The first word of a compressed resource's header.
val COMPRESSED_MAGIC: Long = 3405708026i64

// The size of a compressed resource's header: magic, two 8-byte sizes, the
// decompressor's name and configuration offsets, and the is-terminal byte.
val COMPRESSED_HEADER_SIZE: Int = 29

val TWO_32: Long = 4294967296i64

val TWO_31: Long = 2147483648i64

val HASH_MULTIPLIER: Long = 16777619i64

/// The header of an image, read afresh by every lookup (it is 28 bytes).
record Header {
  little: Bool
  tableLength: Int
  redirectOffset: Int
  offsetsOffset: Int
  locationsOffset: Int
  stringsOffset: Int
  dataOffset: Int
}

/// The attributes of one location.  `index` is -1 when nothing was found.
record Location {
  index: Int
  module: Long
  parent: Long
  base: Long
  extension: Long
  offset: Long
  compressed: Long
  uncompressed: Long
}

func byteAt(b: in slice[Byte], o: in Int): Long {
  b[o].toLong()
}

// An unsigned 32-bit word.
func u32(b: in slice[Byte], o: in Int, little: in Bool): Long {
  if little {
    byteAt(b, o) + byteAt(b, o + 1) * 256i64 + byteAt(b, o + 2) * 65536i64 + byteAt(b, o + 3) * 16777216i64
  } else {
    byteAt(b, o + 3) + byteAt(b, o + 2) * 256i64 + byteAt(b, o + 1) * 65536i64 + byteAt(b, o) * 16777216i64
  }
}

// A signed 32-bit word.
func i32(b: in slice[Byte], o: in Int, little: in Bool): Long {
  val u = u32(b, o, little)
  if u >= TWO_31 {
    u - TWO_32
  } else {
    u
  }
}

// An unsigned 64-bit word that is known to fit a `Long`'s positive range.
func u64(b: in slice[Byte], o: in Int, little: in Bool): Long {
  if little {
    u32(b, o, little) + u32(b, o + 4, little) * TWO_32
  } else {
    u32(b, o + 4, little) + u32(b, o, little) * TWO_32
  }
}

/// True when `image` starts with the jimage magic in either byte order.
pub func isJimage(image: in slice[Byte]): Bool {
  if image.length < 28 {
    return false
  }
  val m = u32(image, 0, true)
  m == 3405699802i64 or u32(image, 0, false) == 3405699802i64
}

// The header of `image`; `tableLength` is -1 when it is not a jimage or is
// cut short.
func readHeader(image: in slice[Byte]): Header {
  val bad = Header(
    little = true,
    tableLength = -1,
    redirectOffset = 0,
    offsetsOffset = 0,
    locationsOffset = 0,
    stringsOffset = 0,
    dataOffset = 0
  )
  if image.length < 28 {
    return bad
  }
  var little = true
  if u32(image, 0, true) != 3405699802i64 {
    if u32(image, 0, false) != 3405699802i64 {
      return bad
    }
    little = false
  }
  val tableLength = u32(image, 16, little)
  val locationsSize = u32(image, 20, little)
  val stringsSize = u32(image, 24, little)
  val redirect = 28i64
  val offsets = redirect + tableLength * 4i64
  val locations = offsets + tableLength * 4i64
  val strings = locations + locationsSize
  val data = strings + stringsSize
  if tableLength <= 0i64 or data > image.length.toLong() {
    return bad
  }
  Header(
    little = little,
    tableLength = tableLength.toInt(),
    redirectOffset = redirect.toInt(),
    offsetsOffset = offsets.toInt(),
    locationsOffset = locations.toInt(),
    stringsOffset = strings.toInt(),
    dataOffset = data.toInt()
  )
}

// The jimage name hash: FNV-style over the UTF-8 bytes, 31 bits.
func hashName(name: in slice[Byte], seed: in Long): Long {
  var h = seed
  var i = 0
  while i < name.length {
    h = ((h * HASH_MULTIPLIER) % TWO_32).xor(byteAt(name, i))
    i = i + 1
  }
  h % TWO_31
}

// The name at `offset` of the strings table.  A name with a byte outside
// ASCII reads as containing `?`, which no real path matches; module, package
// and class names of the JDK are ASCII.
func stringAt(image: in slice[Byte], h: in Header, offset: in Long): String {
  var s = ""
  var p = h.stringsOffset + offset.toInt()
  var done = false
  while not done and p < h.dataOffset {
    val c = image[p].toInt()
    if c == 0 {
      done = true
    } else if c < 128 {
      s = s + codepointToString(c)
      p = p + 1
    } else {
      s = s + "?"
      p = p + 1
    }
  }
  s
}

// The location the hash of `path` points at, its attributes read.
func locationAt(image: in slice[Byte], h: in Header, index: in Long): Location {
  var p = h.locationsOffset + u32(image, h.offsetsOffset + index.toInt() * 4, h.little).toInt()
  var module = 0i64
  var parent = 0i64
  var base = 0i64
  var extension = 0i64
  var offset = 0i64
  var compressed = 0i64
  var uncompressed = 0i64
  var done = false
  while not done and p < h.stringsOffset {
    val b = image[p].toInt()
    val kind = b / 8
    val width = b % 8 + 1
    if kind == ATTR_END {
      done = true
    } else {
      var v = 0i64
      var k = 0
      while k < width {
        v = v * 256i64 + byteAt(image, p + 1 + k)
        k = k + 1
      }
      if kind == ATTR_MODULE {
        module = v
      } else if kind == ATTR_PARENT {
        parent = v
      } else if kind == ATTR_BASE {
        base = v
      } else if kind == ATTR_EXTENSION {
        extension = v
      } else if kind == ATTR_OFFSET {
        offset = v
      } else if kind == ATTR_COMPRESSED {
        compressed = v
      } else if kind == ATTR_UNCOMPRESSED {
        uncompressed = v
      }
      p = p + 1 + width
    }
  }
  Location(
    index = index.toInt(),
    module = module,
    parent = parent,
    base = base,
    extension = extension,
    offset = offset,
    compressed = compressed,
    uncompressed = uncompressed
  )
}

// The path a location names, rebuilt from its parts.
func locationPath(image: in slice[Byte], h: in Header, loc: in Location): String {
  val module = stringAt(image, h, loc.module)
  val parent = stringAt(image, h, loc.parent)
  val base = stringAt(image, h, loc.base)
  val extension = stringAt(image, h, loc.extension)
  var path = ""
  if module.length > 0 {
    path = "/" + module + "/"
  }
  if parent.length > 0 {
    path = path + parent + "/"
  }
  path = path + base
  if extension.length > 0 {
    path = path + "." + extension
  }
  path
}

// The location of `path`, or one with index -1 when the image has none.
func findLocation(image: in slice[Byte], h: in Header, path: in String): Location {
  val none = Location(
    index = -1,
    module = 0i64,
    parent = 0i64,
    base = 0i64,
    extension = 0i64,
    offset = 0i64,
    compressed = 0i64,
    uncompressed = 0i64
  )
  val name = encodeUtf8(path)
  val length = h.tableLength.toLong()
  val slot = hashName(name, HASH_MULTIPLIER) % length
  val word = i32(image, h.redirectOffset + slot.toInt() * 4, h.little)
  var index = -1i64
  if word < 0i64 {
    index = -1i64 - word
  } else if word > 0i64 {
    index = hashName(name, word) % length
  }
  if index < 0i64 or index >= length {
    return none
  }
  val loc = locationAt(image, h, index)
  if locationPath(image, h, loc) == path {
    loc
  } else {
    none
  }
}

// Undoes the compression of a resource whose stored bytes are `stored`.
func decompress(image: in slice[Byte], h: in Header, stored: in slice[Byte]): Result[slice[Byte], String] {
  var data = stored
  var rounds = 0
  while data.length >= COMPRESSED_HEADER_SIZE and u32(data, 0, h.little) == COMPRESSED_MAGIC {
    if rounds >= 8 {
      return Err(error = "the jimage resource is compressed more than eight times over")
    }
    val packedSize = u64(data, 4, h.little)
    val size = u64(data, 12, h.little)
    val decompressor = stringAt(image, h, u32(data, 20, h.little))
    if decompressor != "zip" {
      return Err(error = "the jimage resource is compressed by '" + decompressor + "', which is not supported")
    }
    val payload = COMPRESSED_HEADER_SIZE
    if packedSize < 2i64 or payload.toLong() + packedSize > data.length.toLong() or size > 1073741824i64 {
      return Err(error = "the jimage resource has a damaged compression header")
    }
    // `zip` here is java.util.zip.Inflater's default: a zlib stream, two
    // header bytes, the DEFLATE data, then a 4-byte Adler-32 that is ignored.
    match Zip.inflateRange(data, payload + 2, packedSize.toInt() - 2, size.toInt()) {
      case Ok(inflated) -> {
        data = inflated
      }
      case Err(e) -> return Err(error = "the jimage resource did not inflate: " + Zip.zipErrorMessage(e))
    }
    rounds = rounds + 1
  }
  Ok(value = data)
}

// The bytes of the resource at `path`, or why there are none.
func readResource(image: in slice[Byte], h: in Header, path: in String): Result[slice[Byte], String] {
  val loc = findLocation(image, h, path)
  if loc.index < 0 {
    return Err(error = "no resource " + path)
  }
  val start = h.dataOffset.toLong() + loc.offset
  val stored = if loc.compressed > 0i64 { loc.compressed } else { loc.uncompressed }
  if start + stored > image.length.toLong() {
    return Err(error = "the resource " + path + " runs past the end of the image")
  }
  val bytes = image.slice(start.toInt(), start.toInt() + stored.toInt())
  if loc.compressed > 0i64 {
    decompress(image, h, bytes)
  } else {
    Ok(value = bytes)
  }
}

// The module that holds the package `pkg` (dotted), or "" when none does.
func moduleOfPackage(image: in slice[Byte], h: in Header, pkg: in String): String {
  match readResource(image, h, "/packages/" + pkg) {
    case Ok(entries) -> {
      var i = 0
      while i + 8 <= entries.length {
        if u32(entries, i, h.little) == 0i64 {
          return stringAt(image, h, u32(entries, i + 4, h.little))
        }
        i = i + 8
      }
      ""
    }
    case Err(_) -> ""
  }
}

// The index of the last `/` in `s`, or -1.
func lastSlash(s: in String): Int {
  var i = s.length - 1
  while i >= 0 {
    if s.substring(i, 1) == "/" {
      return i
    }
    i = i - 1
  }
  -1
}

/// The class file of the JVM binary name `binaryName` (`java/lang/Thread`)
/// in `image`, or why it is not there: not in the image, an image that is not
/// a jimage, or a resource that cannot be decompressed.
pub func readJimageClass(image: in slice[Byte], binaryName: in String): Result[slice[Byte], String] {
  val h = readHeader(image)
  if h.tableLength < 0 {
    return Err(error = "not a jimage")
  }
  val slash = lastSlash(binaryName)
  if slash <= 0 {
    return Err(error = "no package in the class name " + binaryName)
  }
  val pkg = binaryName.substring(0, slash).replace("/", ".")
  val module = moduleOfPackage(image, h, pkg)
  if module.length == 0 {
    return Err(error = "no module holds the package " + pkg)
  }
  readResource(image, h, "/" + module + "/" + binaryName + ".class")
}

//! satellites.l - the satellite set of a native library (docs/76 §8.1): the satellite package names, the content hash
//! of a satellite's files, and the index the main package carries (`lyric-native/satellites.toml`).  Pure, on every
//! target: the same files give the same `content_sha512` on every platform (D1581).
package Lyric.Satellites

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Parse as Parse
import Std.Hash as Hash
import Std.Encoding as Encoding

/// The `format` of the index this compiler writes and reads.
pub func satelliteIndexFormat(): Int {
  1
}

/// Where a main package ships the library's `lyric.toml` when its dependencies carry requirements (D1655).
pub func publishedManifestDirName(): String {
  "lyric-manifest"
}

/// The directory every file of a satellite is under, and the index's place in the main package.
pub func satelliteTreeName(): String {
  "lyric-native"
}

pub func satelliteIndexName(): String {
  "satellites.toml"
}

/// The tag that leaves a satellite out of `lyric search`.
pub func satelliteTag(): String {
  "lyric-native-satellite"
}

/// What separates a library's package id from a satellite's triple.
pub func satelliteInfix(): String {
  ".lyric-native."
}

/// NuGet's id limit, and the longest library id: the longest satellite suffix is `.lyric-native.` and the 25
/// characters of `aarch64-unknown-linux-gnu`.
pub func maxPackageIdLength(): Int {
  100
}

pub func maxNativeLibraryIdLength(): Int {
  61
}

/// The most a satellite may hold: nuget.org's package size limit.
pub func maxSatelliteBytes(): Long {
  250000000i64
}

/// The settings one variant of a satellite was built with (docs/76 §8.3).
pub record SatelliteVariant {
  name: String
  profile: String
  nativeAbi: Int
  rtAbi: Int
  llvmMajor: Int
  features: List[String] = newList()
  defaultFeatures: Bool = true
  /// `"KEY=VALUE"` entries.
  defines: List[String] = newList()
  releaseContracts: String = ""
  contracts: Bool = true
}

/// The settings a build gives a dependency (docs/76 §8.3): the variant it links must have exactly these.
pub record VariantSettings {
  /// The features active in the dependency.
  features: List[String]
  profile: String
  /// "full" when a release build keeps every contract check, else "".
  releaseContracts: String
  contracts: Bool
  /// `"KEY=VALUE"` entries the dependency must be built with, exactly (D1655).
  defines: List[String] = newList()
}

/// The variant of `variants` built with `wanted`, given the library's default features: its features, profile,
/// contract modes and defines all match.  Of several built alike, the first by name, so the index order does not matter.
pub func selectVariant(
  variants: in List[SatelliteVariant], defaults: in List[String], wanted: in VariantSettings
): Option[SatelliteVariant] {
  var chosen: Option[SatelliteVariant] = None
  for v in variants {
    val built: List[String] = newList()
    if v.defaultFeatures {
      for f in defaults {
        built.add(f)
      }
    }
    for f in v.features {
      built.add(f)
    }
    if v.profile == wanted.profile and v.releaseContracts == wanted.releaseContracts and v.contracts == wanted.contracts and sameMembers(v.defines, wanted.defines) and sameMembers(built, wanted.features) {
      val earlier = match chosen { case Some(c) -> Str.compare(v.name, c.name) < 0; case None -> true }
      if earlier {
        chosen = Some(value = v)
      }
    }
  }
  chosen
}

func isMember(items: in List[String], item: in String): Bool {
  var found = false
  for x in items {
    if x == item {
      found = true
    }
  }
  found
}

func sameMembers(a: in List[String], b: in List[String]): Bool {
  var same = true
  for x in a {
    if not isMember(b, x) {
      same = false
    }
  }
  for x in b {
    if not isMember(a, x) {
      same = false
    }
  }
  same
}

/// Whether `name` can name a variant, and so a directory of a satellite.
pub func isVariantName(name: in String): Bool {
  if name.length == 0 or name.length > 32 {
    return false
  }
  var i = 0
  while i < name.length {
    if not Str.contains("abcdefghijklmnopqrstuvwxyz0123456789-", Str.substring(name, i, 1)) {
      return false
    }
    i = i + 1
  }
  true
}

/// One triple's satellite in the index.
pub record SatelliteEntry {
  triple: String
  contentSha512: String
  variants: List[SatelliteVariant]
}

/// A file of a satellite: its path relative to the package root, with `/` separators, and the SHA-512 of its bytes.
pub record SatelliteFile {
  path: String
  sha512: String
}

pub func satellitePackageId(libraryId: in String, triple: in String): String {
  libraryId + satelliteInfix() + triple
}

/// Why `id` cannot be published: it reads as a satellite's, or, for a library that supports native, is too long for
/// one (B0071).
pub func packageIdProblem(id: in String, nativeLibrary: in Bool): Option[String] {
  if Str.contains(Str.toLower(id), satelliteInfix()) {
    return Some(
      value = "error[B0071]: the package id '" + id + "' contains '" + satelliteInfix() +
        "', which names the satellite packages of a native library"
    )
  }
  if nativeLibrary and id.length > maxNativeLibraryIdLength() {
    return Some(
      value = "error[B0071]: the package id '" + id + "' is " + toString(id.length) +
        " characters; a library that " +
        "supports native may be at most " +
        toString(maxNativeLibraryIdLength()) +
        ", so that its satellite package ids fit NuGet's limit of " +
        toString(maxPackageIdLength())
    )
  }
  None
}

// Ordinal order of code points: the same on every platform, whatever its culture settings.
func ordinalLess(a: in String, b: in String): Bool {
  var i = 0
  while i < a.length and i < b.length {
    val x = Str.codePointAt(a, i)
    val y = Str.codePointAt(b, i)
    if x != y {
      return x < y
    }
    i = i + 1
  }
  a.length < b.length
}

/// The SHA-512 of the bytes of one file, as a satellite's file list and content hash write it.
pub func fileDigest(bytes: in slice[Byte]): String {
  Str.toLower(Hash.sha512OfBytes(bytes))
}

/// The content hash of a satellite (D1581): the SHA-512 of one line `<sha512>  <path>\n` per file, the files in
/// ordinal order of their paths.  File sizes, times and permissions take no part.
pub func contentSha512(files: in List[SatelliteFile]): String {
  val sorted: List[SatelliteFile] = newList()
  val taken: Map[Int, Bool] = newMap()
  while sorted.count < files.count {
    var least = -1
    var k = 0
    while k < files.count {
      if not taken.containsKey(k) and (least < 0 or ordinalLess(files[k].path, files[least].path)) {
        least = k
      }
      k = k + 1
    }
    taken[least] = true
    sorted.add(files[least])
  }
  var text = ""
  for f in sorted {
    text = text + f.sha512 + "  " + f.path + "\n"
  }
  Str.toLower(Hash.sha512OfBytes(Encoding.encodeUtf8(text)))
}

func quoted(s: in String): String {
  "\"" + Str.replace(Str.replace(s, "\\", "\\\\"), "\"", "\\\"") + "\""
}

func quotedArray(items: in List[String]): String {
  var text = "["
  for i in 0 ..< items.count {
    text = text + (if i > 0 { ", " } else { "" }) + quoted(items[i])
  }
  text + "]"
}

// The strings of a `["a", "b"]` value, or None.
func unquotedArray(value: in String): Option[List[String]] {
  if value.length < 2 or not Str.startsWith(value, "[") or not Str.endsWith(value, "]") {
    return None
  }
  val inner = Str.substring(value, 1, value.length - 2)
  val items: List[String] = newList()
  var i = 0
  while i < inner.length {
    val c = Str.substring(inner, i, 1)
    if c == " " or c == "," {
      i = i + 1
      continue
    }
    if c != "\"" {
      return None
    }
    var close = i + 1
    while close < inner.length and Str.substring(inner, close, 1) != "\"" {
      close = close + (if Str.substring(inner, close, 1) == "\\" { 2 } else { 1 })
    }
    if close >= inner.length {
      return None
    }
    match unquoted(Str.substring(inner, i, close - i + 1)) {
      case Some(s) -> items.add(s)
      case None -> return None
    }
    i = close + 1
  }
  Some(value = items)
}

// The boolean of a `true` or `false` value, or None.
func boolValue(value: in String): Option[Bool] {
  if value == "true" {
    Some(value = true)
  } else if value == "false" {
    Some(value = false)
  } else {
    None
  }
}

pub func renderSatelliteIndex(satellites: in List[SatelliteEntry]): String {
  var text = "format = " + toString(satelliteIndexFormat()) + "\n"
  for s in satellites {
    text = text + "\n[[satellite]]\ntriple = " + quoted(s.triple) + "\ncontent_sha512 = " + quoted(s.contentSha512) + "\n"
    for v in s.variants {
      text = text + "\n[[satellite.variant]]\nname = " + quoted(v.name) + "\nprofile = " + quoted(v.profile) +
        "\nnative_abi = " +
        toString(v.nativeAbi) +
        "\nrt_abi = " +
        toString(v.rtAbi) +
        "\nllvm_major = " +
        toString(v.llvmMajor) +
        "\n"
      if v.features.count > 0 {
        text = text + "features = " + quotedArray(v.features) + "\n"
      }
      if not v.defaultFeatures {
        text = text + "default_features = false\n"
      }
      if v.defines.count > 0 {
        text = text + "define = " + quotedArray(v.defines) + "\n"
      }
      if v.releaseContracts.length > 0 {
        text = text + "release_contracts = " + quoted(v.releaseContracts) + "\n"
      }
      if not v.contracts {
        text = text + "contracts = false\n"
      }
    }
  }
  text
}

// The text of a `"..."` value, or None.
func unquoted(value: in String): Option[String] {
  if value.length < 2 or not Str.startsWith(value, "\"") or not Str.endsWith(value, "\"") {
    return None
  }
  val inner = Str.substring(value, 1, value.length - 2)
  var text = ""
  var i = 0
  while i < inner.length {
    var c = Str.substring(inner, i, 1)
    if c == "\\" {
      if i + 1 >= inner.length {
        return None
      }
      i = i + 1
      c = Str.substring(inner, i, 1)
    } else if c == "\"" {
      return None
    }
    text = text + c
    i = i + 1
  }
  Some(value = text)
}

/// The satellites an index names, or why it is not one this compiler reads.
pub func parseSatelliteIndex(text: in String): Result[List[SatelliteEntry], String] {
  val satellites: List[SatelliteEntry] = newList()
  var format = -1
  var table = ""
  var triple = ""
  var content = ""
  var variants: List[SatelliteVariant] = newList()
  var inSatellite = false
  var name = ""
  var profile = ""
  var nativeAbi = -1
  var rtAbi = -1
  var llvmMajor = -1
  var inVariant = false
  var features: List[String] = newList()
  var defaultFeatures = true
  var defines: List[String] = newList()
  var releaseContracts = ""
  var contracts = true
  val lines = Str.split(text, "\n")
  var n = 0
  while n <= lines.length {
    val line = if n < lines.length { Str.trim(lines[n]) } else { "[[satellite]]" }
    n = n + 1
    if line.length == 0 or Str.startsWith(line, "#") {
      continue
    }
    if Str.startsWith(line, "[[") {
      if line != "[[satellite]]" and line != "[[satellite.variant]]" {
        return Err(error = "unknown table " + line)
      }
      if inVariant {
        if name.length == 0 or profile.length == 0 or nativeAbi < 0 or rtAbi < 0 or llvmMajor < 0 {
          return Err(error = "an incomplete [[satellite.variant]] before line " + toString(n))
        }
        variants.add(
          SatelliteVariant(
            name = name,
            profile = profile,
            nativeAbi = nativeAbi,
            rtAbi = rtAbi,
            llvmMajor = llvmMajor,
            features = features,
            defaultFeatures = defaultFeatures,
            defines = defines,
            releaseContracts = releaseContracts,
            contracts = contracts
          )
        )
        features = newList()
        defaultFeatures = true
        defines = newList()
        releaseContracts = ""
        contracts = true
        name = ""
        profile = ""
        nativeAbi = -1
        rtAbi = -1
        llvmMajor = -1
        inVariant = false
      }
      if line == "[[satellite.variant]]" {
        if not inSatellite {
          return Err(error = "a [[satellite.variant]] outside a [[satellite]] on line " + toString(n))
        }
        inVariant = true
        table = line
        continue
      }
      if inSatellite {
        if triple.length == 0 or content.length == 0 {
          return Err(error = "a [[satellite]] without a triple and content_sha512 before line " + toString(n))
        }
        satellites.add(SatelliteEntry(triple = triple, contentSha512 = content, variants = variants))
        triple = ""
        content = ""
        variants = newList()
      }
      inSatellite = n <= lines.length
      table = line
      continue
    }
    val eq = match Str.indexOf(line, "=") {
      case Some(at) -> at
      case None -> return Err(error = "malformed line " + toString(n))
    }
    val key = Str.trim(Str.substring(line, 0, eq))
    val value = Str.trim(Str.substring(line, eq + 1))
    val bad = "malformed value of '" + key + "' on line " + toString(n)
    if table.length == 0 {
      if key != "format" {
        return Err(error = "unknown key '" + key + "'")
      }
      format = match Parse.parseOptInt(value) { case Some(v) -> v; case None -> return Err(error = bad) }
    } else if inVariant {
      if key == "name" {
        name = match unquoted(value) { case Some(s) -> s; case None -> return Err(error = bad) }
        if not isVariantName(name) {
          return Err(error = bad)
        }
      } else if key == "profile" {
        profile = match unquoted(value) { case Some(s) -> s; case None -> return Err(error = bad) }
      } else if key == "native_abi" {
        nativeAbi = match Parse.parseOptInt(value) { case Some(v) -> v; case None -> return Err(error = bad) }
      } else if key == "rt_abi" {
        rtAbi = match Parse.parseOptInt(value) { case Some(v) -> v; case None -> return Err(error = bad) }
      } else if key == "llvm_major" {
        llvmMajor = match Parse.parseOptInt(value) { case Some(v) -> v; case None -> return Err(error = bad) }
      } else if key == "features" {
        features = match unquotedArray(value) { case Some(a) -> a; case None -> return Err(error = bad) }
      } else if key == "default_features" {
        defaultFeatures = match boolValue(value) { case Some(b) -> b; case None -> return Err(error = bad) }
      } else if key == "define" {
        defines = match unquotedArray(value) { case Some(a) -> a; case None -> return Err(error = bad) }
      } else if key == "release_contracts" {
        releaseContracts = match unquoted(value) { case Some(s) -> s; case None -> return Err(error = bad) }
      } else if key == "contracts" {
        contracts = match boolValue(value) { case Some(b) -> b; case None -> return Err(error = bad) }
      } else {
        return Err(error = "unknown key '" + key + "' in [[satellite.variant]]")
      }
    } else if key == "triple" {
      triple = match unquoted(value) { case Some(s) -> s; case None -> return Err(error = bad) }
    } else if key == "content_sha512" {
      content = match unquoted(value) { case Some(s) -> s; case None -> return Err(error = bad) }
    } else {
      return Err(error = "unknown key '" + key + "' in [[satellite]]")
    }
  }
  if format != satelliteIndexFormat() {
    return Err(error = "satellite index format " + toString(format) + " is not " + toString(satelliteIndexFormat()))
  }
  Ok(value = satellites)
}

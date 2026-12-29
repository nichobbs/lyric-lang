//! satellites_self_test.l - Lyric.Satellites: the satellite content hash (D1581), the index and the package id rules
//! (B0071).  The hash constants were computed with Python's hashlib from the same bytes, so every target agrees with
//! an independent implementation.
@test_module
package Lyric.SatellitesSelfTest

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Encoding as Encoding
import Std.Testing
import Lyric.Satellites

func file(path: in String, text: in String): SatelliteFile {
  SatelliteFile(path = path, sha512 = fileDigest(Encoding.encodeUtf8(text)))
}

func two(): List[SatelliteFile] {
  val files: List[SatelliteFile] = newList()
  files.add(file("lyric-native/debug/libA.a", "abc"))
  files.add(file("lyric-native/debug/A.lyri", "xyz"))
  files
}

val expectedHash: String = "7b2660b0b5cd31d9ed12cfa0a9b34058c93e5504504b6d277c03bab9c2add83118303e639fbb27ffbbae86d91f91a6a855158f6861cd75ae127bd563d673bab8"

test "a file digest is the lowercase SHA-512 of its bytes" {
  assertEqual(
    fileDigest(Encoding.encodeUtf8("abc")),
    "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
    "sha512 of abc"
  )
}

test "the content hash is of the files in path order, whatever order they come in" {
  assertEqual(contentSha512(two()), expectedHash, "the pinned value")
  val reversed: List[SatelliteFile] = newList()
  val files = two()
  reversed.add(files[1])
  reversed.add(files[0])
  assertEqual(contentSha512(reversed), expectedHash, "order of the input does not matter")
}

test "a changed path or byte changes the content hash" {
  val other: List[SatelliteFile] = newList()
  other.add(file("lyric-native/debug/libA.a", "abd"))
  other.add(file("lyric-native/debug/A.lyri", "xyz"))
  assertTrue(contentSha512(other) != expectedHash, "a changed byte")
}

test "an index reads back as written" {
  val variants: List[SatelliteVariant] = newList()
  variants.add(SatelliteVariant(name = "debug", profile = "debug", nativeAbi = 1, rtAbi = 2, llvmMajor = 18))
  variants.add(SatelliteVariant(name = "release", profile = "release", nativeAbi = 1, rtAbi = 2, llvmMajor = 18))
  val satellites: List[SatelliteEntry] = newList()
  satellites.add(SatelliteEntry(triple = "x86_64-unknown-linux-gnu", contentSha512 = "ab", variants = variants))
  satellites.add(SatelliteEntry(triple = "arm64-apple-darwin", contentSha512 = "cd", variants = variants))
  val text = renderSatelliteIndex(satellites)
  match parseSatelliteIndex(text) {
    case Ok(read) -> {
      assertEqualInt(read.count, 2, "both satellites")
      assertEqualInt(read[1].variants.count, 2, "both variants")
      assertEqual(renderSatelliteIndex(read), text, "the text is unchanged")
    }
    case Err(why) -> assertTrue(false, why)
  }
}

test "a variant's settings read back as written" {
  val features: List[String] = newList()
  features.add("tls")
  val defines: List[String] = newList()
  defines.add("region=eu \"a, b\"")
  val variants: List[SatelliteVariant] = newList()
  variants.add(
    SatelliteVariant(
      name = "tls",
      profile = "release",
      nativeAbi = 1,
      rtAbi = 2,
      llvmMajor = 18,
      features = features,
      defaultFeatures = false,
      defines = defines,
      releaseContracts = "full",
      contracts = false
    )
  )
  val satellites: List[SatelliteEntry] = newList()
  satellites.add(SatelliteEntry(triple = "x86_64-unknown-linux-gnu", contentSha512 = "ab", variants = variants))
  val text = renderSatelliteIndex(satellites)
  match parseSatelliteIndex(text) {
    case Ok(read) -> {
      val v = read[0].variants[0]
      assertEqual(v.features[0], "tls", "features")
      assertEqual(v.defines[0], defines[0], "a define with quotes and a comma")
      assertTrue(not v.defaultFeatures and not v.contracts, "the booleans")
      assertEqual(v.releaseContracts, "full", "release contracts")
      assertEqual(renderSatelliteIndex(read), text, "the text is unchanged")
    }
    case Err(why) -> assertTrue(false, why)
  }
}

func variant(name: in String, profile: in String, features: in List[String]): SatelliteVariant {
  SatelliteVariant(name = name, profile = profile, nativeAbi = 1, rtAbi = 2, llvmMajor = 18, features = features)
}

test "the variant with exactly the build's settings is selected (docs/76 §8.3)" {
  val none: List[String] = newList()
  val tls: List[String] = newList()
  tls.add("tls")
  val variants: List[SatelliteVariant] = newList()
  variants.add(variant("debug", "debug", none))
  variants.add(variant("release", "release", none))
  variants.add(variant("secure", "release", tls))
  val wanted = VariantSettings(features = tls, profile = "release", releaseContracts = "", contracts = true)
  match selectVariant(variants, none, wanted) {
    case Some(v) -> assertEqual(v.name, "secure", "the features decide")
    case None -> assertTrue(false, "expected a variant")
  }
  assertTrue(isNone(selectVariant(variants, none, wanted.copy(profile = "debug"))), "no debug variant has the feature")
  assertTrue(isNone(selectVariant(variants, none, wanted.copy(contracts = false))), "no variant without contracts")
  assertTrue(isNone(selectVariant(variants, tls, wanted.copy(features = none))), "a default feature left out")
  assertTrue(not isVariantName("../x") and not isVariantName("A") and isVariantName("eu-1"), "names")
}

test "requested defines choose the variant built with exactly them (D1655)" {
  val none: List[String] = newList()
  val eu: List[String] = newList()
  eu.add("region=eu")
  val variants: List[SatelliteVariant] = newList()
  variants.add(variant("release", "release", none))
  variants.add(variant("eu", "release", none).copy(defines = eu))
  val wanted = VariantSettings(features = none, profile = "release", releaseContracts = "", contracts = true)
  match selectVariant(variants, none, wanted.copy(defines = eu)) {
    case Some(v) -> assertEqual(v.name, "eu", "the define decides")
    case None -> assertTrue(false, "expected a variant")
  }
  match selectVariant(variants, none, wanted) {
    case Some(v) -> assertEqual(v.name, "release", "no define asked for, none built in")
    case None -> assertTrue(false, "expected a variant")
  }
  val us: List[String] = newList()
  us.add("region=us")
  assertTrue(isNone(selectVariant(variants, none, wanted.copy(defines = us))), "no variant built with the value")
}

test "identical variants resolve to the first by name, whatever the index order (D1655)" {
  val none: List[String] = newList()
  val variants: List[SatelliteVariant] = newList()
  variants.add(variant("b", "release", none))
  variants.add(variant("a", "release", none))
  val wanted = VariantSettings(features = none, profile = "release", releaseContracts = "", contracts = true)
  match selectVariant(variants, none, wanted) {
    case Some(v) -> assertEqual(v.name, "a", "the first by name")
    case None -> assertTrue(false, "expected a variant")
  }
}

test "an index with no satellites reads as none" {
  match parseSatelliteIndex("format = 1\n") {
    case Ok(read) -> assertEqualInt(read.count, 0, "none")
    case Err(why) -> assertTrue(false, why)
  }
}

test "an index of another format, an unknown key or an incomplete table is refused" {
  assertTrue(isErr(parseSatelliteIndex("format = 2\n")), "another format")
  assertTrue(isErr(parseSatelliteIndex("format = 1\nsurprise = 1\n")), "an unknown key")
  assertTrue(isErr(parseSatelliteIndex("format = 1\n[[satellite]]\ntriple = \"t\"\n")), "no content hash")
  assertTrue(isErr(parseSatelliteIndex("format = 1\n[[satellite.variant]]\n")), "a variant outside a satellite")
}

test "reserved and over-long package ids are B0071" {
  assertTrue(isNone(packageIdProblem("Lib", true)), "a short id")
  assertTrue(isSome(packageIdProblem("Lib.lyric-native.x", false)), "a reserved id")
  val long = Str.repeat("a", 62)
  assertTrue(isSome(packageIdProblem(long, true)), "too long for a native library")
  assertTrue(isNone(packageIdProblem(long, false)), "no limit without native")
  assertTrue(isNone(packageIdProblem(Str.repeat("a", 61), true)), "the longest native id")
  assertEqualInt(Str.length(satellitePackageId(Str.repeat("a", 61), "aarch64-unknown-linux-gnu")), 100, "fits NuGet")
  assertEqual(satellitePackageId("Lib", "t"), "Lib.lyric-native.t", "the satellite id")
}
